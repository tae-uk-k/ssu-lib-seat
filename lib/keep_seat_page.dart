import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'my_seat_page.dart' show clockText;
import 'seat_keeper.dart';
import 'seat_layout.dart';
import 'seat_map.dart';
import 'widgets.dart';

/// 종료 시각을 어떻게 정하는지.
enum KeepEndMode {
  /// 정하지 않는다 (내가 멈출 때까지).
  none,

  /// 시작하고 나서 이만큼 뒤.
  after,

  /// 하루 중 정한 시각 (이미 지났으면 내일).
  clock,
}

/// 좌석 유지 설정. 껐다 켜도 남는다.
class KeepSettings {
  const KeepSettings({
    this.roomId,
    this.seats = const [],
    this.endMode = KeepEndMode.none,
    this.endMinutes = 120,
    this.endHour = 22,
    this.endMinute = 0,
    this.cancelAtEnd = true,
  });

  final int? roomId;

  /// 우선순위 순서의 좌석 번호.
  final List<String> seats;
  final KeepEndMode endMode;
  final int endMinutes;
  final int endHour, endMinute;

  /// 종료 시각이 돼서 마칠 때 배정만 된 좌석이면 취소한다.
  final bool cancelAtEnd;

  KeepSettings copyWith({
    int? roomId,
    List<String>? seats,
    KeepEndMode? endMode,
    int? endMinutes,
    int? endHour,
    int? endMinute,
    bool? cancelAtEnd,
  }) => KeepSettings(
    roomId: roomId ?? this.roomId,
    seats: seats ?? this.seats,
    endMode: endMode ?? this.endMode,
    endMinutes: endMinutes ?? this.endMinutes,
    endHour: endHour ?? this.endHour,
    endMinute: endMinute ?? this.endMinute,
    cancelAtEnd: cancelAtEnd ?? this.cancelAtEnd,
  );

  /// [now] 에 시작한다면 언제 끝나는지. 정하지 않았으면 null.
  DateTime? endAtFrom(DateTime now) {
    switch (endMode) {
      case KeepEndMode.none:
        return null;
      case KeepEndMode.after:
        return now.add(Duration(minutes: endMinutes));
      case KeepEndMode.clock:
        final today = DateTime(now.year, now.month, now.day, endHour, endMinute);
        return today.isAfter(now) ? today : DateTime(now.year, now.month, now.day + 1, endHour, endMinute);
    }
  }

  static const _room = 'keep_room';
  static const _mode = 'keep_endMode';
  static const _after = 'keep_endAfter';
  static const _clock = 'keep_endClock';
  static const _cancel = 'keep_cancelAtEnd';
  static String _sel(int room) => 'keep_sel_$room';

  static Future<KeepSettings> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final room = p.getInt(_room);
      final clock = (p.getString(_clock) ?? '22:00').split(':');
      return KeepSettings(
        roomId: room,
        seats: room == null ? const [] : (p.getStringList(_sel(room)) ?? const []),
        endMode: KeepEndMode.values.firstWhere((m) => m.name == p.getString(_mode), orElse: () => KeepEndMode.none),
        endMinutes: p.getInt(_after) ?? 120,
        endHour: int.tryParse(clock.first) ?? 22,
        endMinute: clock.length > 1 ? (int.tryParse(clock[1]) ?? 0) : 0,
        cancelAtEnd: p.getBool(_cancel) ?? true,
      );
    } catch (_) {
      return const KeepSettings();
    }
  }

  Future<void> save() async {
    try {
      final p = await SharedPreferences.getInstance();
      final room = roomId;
      if (room != null) {
        await p.setInt(_room, room);
        await p.setStringList(_sel(room), seats);
      }
      await p.setString(_mode, endMode.name);
      await p.setInt(_after, endMinutes);
      await p.setString(_clock, '${endHour.toString().padLeft(2, '0')}:${endMinute.toString().padLeft(2, '0')}');
      await p.setBool(_cancel, cancelAtEnd);
    } catch (_) {}
  }

  /// 저장된 열람실별 좌석 선택을 읽는다 (열람실을 바꿀 때).
  static Future<List<String>> savedSeats(int room) async {
    try {
      return (await SharedPreferences.getInstance()).getStringList(_sel(room)) ?? const [];
    } catch (_) {
      return const [];
    }
  }
}

