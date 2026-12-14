import 'package:flutter/material.dart';

import 'api.dart';
import 'auto_renewer.dart';
import 'seat_keeper.dart' show KeepPhase, KeepStatus;
import 'widgets.dart';

/// 자동 연장이 지금 어떤 상태인지. 내 좌석 화면과 메인 화면이 같은 말로 보여 주려고 한곳에 모았다.
class RenewView {
  const RenewView({
    required this.enabled,
    required this.active,
    required this.sessionRunning,
    required this.threshold,
    required this.retryAfter,
    this.status,
    this.hunting = false,
    this.keeping = false,
  });

  /// 빈 좌석을 노리는 예약이 지금 도는 중인지. 도는 중에 좌석을 내놓으면 그 예약도 멈춘다 (안 그러면 곧바로 다시 잡는다).
  final bool hunting;

  /// 좌석 유지가 도는 중인지. 도는 중에 좌석을 내놓으면 좌석 유지도 멈춘다 (안 그러면 곧바로 다시 예약한다).
  final bool keeping;

  /// 스위치 값 (켜 두었는지).
  final bool enabled;

  /// 연장을 지켜보는 루프가 지금 실제로 돌고 있는지. 스위치를 켜 두기만 하고 시작하지 않았으면 false.
  final bool active;

  /// 예약 또는 연장 실행이 도는 중인지.
  final bool sessionRunning;
  final Duration threshold, retryAfter;

  /// 연장 루프가 마지막으로 본 것. [active] 일 때만 의미가 있다.
  final RenewStatus? status;
}

/// 오늘은 시각만, 내일은 '내일', 그 밖의 날짜는 월·일을 표시한다.
String clockText(DateTime t, {DateTime? base}) {
  final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  final sameDay = base == null || (t.year == base.year && t.month == base.month && t.day == base.day);
  if (sameDay) return hm;
  final tomorrow = DateTime.utc(base.year, base.month, base.day + 1);
  return DateTime.utc(t.year, t.month, t.day) == tomorrow ? '내일 $hm' : '${t.month}월 ${t.day}일 $hm';
}

/// 연장이 언제 시작되는지 한 줄로. 모르면 null.
///  - 이용 시작 전이면 "아직 이용을 시작하기 전이에요"
///  - 남은 시간이 문턱 이하면 "지금 연장할 시간이에요"
///  - 아니면 "연장은 14:10쯤 시작해요" (확인한 시각 + (남은 시간 - 문턱))
String? renewTimingText(MyCharge held, DateTime checkedAt, Duration threshold) {
  if (!held.returnable && held.renewable != true) {
    final exp = held.checkinExpiry;
    if (exp == null || !exp.isAfter(checkedAt)) return '아직 이용을 시작하기 전이에요';
    return '아직 이용을 시작하기 전이에요 · ${clockText(exp, base: checkedAt)}까지 도서관 안에서 배정확정이 필요해요';
  }
  final rem = held.remainingMinutes;
  if (rem == null) return null;
  final limit = threshold.inMinutes;
  if (rem <= limit) return '지금 연장할 시간이에요';
  return '연장은 ${clockText(checkedAt.add(Duration(minutes: rem - limit)), base: checkedAt)}쯤 시작해요';
}

/// 메뉴의 "내 좌석". 지금 갖고 있는 좌석과 남은 시간, 그리고 자동 연장의 스위치와 동작 상태를 한 화면에 보여 준다.
class MySeatPage extends StatefulWidget {
  const MySeatPage({
    super.key,
    required this.loggedIn,
    required this.load,
    required this.view,
    this.keepStatus,
    this.onKeep,
    required this.onToggle,
    required this.onStart,
    required this.onLogin,
    required this.onReturn,
    required this.onCheckArrival,
  });

  final bool loggedIn;

  /// 서버에서 내 좌석을 읽어 온다. 실패하면 예외를 던진다.
  final Future<List<MyCharge>> Function() load;
  final RenewView view;
  final KeepStatus? keepStatus;
  final ValueChanged<MyCharge>? onKeep;

  /// 자동 연장 스위치를 바꿨다.
  final void Function(bool on) onToggle;

  /// 스위치는 켜져 있는데 아직 동작하지 않을 때 "자동 연장만 시작" 을 눌렀다.
  final VoidCallback onStart;

  /// 로그인한다 (로그인이 안 돼 있을 때 보이는 버튼).
  final Future<void> Function() onLogin;

  /// 이 좌석을 반납한다 (이용 시작 전이면 배정 취소). 성공하면 null, 실패하면 사용자에게 보일 이유.
  final Future<String?> Function(MyCharge seat) onReturn;