/// 메뉴의 "좌석 유지". 고른 좌석을 내가 멈출 때까지 계속 갖고 있게 한다. 배정이 풀리거나 취소돼도, 도서관 밖에서도 다시 예약한다.
class KeepSeatPage extends StatefulWidget {
  const KeepSeatPage({
    super.key,
    required this.loggedIn,
    required this.rooms,
    required this.status,
    required this.running,
    required this.initial,
    required this.loadSeats,
    required this.loadLayout,
    required this.loadMine,
    required this.onStart,
    required this.onStop,
    required this.onLogin,
    required this.onSave,
    this.blockedReason,
    this.autoRenewOn = false,
    this.renewing = false,
    this.onToggleRenew,
    this.lastResult,
    this.currentSeat,
    this.reloadRooms,
    this.transitioning = false,
    this.renewMinutes = 30,
    this.renewFailure,
  });

  final bool loggedIn;

  /// 고를 수 있는 열람실 (즉시 배정되는 열람실).
  final List<Room> rooms;

  /// 도는 중일 때의 지금 상태. 도는 중이 아니면 null.
  final ValueListenable<KeepStatus?> status;

  /// 좌석 유지가 시작됐거나 도는 중인지.
  final bool running;
  final KeepSettings initial;

  /// 열람실의 좌석을 API 순서 그대로 읽어 온다. 실패하면 예외를 던진다.
  final Future<List<Seat>> Function(int roomId) loadSeats;

  /// 열람실의 도면 (없으면 null).
  final Future<SeatLayout?> Function(int roomId) loadLayout;

  /// 지금 내가 예약해 갖고 있는 좌석들을 서버에서 읽어 온다 ("내 좌석 선택" 버튼). 실패하면 예외를 던진다.
  final Future<List<MyCharge>> Function() loadMine;
  final Future<void> Function(KeepSettings settings) onStart;
  final VoidCallback onStop;
  final Future<void> Function() onLogin;
  final void Function(KeepSettings settings) onSave;

  /// 지금은 시작할 수 없는 이유 (다른 실행이 도는 중이면). 있으면 시작 버튼이 막힌다.
  final String? blockedReason;

  /// 자동 연장이 켜져 있는지 (이용 중인 좌석을 끝나기 전에 연장한다는 안내용).
  final bool autoRenewOn;
  final bool renewing;
  final ValueChanged<bool>? onToggleRenew;

  /// 가장 최근에 끝난 좌석 유지의 결과 한 줄 (도는 중이 아닐 때 보여 준다).
  final String? lastResult;
  final ({int? roomId, String code})? currentSeat;
  final VoidCallback? reloadRooms;
  final bool transitioning;
  final int renewMinutes;
  final String? renewFailure;

  @override
  State<KeepSeatPage> createState() => _KeepSeatPageState();
}

class _KeepSeatPageState extends State<KeepSeatPage> {
  late KeepSettings _s = widget.initial;
  List<Seat>? _seats; // 고른 열람실의 좌석 (API 순서)
  SeatLayout? _layout;
  int _roomRequest = 0;
  int _selectionRequest = 0;
  bool _loadingSeats = false;
  String? _seatsError;
  bool _loadingMine = false; // "내 좌석 선택" 으로 서버에서 읽어 오는 중
  String? _mineNote; // 마지막 "내 좌석 선택" 결과 한 줄

  bool _starting = false;
  bool _stopping = false;

  @override
  void initState() {
    super.initState();
    if (widget.loggedIn && !widget.running && _s.roomId != null) _loadRoom(_s.roomId!);
  }

  @override
  void didUpdateWidget(KeepSeatPage old) {
    super.didUpdateWidget(old);
    if (old.loggedIn == widget.loggedIn && old.running == widget.running) return;
    ++_roomRequest;
    ++_selectionRequest;
    _stopping = false;
    _starting = false;
    _loadingMine = false;
    _loadingSeats = false;
    _mineNote = null;
    _seatsError = null;
    _layout = null;
    _seats = null;
    if (widget.loggedIn && !widget.running && _s.roomId != null) _loadRoom(_s.roomId!);
  }