  /// 서버에 "지금 도서관 안에 와 있는지" 한 번 묻는다. [roomId] 는 갖고 있는 좌석의 열람실(없으면 null, 화면이 알아서 정한다).
  /// 실패하면 예외를 던진다.
  final Future<ArrivalCheck> Function(int? roomId) onCheckArrival;

  @override
  State<MySeatPage> createState() => _MySeatPageState();
}

class _MySeatPageState extends State<MySeatPage> {
  List<MyCharge>? _charges;
  DateTime? _at; // _charges 를 확인한 시각
  Object? _error;
  bool _loading = false;
  int _request = 0;
  int _session = 0;
  int _arrivalRequest = 0;
  int? _returnErrorId;
  int? _returningId; // 반납을 요청하고 기다리는 중인 좌석 (예약 번호)
  String? _returnError; // 마지막 반납 시도가 실패한 이유
  bool _arriving = false; // 도서관 안 확인을 요청하고 기다리는 중
  ArrivalCheck? _arrival; // 마지막 확인 결과
  DateTime? _arrivalAt;
  Object? _arrivalError; // 마지막 확인이 요청 자체를 못 한 이유 (연결 오류·로그인 거절)

  @override
  void initState() {
    super.initState();
    if (widget.loggedIn) _refresh();
  }

  @override
  void didUpdateWidget(MySeatPage old) {
    super.didUpdateWidget(old);
    if (!widget.loggedIn) {
      ++_session;
      ++_arrivalRequest;
      _arriving = false;
      _returningId = null;
      ++_request;
      _loading = false;
      _charges = null;
      _at = null;
      _error = null;
      _returnError = null;
      _arrival = null;
      _arrivalAt = null;
      _arrivalError = null;
      return;
    }
    if (!old.loggedIn) _refresh();
    final renew = widget.view.status;
    if (widget.view.active && renew != null && renew != old.view.status && renew.errorStreak == 0) {
      _acceptSnapshot(renew.checkedAt, renew.held);
    }
    final keep = widget.keepStatus;
    // 빈자리 탐색 중간 보고는 열람실 목록만 조회하므로 내 배정의 최신 상태로 쓰지 않는다.
    if (keep != null && keep != old.keepStatus &&
        (keep.phase == KeepPhase.holding || (keep.phase == KeepPhase.acquiring && keep.hunt == null))) {
      _acceptSnapshot(keep.checkedAt, keep.held);
    }
  }

  void _acceptSnapshot(DateTime checkedAt, MyCharge? held) {
    if (_at != null && !checkedAt.isAfter(_at!)) return;
    ++_request; // 먼저 시작한 수동 조회가 나중에 도착해도 새 배정을 덮지 않게 한다.
    _loading = false;
    _replaceCharges(held == null ? const [] : [held]);
    _at = checkedAt;
    _error = null;
  }

  void _replaceCharges(List<MyCharge> list) {
    if (_charges?.firstOrNull?.roomId != list.firstOrNull?.roomId) {
      ++_arrivalRequest;
      _arriving = false;
      _arrival = null;
      _arrivalAt = null;
      _arrivalError = null;
    }
    if (!list.any((c) => c.id == _returnErrorId)) _returnError = null;
    _charges = list;
  }