  void _change(KeepSettings next) {
    setState(() => _s = next);
    widget.onSave(next);
  }

  Future<SeatLayout?> _optionalLayout(int roomId) async {
    try {
      return await widget.loadLayout(roomId);
    } catch (_) {
      return null; // 도면을 읽지 못해도 번호 목록으로 고를 수 있다.
    }
  }

  Future<(SeatLayout?, List<Seat>)> _readRoom(int roomId) async {
    final result = await (_optionalLayout(roomId), widget.loadSeats(roomId)).wait;
    if (result.$2.isEmpty) throw StateError('좌석 목록이 비어 있어요.');
    return result;
  }

  Future<void> _loadRoom(int roomId) async {
    final request = ++_roomRequest;
    setState(() {
      _loadingSeats = true;
      _seatsError = null;
    });
    try {
      final (layout, seats) = await _readRoom(roomId);
      if (!mounted || request != _roomRequest || _s.roomId != roomId) return;
      final codes = seats.where((s) => s.active).map((s) => s.code).toSet();
      setState(() {
        _layout = layout;
        _seats = seats;
        _s = _s.copyWith(seats: _s.seats.where(codes.contains).toSet().toList());
      });
    } catch (e) {
      if (mounted && request == _roomRequest && _s.roomId == roomId) {
        setState(() => _seatsError = '좌석을 불러오지 못했어요. 잠시 뒤 다시 시도해 주세요.');
      }
    } finally {
      if (mounted && request == _roomRequest) setState(() => _loadingSeats = false);
    }
  }

  /// 지금 내가 예약해 갖고 있는 좌석을 1순위로 고른다. 그 좌석이 다른 열람실에 있으면 열람실도 그 방으로 바꾸고 이 좌석만 고른다.
  Future<void> _pickMine() async {
    if (_loadingMine || _loadingSeats || _locked) return;
    final request = ++_selectionRequest;
    setState(() {
      _loadingMine = true;
      _mineNote = null;
    });
    String? note;

    try {
      final list = await widget.loadMine();
      if (!mounted || request != _selectionRequest) return;
      if (list.isEmpty) {
        note = '지금 갖고 있는 좌석이 없어요.';
      } else {
        final c = list.first;
        final roomId = c.roomId;
        final label = '${c.roomName.isEmpty ? '' : '${c.roomName} '}${c.seatCode}번 좌석';
        if (roomId == null || !widget.rooms.any((r) => r.id == roomId)) {
          note = '$label은 여기서 고를 수 없는 열람실이에요.';
        } else {
          // 다른 방으로 넘어가기 전에 목록과 좌석을 검증한다. 실패하면 기존 선택을 보존한다.
          final switching = roomId != _s.roomId;
          final cached = _seats;
          final (layout, seats) = switching || cached == null || !cached.any((s) => s.code == c.seatCode)
              ? await _readRoom(roomId)
              : (_layout, cached);
          if (!mounted || request != _selectionRequest) return;
          if (!seats.any((s) => s.code == c.seatCode && s.active)) {
            note = '$label을 이 열람실에서 고를 수 없어요.';
          } else {
            _layout = layout;
            _seats = seats;
            _seatsError = null;
            final codes = seats.where((s) => s.active).map((s) => s.code).toSet();
            final next = [c.seatCode, if (!switching) ..._s.seats.where((x) => x != c.seatCode && codes.contains(x))];
            _change(_s.copyWith(roomId: roomId, seats: next));
          }
        }
      }
    } on LoginException {
      note = '로그인에 실패했어요. 학번과 비밀번호를 확인해 주세요.';
    } on SessionException {
      note = '로그인이 풀렸어요. 다시 로그인해 주세요.';
    } catch (_) {
      note = '내 좌석을 불러오지 못했어요. 잠시 뒤 다시 시도해 주세요.';
    }
    if (!mounted || request != _selectionRequest) return;
    setState(() {
      _loadingMine = false;
      _mineNote = note;
    });
  }