  Future<void> _refresh() async {
    if (_loading || !widget.loggedIn) return;
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.load();
      if (!mounted || request != _request) return;
      setState(() {
        _replaceCharges(list);
        _at = DateTime.now();
      });
    } catch (e) {
      if (mounted && request == _request) setState(() => _error = e);
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  /// 되돌릴 수 없는 일이라 한 번 더 묻고, 확인하면 반납한다. 성공하면 목록을 다시 읽어 온다.
  Future<void> _confirmReturn(MyCharge c) async {
    final session = _session;
    final inUse = c.returnable;
    final label = c.roomName.isEmpty ? '${c.seatCode}번 좌석' : '${c.roomName} ${c.seatCode}번 좌석';
    final scheme = Theme.of(context).colorScheme;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        scrollable: true,
        title: Text(inUse ? '좌석을 반납할까요?' : '좌석 배정을 취소할까요?'),
        content: Text(
            (inUse
                    ? '$label을 반납하면 더 이상 쓸 수 없고, 다시 앉으려면 새로 예약해야 해요. 자동 연장도 멈춰요.'
                    : '$label 배정을 취소하면 이 좌석은 사라지고, 다시 앉으려면 새로 예약해야 해요. 자동 연장도 멈춰요.')
                .keepWords +
            (widget.view.hunting ? '\n\n${'지금 좌석을 노리는 예약도 같이 멈춰요. 안 그러면 내놓은 좌석을 바로 다시 잡아 버려요.'.keepWords}' : '') +
            (widget.view.keeping ? '\n\n${'지금 좌석 유지도 같이 멈춰요. 안 그러면 내놓은 좌석을 바로 다시 예약해요.'.keepWords}' : '')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('아니요')),
          TextButton(
            onPressed: () => Navigator.pop(d, true),
            style: TextButton.styleFrom(foregroundColor: scheme.error),
            child: Text(inUse ? '반납' : '배정 취소'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || session != _session || _returningId != null) return;
    if (_charges?.any((s) => s.id == c.id && s.seatId == c.seatId && s.returnable == inUse) != true) return;
    setState(() {
      _returningId = c.id;
      _returnError = null;
    });
    String? why;
    try {
      why = await widget.onReturn(c);
    } catch (_) {
      why = '처리 결과를 확인하지 못했어요. 내 좌석을 새로고침해 주세요.';
    }
    if (!mounted || session != _session) return;
    setState(() {
      _returningId = null;
      _returnErrorId = c.id;
      _returnError = why;
      if (why == null) {
        // 반납 전에 시작한 조회는 무효화하고 반납한 배정만 제거한다.
        ++_request;
        _loading = false;
        _replaceCharges(_charges!.where((s) => s.id != c.id).toList());
      }
    });
    if (why == null) await _refresh(); // 반납됐으니 목록을 다시 읽어 "갖고 있는 좌석이 없어요"가 보이게
  }

  /// 서버에 도서관 안에 와 있는지 묻는다. 읽기만 하는 요청이라 눌러도 좌석·예약에는 아무 영향이 없다.
  Future<void> _checkArrival() async {
    if (_arriving || !widget.loggedIn) return;
    final request = ++_arrivalRequest;
    setState(() {
      _arriving = true;
      _arrival = null;
      _arrivalAt = null;
      _arrivalError = null;
    });
    try {
      final room = (_charges != null && _charges!.isNotEmpty) ? _charges!.first.roomId : null;
      final r = await widget.onCheckArrival(room);
      if (!mounted || request != _arrivalRequest) return;
      setState(() {
        _arrival = r;
        _arrivalAt = DateTime.now();
      });
    } catch (e) {
      if (mounted && request == _arrivalRequest) setState(() => _arrivalError = e);
    } finally {
      if (mounted && request == _arrivalRequest) setState(() => _arriving = false);
    }
  }

  String _errorText(Object e) {
    if (e is LoginException) return '로그인에 실패했어요. 학번과 비밀번호를 확인해 주세요.';
    if (e is SessionException) return '로그인이 풀렸어요. 다시 로그인해 주세요.';
    return '내 좌석을 불러오지 못했어요. 잠시 뒤 다시 시도해 주세요.';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('내 좌석'),
        actions: [
          IconButton(
            tooltip: '새로고침',
            onPressed: widget.loggedIn && !_loading ? _refresh : null,
            icon: _loading
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                _seatSection(context),
                const SizedBox(height: 12),
                _renewCard(context),
                if (widget.loggedIn) ...[
                  const SizedBox(height: 12),
                  _arrivalCard(context),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _box(BuildContext context, {required Widget child}) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
        ),
        child: child,
      );

  Widget _seatSection(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dim = TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant);
    if (!widget.loggedIn) {
      return _box(
        context,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('로그인하면 내 좌석을 볼 수 있어요.', style: dim),
          const SizedBox(height: 10),
          FilledButton.tonal(onPressed: widget.onLogin, child: const Text('로그인')),
        ]),
      );
    }
    final charges = _charges;
    if (_error != null && (charges == null || charges.isEmpty)) {
      return _box(
        context,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(_errorText(_error!), style: TextStyle(fontSize: 13.5, color: scheme.error)),
          const SizedBox(height: 10),
          OutlinedButton(onPressed: _loading ? null : _refresh, child: const Text('다시 시도')),
        ]),
      );
    }
    if (charges == null) {
      return _box(context, child: const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator())));
    }
    if (charges.isEmpty) {
      return _box(
        context,
        child: Row(children: [
          Icon(Icons.event_seat_outlined, color: scheme.outline),
          const SizedBox(width: 12),
          Expanded(child: Text('지금 갖고 있는 좌석이 없어요.', style: dim)),
        ]),
      );
    }
    return Column(children: [
      for (final c in charges) _seatCard(context, c),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('${_errorText(_error!)} (위는 마지막으로 확인한 내용이에요)', style: TextStyle(fontSize: 12.5, color: scheme.error)),
        ),
    ]);
  }

  Widget _seatCard(BuildContext context, MyCharge c) {
    final scheme = Theme.of(context).colorScheme;
    final at = _at ?? DateTime.now();
    final rem = c.remainingMinutes;
    final inUse = c.returnable;
    final label = c.roomName.isEmpty ? '${c.seatCode}번' : '${c.roomName} · ${c.seatCode}번';
    Widget row(String name, String value) => Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            SizedBox(width: 78, child: Text(name, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant))),
            Expanded(child: Text(value, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600))),
          ]),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: _box(
        context,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(label, style: const TextStyle(fontSize: 20, height: 1.4, fontWeight: FontWeight.bold)),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: inUse ? const Color(0xFFE6F4E8) : const Color(0xFFFFF3E0),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(inUse ? '이용 중' : '이용 시작 전',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: inUse ? kGreen : const Color(0xFFE65100))),
            ),
          ]),
          const SizedBox(height: 6),
          row('남은 시간', rem == null ? '알 수 없어요' : longRemaining(rem)),
          if (rem != null) row('종료 예정', clockText(at.add(Duration(minutes: rem)), base: at)),
          row('확인한 시각', clockText(at)),
          if (!inUse && c.checkinExpiry != null) row('확정 기한', clockText(c.checkinExpiry!, base: at)),
          if (c.renewable == true)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text('지금 연장할 수 있어요.', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kGreen)),
            ),
          if (!inUse)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                  (c.checkinExpiry == null
                          ? '배정만 된 상태예요. 이용을 시작하면 연장할 수 있어요.'
                          : '배정만 된 상태예요. 확정 기한까지 도서관 안에서 배정확정(출입 확인)을 하지 않으면 배정이 사라질 수 있어요. '
                              '이용을 시작하면 연장할 수 있어요.')
                      .keepWords,
                  style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
            ),
          const SizedBox(height: 12),
          if (widget.onKeep != null && (widget.view.keeping || c.roomId != null)) ...[
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _returningId != null || _loading ? null : () => widget.onKeep!(c),
                icon: const Icon(Icons.event_seat_outlined, size: 20),
                label: Text(widget.view.keeping ? '좌석 유지 상태 보기' : '${c.seatCode}번 좌석 유지하기'),
              ),
            ),
            const SizedBox(height: 8),
          ],
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _returningId != null || _loading ? null : () => _confirmReturn(c),
              style: OutlinedButton.styleFrom(
                foregroundColor: scheme.error,
                side: BorderSide(color: scheme.error.withValues(alpha: 0.5)),
              ),
              icon: _returningId == c.id
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.event_busy, size: 18),
              label: Text(_returningId == c.id ? (inUse ? '반납하는 중…' : '취소하는 중…') : (inUse ? '반납하기' : '배정 취소하기')),
            ),
          ),
          if (_returnError != null && _returnErrorId == c.id)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_returnError!.keepWords,
                  style: TextStyle(fontSize: 12.5, height: 1.4, fontWeight: FontWeight.w600, color: scheme.error)),
            ),
        ]),
      ),
    );
  }

  Widget _renewCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final v = widget.view;
    final retry = v.retryAfter.inMinutes > 0 ? '${v.retryAfter.inMinutes}분 뒤' : '잠시 뒤';
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(children: [
        SwitchListTile(
          contentPadding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
          secondary: Icon(Icons.autorenew, color: scheme.primary),
          title: const Text('자동 연장', style: TextStyle(fontWeight: FontWeight.w600)),
          value: v.enabled,
          onChanged: widget.onToggle,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '종료 ${v.threshold.inMinutes}분 전부터 연장을 시도해요. 실패하면 $retry 다시 시도해요.'.keepWords,
              style: TextStyle(fontSize: 14, height: 1.45, color: scheme.onSurfaceVariant),
            ),
          ),
        ),
        const Divider(height: 1),
        Padding(padding: const EdgeInsets.all(16), child: _renewStatus(context)),
      ]),
    );
  }

  /// 서버가 지금 나를 도서관 안으로 보는지 (입구 게이트 확인). 자동 연장이 연장 직전에 하는 것과 같은 확인이다.
  Widget _arrivalCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dim = TextStyle(fontSize: 13, height: 1.4, color: scheme.onSurfaceVariant);
    final r = _arrival;
    final at = _arrivalAt;

    Widget result(IconData icon, Color color, String title, {String? detail}) => Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(icon, size: 20, color: color),
              const SizedBox(width: 8),
              Expanded(child: Text(title.keepWords, style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: color))),
            ]),
            if (at != null)
              Padding(padding: const EdgeInsets.only(top: 3), child: Text('${clockText(at)} 확인', style: dim)),
            if (detail != null) Padding(padding: const EdgeInsets.only(top: 3), child: Text(detail.keepWords, style: dim)),
          ]),
        );

    Widget? shown;
    if (r != null) {
      if (r.confirmed) {
        shown = result(Icons.check_circle, kGreen, '도서관 안에 있는 것으로 확인됐어요');
      } else if (r.accepted) {
        shown = result(Icons.remove_circle_outline, const Color(0xFFE65100), '도서관 안에서는 확인되지 않았어요',
            detail: '도서관 밖이거나, 서버가 출입을 아직 확인하지 못했을 때 이렇게 나와요.');
      } else {
        final why = '${r.code} ${r.message}'.trim();
        shown = result(Icons.error_outline, scheme.error, '서버가 확인을 거절했어요', detail: why.isEmpty ? null : why);
      }
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.meeting_room_outlined, color: scheme.primary),
          const SizedBox(width: 10),
          const Expanded(child: Text('도서관 안 확인', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
        ]),
        const SizedBox(height: 4),
        Text('입구 게이트 출입 기록을 서버에 물어봐요.'.keepWords, style: dim),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: _arriving ? null : _checkArrival,
          icon: _arriving
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.travel_explore, size: 18),
          label: Text(_arriving ? '확인하는 중…' : '지금 확인'),
        ),
        if (_arrivalError != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(_arrivalErrorText(_arrivalError!).keepWords,
                style: TextStyle(fontSize: 12.5, height: 1.4, fontWeight: FontWeight.w600, color: scheme.error)),
          ),
        ?shown,
      ]),
    );
  }

  String _arrivalErrorText(Object e) {
    if (e is LoginException) return '로그인에 실패했어요. 학번과 비밀번호를 확인해 주세요.';
    if (e is SessionException) return '로그인이 풀렸어요. 다시 로그인해 주세요.';
    return '확인하지 못했어요. 잠시 뒤 다시 시도해 주세요.';
  }

  /// 자동 연장이 "지금 실제로" 하고 있는 일.
  Widget _renewStatus(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final v = widget.view;
    final dim = TextStyle(fontSize: 13, height: 1.4, color: scheme.onSurfaceVariant);

    Widget head(IconData icon, Color color, String title) => Row(children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: color))),
        ]);

    if (!v.enabled) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        head(Icons.pause_circle_outline, scheme.outline, '꺼져 있어요'),
        const SizedBox(height: 4),
        Text('좌석 이용 시간이 끝나도 연장하지 않아요.', style: dim),
      ]);
    }
    if (!v.active) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        head(Icons.schedule, scheme.onSurfaceVariant, '자동 연장 대기 중'),
        const SizedBox(height: 4),
        Text(
            (v.sessionRunning
                    ? '잠시 뒤 자동 연장을 시작해요.'
                    : '좌석 유지나 예약을 시작하면 자동 연장도 함께 시작해요.')
                .keepWords,
            style: dim),
        if (!v.sessionRunning) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(onPressed: widget.onStart, icon: const Icon(Icons.play_arrow), label: const Text('자동 연장만 시작')),
        ],
      ]);
    }

    final st = v.status;
    final held = st?.held;
    final lines = <Widget>[];
    void line(String text, {bool bad = false}) => lines.add(Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Text(text.keepWords,
              style: TextStyle(fontSize: 13, height: 1.4, color: bad ? scheme.error : scheme.onSurfaceVariant, fontWeight: bad ? FontWeight.w600 : null)),
        ));
    if (st == null) {
      line('내 좌석을 확인하는 중…');
    } else if (held == null) {
      line('연장할 좌석이 아직 없어요. 좌석이 생기면 지켜봐요.');
    } else {
      final timing = renewTimingText(held, st.checkedAt, v.threshold);
      if (timing != null) line(timing);
      line('마지막 확인 ${clockText(st.checkedAt)}');
    }
    if (st != null && st.renewed > 0) line('이번 실행에서 ${st.renewed}번 연장했어요.');
    if (st != null && st.failStreak > 0) {
      final retry = v.retryAfter.inMinutes > 0 ? '${v.retryAfter.inMinutes}분마다' : '잠시 뒤';
      line('연장에 실패했어요 (${st.lastFailure}). $retry 다시 시도해요.', bad: true);
    }
    if (st != null && st.errorStreak > 0) line('서버 응답이 불안정해요 (${st.errorStreak}번째). 자동으로 계속 시도해요.', bad: true);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      head(Icons.autorenew, kGreen, '동작 중'),
      ...lines,
    ]);
  }
}