  Future<void> _pickRoom(Room r) async {
    if (r.id == _s.roomId) return;
    final request = ++_selectionRequest;
    ++_roomRequest;
    setState(() {
      _s = _s.copyWith(roomId: r.id, seats: const []);
      _loadingSeats = true;
      _loadingMine = false;
      _mineNote = null;
      _seats = null;
      _layout = null;
      _seatsError = null;
    });
    final saved = await KeepSettings.savedSeats(r.id);
    if (!mounted || request != _selectionRequest) return;
    _change(_s.copyWith(roomId: r.id, seats: saved));
    if (widget.loggedIn) await _loadRoom(r.id);
  }

  Future<void> _pickSeats() async {
    final request = ++_selectionRequest;
    setState(() {
      _loadingMine = false;
      _mineNote = null;
    });
    final seats = _seats;
    final room = _s.roomId;
    if (seats == null || room == null) return;
    final title = widget.rooms.where((r) => r.id == room).map((r) => r.name).firstOrNull ?? '좌석 고르기';
    final layout = _layout;
    void select(List<String> next, StateSetter refresh) {
      if (!mounted || request != _selectionRequest) return;
      _change(_s.copyWith(seats: next));
      refresh(() {});
    }

    void toggle(Seat seat, StateSetter refresh) {
      final next = List<String>.of(_s.seats);
      if (!next.remove(seat.code)) next.add(seat.code);
      select(next, refresh);
    }

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => StatefulBuilder(
          builder: (context, setInner) => layout != null
              ? SeatMapPage(
                  title: title,
                  layout: layout,
                  seats: seats,
                  selected: _s.seats,
                  onTap: (s) => toggle(s, setInner),
                  onClear: () => select(const [], setInner),
                )
              : _SeatGridPage(
                  title: title,
                  seats: seats,
                  selected: _s.seats,
                  onTap: (s) => toggle(s, setInner),
                  onClear: () => select(const [], setInner),
                ),
        ),
      ),
    );
  }

  Future<void> _pickClock() async {
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: _s.endHour, minute: _s.endMinute),
    );
    if (t == null || !mounted || widget.running || !widget.loggedIn) return;
    _change(_s.copyWith(endMode: KeepEndMode.clock, endHour: t.hour, endMinute: t.minute));
  }

  bool get _canStart =>
      widget.loggedIn &&
      !widget.running &&
      !_locked &&
      !_loadingSeats &&
      !_loadingMine &&
      _seatsError == null &&
      _seats != null &&
      _room != null &&
      _s.seats.isNotEmpty &&
      widget.blockedReason == null;

  Future<void> _start() async {
    if (!_canStart) return;
    setState(() => _starting = true);
    try {
      await widget.onStart(_s);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  void _stop() {
    if (_stopping || !widget.running) return;
    setState(() => _stopping = true);
    widget.onStop();
  }

  Room? get _room => widget.rooms.where((r) => r.id == _s.roomId && r.chargeable).firstOrNull;

  bool get _locked => _starting || _stopping || widget.transitioning;
  String get _order => [for (var i = 0; i < _s.seats.length; i++) '${i + 1}순위 ${_s.seats[i]}번'].join(' · ');
  String get _duration => switch (_s.endMode) {
    KeepEndMode.none => '직접 중지할 때까지',
    KeepEndMode.after => _s.endMinutes % 60 == 0 ? '${_s.endMinutes ~/ 60}시간 뒤' : '${_s.endMinutes}분 뒤',
    KeepEndMode.clock => '${clockText(_s.endAtFrom(DateTime.now())!, base: DateTime.now())}까지',
  };

  Future<void> _chooseRoom() async {
    if (_locked || widget.rooms.isEmpty) return;
    ++_selectionRequest;
    setState(() => _loadingMine = false);
    final choice = await showModalBottomSheet<Room>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text('열람실 선택', style: _heading),
            ),
            for (final room in widget.rooms.where((r) => r.chargeable))
              ListTile(
                title: Text(room.name),
                trailing: Text('빈자리 ${room.available}석'),
                selected: room.id == _s.roomId,
                onTap: () => Navigator.pop(c, room),
              ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted || _locked || !widget.loggedIn || widget.running) return;
    final request = _selectionRequest + (choice.id == _s.roomId ? 0 : 1);
    if (choice.id != _s.roomId) {
      await _pickRoom(choice);
    } else if (_seats == null) {
      await _loadRoom(choice.id);
    }
    if (mounted &&
        request == _selectionRequest &&
        !widget.running &&
        !_locked &&
        _room?.id == choice.id &&
        !_loadingSeats &&
        ModalRoute.of(context)?.isCurrent == true &&
        _seats != null &&
        _seatsError == null) {
      await _pickSeats();
    }
  }

  Future<void> _chooseEnd() async {
    final choice = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text('좌석 유지 종료 시간', style: _heading),
            ),
            for (final m in [0, 60, 120, 240, -1])
              Builder(
                builder: (context) {
                  final selected = switch (_s.endMode) {
                    KeepEndMode.none => m == 0,
                    KeepEndMode.clock => m == -1,
                    KeepEndMode.after => m == _s.endMinutes,
                  };
                  return ListTile(
                    title: Text(
                      m == 0
                          ? '직접 중지할 때까지'
                          : m < 0
                          ? '시각 정하기'
                          : '${m ~/ 60}시간 뒤',
                    ),
                    selected: selected,
                    trailing: selected ? const Icon(Icons.check_rounded) : null,
                    onTap: () => Navigator.pop(c, m),
                  );
                },
              ),
          ],
        ),
      ),
    );
    if (!mounted || _locked || widget.running || !widget.loggedIn || choice == null) return;
    if (choice < 0) return _pickClock();
    _change(
      choice == 0 ? _s.copyWith(endMode: KeepEndMode.none) : _s.copyWith(endMode: KeepEndMode.after, endMinutes: choice),
    );
  }

  static const _heading = TextStyle(fontSize: 20, fontWeight: FontWeight.bold, height: 1.35);
  static const _title = TextStyle(fontSize: 16, fontWeight: FontWeight.w600, height: 1.4);
  static const _body = TextStyle(fontSize: 14, height: 1.5, color: Color(0xff4e5968));
  static const _rule = Divider(height: 1, color: Color(0xffedf0f3));

  Widget _panel(List<Widget> children) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    ),
  );

  Widget _action(IconData icon, String title, String? detail, VoidCallback? tap) => InkWell(
    onTap: tap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      child: Row(
        children: [
          Icon(icon, size: 23, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: _title),
                if (detail != null) Text(detail, style: _body),
              ],
            ),
          ),
          if (tap != null) const Icon(Icons.chevron_right_rounded, color: Color(0xff8b95a1)),
        ],
      ),
    ),
  );

  Widget _hero(String title, String detail) => Padding(
    padding: const EdgeInsets.fromLTRB(5, 10, 5, 21),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontSize: 25, height: 1.33, fontWeight: FontWeight.bold, letterSpacing: -0.5)),
        const SizedBox(height: 7),
        Text(detail.keepWords, style: _body.copyWith(fontSize: 15)),
      ],
    ),
  );

  Widget _renewal() => SwitchListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
    title: const Text('자동 연장', style: _title),
    subtitle: Text(
      (!widget.autoRenewOn
              ? '이용 시간이 끝나기 전에 연장하지 않아요.'
              : widget.running && !widget.renewing
              ? '현재 연장 작업은 멈춰 있어요.'
              : '이용 종료 ${widget.renewMinutes}분 전부터 연장을 시도해요.')
          .keepWords,
      style: _body,
    ),
    value: widget.autoRenewOn,
    onChanged: widget.transitioning || _stopping ? null : widget.onToggleRenew,
  );

  @override
  Widget build(BuildContext context) {
    final running = widget.running;
    final canEdit = widget.loggedIn && !running;
    final busy = running ? _stopping : _starting || widget.transitioning;
    final reason = running
        ? (widget.autoRenewOn ? '중지하면 재예약과 연장이 멈춰요. 좌석은 반납하지 않아요.' : '중지해도 현재 좌석은 반납하지 않아요.')
        : widget.blockedReason;
    return Scaffold(
      appBar: AppBar(title: const Text('좌석 유지')),
      bottomNavigationBar: !running && !canEdit
          ? null
          : Material(
              color: Colors.white,
              child: SafeArea(
                top: false,
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (reason != null && MediaQuery.sizeOf(context).height >= 480)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(
                                reason.keepWords,
                                textAlign: TextAlign.center,
                                style: _body.copyWith(fontSize: 13),
                              ),
                            ),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(48, 54),
                              backgroundColor: running ? const Color(0xffffe9ea) : null,
                              foregroundColor: running ? const Color(0xffc22a38) : null,
                            ),
                            onPressed: running ? (_stopping ? null : _stop) : (_canStart ? _start : null),
                            child: Text(running ? (busy ? '중지하는 중…' : '좌석 유지 중지') : (busy ? '시작하는 중…' : '좌석 유지 시작')),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
      body: SafeArea(
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              key: ValueKey(running),
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 22),
              children: [
                if (reason != null && MediaQuery.sizeOf(context).height < 480) Text(reason.keepWords, style: _body),
                if (running)
                  _runningView()
                else if (!canEdit) ...[
                  _hero('좌석이 풀리면 다시 예약해요', '로그인하면 좌석 유지를 쓸 수 있어요.'),
                  FilledButton(onPressed: widget.onLogin, child: const Text('로그인')),
                ] else
                  ..._settings(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _settings() {
    final room = _room;
    final ready = room != null && _s.seats.isNotEmpty && _seatsError == null && !_loadingSeats;
    final end = _s.endAtFrom(DateTime.now());
    final mine = widget.currentSeat;
    final mineFirst = ready && mine != null && mine.roomId == room.id && _s.seats.first == mine.code;
    final sameOnly = mineFirst && _s.seats.length == 1;
    final mineRoom = widget.rooms.where((r) => r.id == mine?.roomId).firstOrNull;
    final mineLabel = mine == null
        ? null
        : mineRoom == null || mineRoom.id == room?.id
        ? '${mine.code}번'
        : '${mineRoom.name} ${mine.code}번';
    final info = !ready
        ? '좌석이 풀리면 다시 예약할 자리를 골라 주세요. 지금 좌석이 없으면 시작하자마자 빈자리를 찾아요.'
        : mineFirst
        ? sameOnly
              ? '외출이나 이용 시간 만료로 자리가 풀리면 ${mine.code}번을 다시 예약해요.'
              : '자리가 풀리면 ${mine.code}번부터 순서대로 예약을 시도해요.'
        : mine != null
        ? '지금 쓰는 $mineLabel은 그대로 두고, 자리가 풀리면 ${_s.seats.first}번부터 예약해요.'
        : '좌석이 없으면 즉시 예약을 시도해요. 배정이 풀릴 때마다 같은 순서로 다시 시도해요.';
    return [
      _hero(
        !ready
            ? '어떤 자리를 유지할까요?'
            : sameOnly
            ? '${mine.code}번을 계속 쓸까요?'
            : '이 순서로 다시 예약해요',
        info,
      ),
      _panel([
        if (ready) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(room.name, style: _body),
                const SizedBox(height: 4),
                if (_s.seats.length == 1)
                  Text(_order, style: _heading)
                else ...[
                  for (var i = 0; i < _s.seats.length; i++)
                    Row(
                      children: [
                        Expanded(child: Text('${i + 1}순위 ${_s.seats[i]}번', style: _title)),
                        if (i > 0)
                          IconButton(
                            tooltip: '${_s.seats[i]}번 순위 올리기',
                            icon: const Icon(Icons.arrow_upward_rounded, size: 21),
                            onPressed: _locked || _loadingMine
                                ? null
                                : () {
                                    final seats = [..._s.seats];
                                    seats.insert(i - 1, seats.removeAt(i));
                                    _change(_s.copyWith(seats: seats));
                                  },
                          ),
                        IconButton(
                          tooltip: '${_s.seats[i]}번 후보 삭제',
                          icon: const Icon(Icons.close, size: 20),
                          onPressed: _locked || _loadingMine
                              ? null
                              : () {
                                  _change(_s.copyWith(seats: [..._s.seats]..removeAt(i)));
                                },
                        ),
                      ],
                    ),
                  const Text('첫 번째 자리가 사용 중이면 다음 순위로 넘어가요.', style: _body),
                ],
              ],
            ),
          ),
          _rule,
        ],
        if (_loadingSeats || _loadingMine) const LinearProgressIndicator(minHeight: 3),
        if (_seatsError != null)
          _action(Icons.refresh_rounded, '다시 불러오기', _seatsError, _loadingSeats ? null : () => _loadRoom(_s.roomId!)),
        if (_mineNote != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
            child: Text(_mineNote!.keepWords, style: _body.copyWith(color: Theme.of(context).colorScheme.error)),
          ),
        if (!mineFirst) ...[
          _action(
            Icons.event_seat_outlined,
            '내 좌석 선택',
            _loadingMine
                ? '지금 배정된 좌석을 확인하고 있어요'
                : mine == null
                ? '현재 배정된 좌석을 1순위로'
                : '현재 $mineLabel을 1순위로',
            _loadingMine || _loadingSeats || _locked ? null : _pickMine,
          ),
          _rule,
        ] else if (!sameOnly) ...[
          _action(
            Icons.event_seat_outlined,
            '${mine.code}번만 유지하기',
            '다른 후보를 모두 제외해요',
            _locked ? null : () => _change(_s.copyWith(seats: [mine.code])),
          ),
          _rule,
        ],
        if (room != null && _seats != null)
          _action(
            Icons.map_outlined,
            ready ? '예약 후보 편집' : '좌석 고르기',
            ready ? '다른 자리도 함께 고를 수 있어요' : room.name,
            _locked ? null : _pickSeats,
          ),
        if (widget.rooms.isEmpty)
          _action(Icons.refresh, '열람실 다시 불러오기', '이용 가능한 열람실이 없어요.', widget.reloadRooms)
        else if (room == null || widget.rooms.length > 1)
          _action(
            Icons.meeting_room_outlined,
            room == null ? '열람실에서 직접 선택' : '다른 열람실 선택',
            room == null ? '도면에서 원하는 순서대로 고르기' : null,
            _locked || _loadingSeats ? null : _chooseRoom,
          ),
      ]),
      _panel([
        _action(Icons.schedule_rounded, '종료 시간', _duration, _locked || _loadingSeats ? null : _chooseEnd),
        if (end != null)
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
            title: const Text('종료 시 미확정 좌석 취소', style: _title),
            subtitle: const Text('이미 이용 중인 좌석은 반납하지 않아요.', style: _body),
            value: _s.cancelAtEnd,
            onChanged: _locked || _loadingSeats ? null : (v) => _change(_s.copyWith(cancelAtEnd: v)),
          ),
        if (widget.blockedReason == null) ...[_rule, _renewal()],
      ]),
      if (widget.lastResult != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(widget.lastResult!.keepWords, style: _body),
        ),
      Text(
        '다른 사람이 먼저 예약하면 같은 자리를 잡지 못할 수 있어요. 자리를 비운 채 반복 예약하면 이용이 제한될 수 있어요.'.keepWords,
        style: _body.copyWith(fontSize: 13, color: const Color(0xff6b7684)),
      ),
    ];
  }

  Widget _fact(String key, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 14,
      runSpacing: 3,
      children: [
        Text(key, style: _body),
        Text(value, style: _title),
      ],
    ),
  );

  Widget _runningView() => ValueListenableBuilder<KeepStatus?>(
    valueListenable: widget.status,
    builder: (context, status, _) {
      final held = status?.held;
      final now = DateTime.now();
      final end = status?.endAt;
      final room = _room?.name ?? '선택한 열람실';
      final trouble = status?.phase == KeepPhase.troubled;
      final title = switch (status?.phase) {
        null => '현재 좌석 확인 중',
        KeepPhase.troubled => '다시 시도하는 중이에요',
        KeepPhase.acquiring => status!.lost > 0 ? '다시 예약하는 중' : '빈자리 찾는 중',
        KeepPhase.holding => '좌석 유지 중',
      };
      final detail = switch (status?.phase) {
        null => '배정된 좌석이 없으면 선택한 순서대로 예약해요.',
        KeepPhase.troubled => status!.trouble.isEmpty ? '잠시 후 다시 확인해요.' : status.trouble,
        KeepPhase.acquiring =>
          status!.hunt == null
              ? '내 좌석에 배정이 반영됐는지 확인해요.'
              : status.hunt!.free == 0
              ? '선택한 자리가 비면 바로 예약을 시도해요.'
              : '선택한 ${status.hunt!.wanted}자리 중 ${status.hunt!.free}자리가 비어 있어요.',
        KeepPhase.holding =>
          held?.returnable == false ? '아직 이용 시작 전이에요. 기한까지 확정하지 않아 배정이 풀리면 다시 예약해요.' : '외출이나 이용 시간 만료로 좌석이 풀리면 다시 예약해요.',
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _hero(title, detail),
          _panel([
            Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (held != null) ...[
                    Text(trouble ? '마지막으로 확인한 좌석' : '현재 좌석', style: _body),
                    const SizedBox(height: 4),
                    Text(
                      '${held.roomName.isEmpty ? '' : '${held.roomName} · '}${held.seatCode}번 (${held.returnable ? '이용 중' : '확정 전'})',
                      style: _heading,
                    ),
                    if (!held.returnable && held.checkinExpiry != null)
                      _fact('확정 기한', clockText(held.checkinExpiry!, base: now)),
                    if (held.returnable && held.remainingMinutes != null)
                      _fact('남은 시간', longRemaining(held.remainingMinutes!)),
                    const Divider(height: 24),
                  ],
                  Text('예약 순서 · $room', style: _body),
                  const SizedBox(height: 4),
                  Text(_order, style: _title),
                  const SizedBox(height: 10),
                  _fact(
                    '유지 종료',
                    status == null
                        ? _duration
                        : end == null
                        ? '직접 중지할 때까지'
                        : clockText(end, base: now),
                  ),
                  if (end != null) Text(_s.cancelAtEnd ? '종료할 때 미확정 배정만 취소해요.' : '종료할 때 배정을 취소하지 않아요.', style: _body),
                ],
              ),
            ),
            _rule,
            _renewal(),
            if (widget.autoRenewOn && widget.renewFailure != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                child: Text(
                  '연장 실패 · ${widget.renewFailure}\n좌석이 풀리면 다시 예약해요.',
                  style: _body.copyWith(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ]),
          if (status != null && (status.reserved > 0 || status.lost > 0 || status.recent.isNotEmpty))
            _panel([
              Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('실행 기록', style: _title),
                    const SizedBox(height: 4),
                    Text('배정 ${status.reserved}회 · 해제 ${status.lost}회', style: _body),
                    for (final line in status.recent)
                      Padding(
                        padding: const EdgeInsets.only(top: 9),
                        child: Text(line, style: _body),
                      ),
                  ],
                ),
              ),
            ]),
        ],
      );
    },
  );
}

/// 도면이 없는 열람실에서 번호 카드로 좌석을 고르는 화면.
class _SeatGridPage extends StatelessWidget {
  const _SeatGridPage({
    required this.title,
    required this.seats,
    required this.selected,
    required this.onTap,
    required this.onClear,
  });

  final String title;
  final List<Seat> seats;
  final List<String> selected;
  final void Function(Seat) onTap;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final sorted = List<Seat>.of(seats)
      ..sort((a, b) {
        final x = int.tryParse(a.code), y = int.tryParse(b.code);
        return x != null && y != null ? x.compareTo(y) : a.code.compareTo(b.code);
      });
    return Scaffold(
      appBar: AppBar(
        title: Text('${selected.length}개 선택 · $title', maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          TextButton(onPressed: selected.isEmpty ? null : onClear, child: const Text('모두 해제')),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('완료')),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SeatLegend(),
              const SizedBox(height: 12),
              SeatGrid(seats: sorted, selected: selected, onTap: onTap),
            ],
          ),
        ),
      ),
    );
  }
}
