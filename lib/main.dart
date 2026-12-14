import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:dio/dio.dart' show CancelToken, DioException;
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'auto_renewer.dart';
import 'keep_seat_page.dart';
import 'my_seat_page.dart';
import 'reservation_runner.dart';
import 'run_state.dart';
import 'seat_keeper.dart';
import 'seat_layout.dart';
import 'seat_map.dart';
import 'services.dart';
import 'shared_login.dart';
import 'update_check.dart';
import 'widgets.dart';

void main() {
  runZonedGuarded(() {
    WidgetsFlutterBinding.ensureInitialized();
    // 잡히지 않은 오류를 기록해 둔다. 폰에서 문제가 생기면 "메뉴 > 오류 기록"에서 복사해 보낼 수 있다.
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      CrashLog.record(details.exception, details.stack);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      CrashLog.record(error, stack);
      return true;
    };
    runApp(App(services: AppServices.real()));
  }, (error, stack) => CrashLog.record(error, stack));
}

class App extends StatelessWidget {
  const App({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: '도서관 좌석 예약',
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF3182F6)).copyWith(
            primary: const Color(0xFF1B64DA),
            primaryContainer: const Color(0xFFE8F3FF),
            onPrimaryContainer: const Color(0xFF1957C2),
            onSurface: const Color(0xFF191F28),
            onSurfaceVariant: const Color(0xFF4E5968),
            outline: const Color(0xFF6B7684),
            outlineVariant: const Color(0xFFE5E8EB),
            surface: Colors.white,
            error: const Color(0xFFD22030),
          ),
          useMaterial3: true,
          fontFamily: 'Pretendard',
          scaffoldBackgroundColor: kAppBg,
          appBarTheme: const AppBarTheme(
            backgroundColor: kAppBg,
            surfaceTintColor: Colors.transparent,
            scrolledUnderElevation: 0,
            centerTitle: false,
            titleTextStyle: TextStyle(fontFamily: 'Pretendard', fontSize: 22, fontWeight: FontWeight.bold, color: Color(0xFF191F28)),
          ),
          inputDecorationTheme: InputDecorationTheme(
            filled: true,
            fillColor: const Color(0xFFF9FAFB),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: Color(0xFFD1D6DB)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: Color(0xFF3182F6), width: 2),
            ),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          filledButtonTheme: FilledButtonThemeData(
            style: FilledButton.styleFrom(
              minimumSize: const Size(48, 48),
              textStyle: const TextStyle(fontFamily: 'Pretendard', fontSize: 16, fontWeight: FontWeight.w600),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
          ),
          outlinedButtonTheme: OutlinedButtonThemeData(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(48, 46),
              side: const BorderSide(color: Color(0xFFD1D6DB)),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              textStyle: const TextStyle(fontFamily: 'Pretendard', fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
          chipTheme: ChipThemeData(
            backgroundColor: const Color(0xFFF2F4F6),
            selectedColor: const Color(0xFFE8F3FF),
            side: BorderSide.none,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            checkmarkColor: const Color(0xFF1B64DA),
            labelStyle: const TextStyle(fontFamily: 'Pretendard', fontSize: 14,
                fontWeight: FontWeight.w600, color: Color(0xFF333D4B)),
            secondaryLabelStyle: const TextStyle(fontFamily: 'Pretendard', fontSize: 14,
                fontWeight: FontWeight.w600, color: Color(0xFF1957C2)),
          ),
          switchTheme: SwitchThemeData(
            trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
            thumbColor: const WidgetStatePropertyAll(Colors.white),
            trackColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected)
                ? const Color(0xFF1B64DA) : const Color(0xFFB0B8C1)),
          ),
          dividerTheme: const DividerThemeData(color: Color(0xFFE5E8EB), thickness: 1),
          dialogTheme: DialogThemeData(
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          ),
          snackBarTheme: SnackBarThemeData(
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        home: services.wrapRoot(HomePage(services: services)),
      );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.services});

  final AppServices services;

  @override
  State<HomePage> createState() => _HomePageState();
}

/// 예약의 진행 단계. 시작/멈추는 중에는 버튼을 막아서 두 번 눌러도 루프가 겹쳐 돌지 않게 한다.
enum _Phase { idle, starting, running, stopping }

/// 화면 맨 위에 남겨 두는 마지막 결과 안내 (배정 완료, 중단 사유, 중간에 멈춤 등).
class _Notice {
  const _Notice({required this.title, required this.body, this.good = false});
  final String title;
  final String body;
  final bool good;
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  static const _minIntervalSec = 1.0;
  static const _defaultRoomId = 53;

  final _id = TextEditingController();
  final _pw = TextEditingController();
  final _interval = TextEditingController(text: '1.5');

  late LibraryApi _api = widget.services.newApi();
  bool _loggedIn = false;
  int _accountGeneration = 0;
  Future<LibraryApi>? _refreshingLogin;
  bool _loggingIn = false;
  bool _savePw = true;

  List<Room> _rooms = [];
  bool _loadingRooms = false;
  String? _roomsError;
  int? _roomId = _defaultRoomId;

  List<Seat> _seatsApi = []; // API 순서 그대로 (도면은 순번으로 좌석을 찾는다)
  List<Seat> _seats = []; // 번호순 (목록 보기, 번호 범위 선택용)
  SeatLayout? _layout; // 홈페이지 도면이 있는 열람실만
  int _roomChoice = 0;
  int _seatRequest = 0;
  bool _seatsStale = false;
  bool _loadingSeats = false;
  List<String> _selected = []; // 선택한 순서 = 우선순위

  _Phase _phase = _Phase.idle;

  /// 시작 중, 도는 중, 멈추는 중 모두 true. 설정을 바꾸는 컨트롤을 잠그는 데 쓴다.
  bool get _running => _phase != _Phase.idle;
  ReservationRunner? _runner; // 좌석을 노리는 중일 때만 있다 (좌석을 받으면 끝난다)
  SeatRenewer? _renewer; // 자동 연장이 켜져 있으면 예약이 시작될 때부터 끝날 때까지 같이 돈다
  // 조회마다 바뀌는 값은 화면 전체가 아니라 실행 배너만 다시 그리도록 따로 둔다.
  final _runStatus = ValueNotifier<RunStatus?>(null);
  final _renewStatus = ValueNotifier<RenewStatus?>(null);
  _Notice? _lastResult;
  DateTime? _lastBeat;
  DateTime? _lastNotif;
  String? _lastServiceText;

  /// 이용 종료 전에 내 좌석을 자동으로 연장할지. 기본으로 켜져 있다.
  bool _autoRenew = true;

  /// 이번 실행이 빈 좌석을 노리는 예약을 포함하는지. false 면 갖고 있는 좌석의 연장만 지켜보는 실행이다
  /// (시작하는 중에는 아직 예약 루프가 없어서, 배너가 무엇을 하는 실행인지 이 값으로 정한다).
  bool _huntRun = false;

  /// 지금 내가 갖고 있다고 아는 좌석. 도면에서 다른 좌석과 색이 다르게 보인다.
  /// 예약에 성공했을 때, 자동 연장이 내 좌석을 확인할 때, 좌석 목록을 불러올 때 알게 된다.
  ({int? roomId, String code})? _mine;

  // ---------- 좌석 유지 (메뉴의 "좌석 유지") ----------
  SeatKeeper? _keeper; // 도는 중일 때만 있다
  final _renewHistory = RenewalHistory();
  KeepSettings? _pendingKeep;
  bool get _canSwitchToKeep => _phase == _Phase.running && _runner == null && _renewer != null;
  bool _keepStopRequested = false;
  bool _keeping = false; // 시작하는 중, 도는 중, 끝나는 중 모두 true. 예약 실행과 겹치지 않게 막는 데 쓴다
  final _keepStatus = ValueNotifier<KeepStatus?>(null);
  KeepSettings _keepSettings = const KeepSettings();
  String? _keepLastResult; // 가장 최근에 끝난 좌석 유지의 결과 한 줄 (좌석 유지 화면에 보인다)
  bool _keepStoppedForReturn = false; // 좌석을 내놓으려고 좌석 유지를 멈췄다는 표시

  /// 좌석을 노리는 예약만 멈췄다는 표시(좌석을 내놓으려고 하거나, "좌석 찾기만 멈추기"를 눌렀다). 이때는 자동 연장을 같이 멈추지 않는다.
  bool _huntStoppedAlone = false;

  /// 이번 실행에서 예약 루프가 좌석을 받고 끝났을 때 실행 배너에 보일 제목 ("12번 좌석 배정 완료").
  /// 이후에는 자동 연장만 지켜보지만, 예약은 이미 끝났다는 것이 한눈에 보이게 한다.
  String? _gotSeatTitle;

  /// 사용자가 내 좌석 화면에서 직접 반납한 뒤 연장 루프가 "좌석이 없어졌다"며 끝나는 경우, 이용이 끝났다는 안내를 또 띄우지 않으려는 표시.
  bool _returnedByUser = false;
  List<String> _crashes = [];

  /// 배터리 최적화에서 제외돼 있는지. 아니면 화면을 꺼 둘 때 폰이 앱을 멈출 수 있다.
  bool _batteryOk = true;

  // 앱 안 업데이트
  String _version = ''; // 지금 설치된 버전
  UpdateInfo? _update; // 더 높은 버전이 있으면 그 정보
  bool _canAutoInstall = false; // 컴퓨터(Windows)에서 앱이 스스로 새 버전으로 바뀔 수 있는지
  bool _checkingUpdate = false;
  bool _updating = false;
  double? _updateProgress;
  late final _runLog = RunLog(store: widget.services.logStore); // 진행 기록 (메뉴에서 연다, 앱을 껐다 켜도 남는다)
  final _uiTick = ValueNotifier<int>(0); // 화면이 다시 그려질 때마다 올라간다 (내 좌석 화면이 같은 상태를 보게)
  void Function()? _spawnRenewer; // 도는 중인 실행에 자동 연장을 새로 붙인다 (실행 중에 스위치를 켰을 때)

  Room? get _room {
    for (final r in _rooms) {
      if (r.id == _roomId) return r;
    }
    return null;
  }

  /// 지금 보고 있는 열람실에서 내가 갖고 있는 좌석 번호 (없거나 다른 열람실이면 null).
  String? get _mineHere {
    final m = _mine;
    return m != null && m.roomId != null && m.roomId == _roomId ? m.code : null;
  }

  int _mineRevision = 0;

  /// 갖고 있는 좌석을 기억한다 ([code] 가 null 이면 좌석이 없다). 바뀐 때만 화면을 다시 그린다.
  void _setMine(int? roomId, String? code) {
    _mineRevision++; // 같은 값으로 반납을 확인해도 이전 조회 응답은 무효다.
    final next = code == null ? null : (roomId: roomId, code: code);
    if (_mine == next) return;
    if (mounted) {
      setState(() => _mine = next);
    } else {
      _mine = next;
    }
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _uiTick.value++; // 내 좌석 화면이 이 화면과 같은 상태를 보게 한다
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    CrashLog.listener = (m) => _log('오류: $m'); // 잡히지 않은 오류도 진행 기록에 남긴다
    _init();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkUpdate());
  }

  Future<void> _init() async {
    await _runLog.restore(); // 지난 기록을 먼저 불러온다
    String version = '?';
    try {
      version = (await PackageInfo.fromPlatform()).version;
    } catch (_) {}
    _log('=== 앱 시작 · 버전 $version · ${widget.services.desktop ? '컴퓨터' : '폰'} ===');
    await widget.services.background.init();
    await widget.services.notifier.init();
    await _restore();
    if (!mounted) return;
    _keepSettings = await KeepSettings.load();
    if (!mounted) return;
    unawaited(_autoLogin());
    unawaited(_loadLayout());
    unawaited(_loadRooms());
    unawaited(_checkInterruptedRun());
    final crashes = await CrashLog.read();
    if (mounted) setState(() => _crashes = crashes);
    await _refreshBattery();
    await _offerBatteryOnce();
  }

  Future<void> _refreshBattery() async {
    final ok = await widget.services.background.isBatteryUnrestricted();
    if (mounted) setState(() => _batteryOk = ok);
  }

  /// 처음 실행할 때 한 번만, 배터리 제한을 풀어야 하는 이유를 알리고 시스템 허용 창을 띄운다.
  /// 거절해도 다시 묻지 않는다 (메뉴에서 언제든 다시 할 수 있다).
  Future<void> _offerBatteryOnce() async {
    if (_batteryOk || widget.services.desktop || !mounted) return; // 배터리 제한은 폰에만 있다
    final p = await SharedPreferences.getInstance();
    if (p.getBool('batteryAsked') == true || !mounted) return;
    await p.setBool('batteryAsked', true);
    if (!mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('배터리 제한을 풀어 주세요'),
        content: Text('화면을 꺼 두면 폰이 앱을 멈춰서 예약이 중간에 끊길 수 있어요. 다음 창에서 "허용"을 눌러 주세요.'.keepWords),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('나중에')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('확인')),
        ],
      ),
    );
    if (go == true) await _requestBattery();
  }

  Future<void> _requestBattery() async {
    final ok = await widget.services.background.requestBatteryUnrestricted();
    if (!mounted) return;
    setState(() => _batteryOk = ok);
    _log(ok ? '배터리 제한을 풀었어요' : '배터리 제한을 풀지 못했어요');
    _toast(ok ? '배터리 제한을 풀었어요.' : '배터리 제한이 그대로예요. 화면을 오래 꺼 두면 예약이 멈출 수 있어요.');
  }

  /// 지난번 예약이 정상적으로 끝나지 않고 앱이 사라졌는지 알아본다 (최근 앱에서 밀어 끔, 시스템 종료, 크래시).
  Future<void> _checkInterruptedRun() async {
    final r = await RunMarker.readInterrupted();
    if (r == null || !mounted) return;
    await RunMarker.end();
    final what = r.room.isEmpty ? '' : '${r.room} · ${r.seatCount}개 좌석 ';
    if (!mounted) return;
    setState(() => _lastResult = _Notice(
          title: '지난 예약이 중간에 멈췄어요',
          body: '$what감시가 ${_hm(r.lastCheck)}에 마지막으로 확인된 뒤 멈췄어요. '
              '${widget.services.desktop ? '창을 닫거나 앱이 종료되면' : '앱을 최근 앱 목록에서 밀어서 끄거나 시스템이 앱을 종료하면'} 예약도 함께 멈춰요. '
              '다시 하려면 아래에서 예약을 시작해 주세요.',
        ));
  }

  static String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  // ---------- 업데이트 ----------

  static const _updateCheckEvery = Duration(hours: 6);

  /// 최근에 확인했고 그때 새 버전이 없었는지. 앱을 켤 때마다 서버에 묻지 않으려고 쓴다.
  Future<bool> _checkedRecently() async {
    try {
      final p = await SharedPreferences.getInstance();
      final at = p.getInt('updateCheckedAt');
      if (at == null) return false;
      final age = DateTime.now().millisecondsSinceEpoch - at;
      return age >= 0 && age < _updateCheckEvery.inMilliseconds;
    } catch (_) {
      return false;
    }
  }

  Future<void> _markUpdateChecked() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt('updateCheckedAt', DateTime.now().millisecondsSinceEpoch);
    } catch (_) {}
  }

  /// 새 버전이 있는지 확인한다. 앱을 켤 때는 조용히(실패해도 아무 말 없이), 직접 누르면 결과를 알려 준다.
  /// 켤 때는 최근에 "새 버전 없음"으로 확인했다면 서버에 다시 묻지 않는다 (새 버전이 있다고 나온 동안은 매번 확인해 안내를 보여 준다).
  Future<void> _checkUpdate({bool manual = false}) async {
    if (_checkingUpdate || _updating) return;
    setState(() => _checkingUpdate = true);
    try {
      final current = (await PackageInfo.fromPlatform()).version;
      if (mounted) setState(() => _version = current);
      if (!manual && await _checkedRecently()) {
        _log('업데이트 확인을 건너뛰었어요 (최근에 확인했어요)');
        return;
      }
      final latest = await widget.services.updater.latest();
      if (!mounted) return;
      if (latest != null && isNewerVersion(current, latest.version)) {
        var auto = false;
        try {
          auto = widget.services.desktop && widget.services.installer != null && await widget.services.installer!.canInstall(latest);
        } catch (_) {}
        if (!mounted) return;
        setState(() {
          _update = latest;
          _canAutoInstall = auto;
        });
        _log('새 버전 ${latest.version} 이 있어요 (지금 $current${auto ? ', 앱 안에서 바로 업데이트할 수 있어요' : ''})');
        if (manual) _toast('새 버전 ${latest.version}이 있어요. 맨 위의 업데이트 버튼을 눌러 주세요.');
      } else {
        unawaited(_markUpdateChecked());
        _log('업데이트 확인: 최신 버전이에요 ($current)');
        if (manual) _toast('최신 버전이에요. ($current)');
      }
    } on UpdateException catch (e) {
      _log('업데이트 확인 실패: ${e.message}');
      if (manual) _toast(e.message);
    } catch (e) {
      _log('업데이트 확인 실패: $e');
      if (manual) _toast('업데이트를 확인하지 못했어요.');
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  /// 새 버전으로 바꾼다.
  ///  - 폰: 새 APK 를 내려받아 안드로이드 설치 창을 연다. 설치하면 앱이 꺼졌다 다시 켜지므로 예약이 도는 중에는 막는다.
  ///  - Windows: 새 압축 파일을 내려받아 확인한 뒤, 교체 도우미를 띄우고 앱을 끝낸다. 도우미가 파일을 바꾸고 앱을 다시 켠다 (역시 도는 중에는 막는다).
  ///  - 그 밖의 컴퓨터(macOS), 또는 Windows 에서 스스로 바꿀 수 없을 때: 새 버전을 내려받는 릴리스 웹 페이지를 열어 준다 (예약은 계속 돌아도 된다).
  Future<void> _installUpdate() async {
    final u = _update;
    if (u == null || _updating) return;
    final installer = widget.services.desktop && _canAutoInstall ? widget.services.installer : null;
    if (widget.services.desktop && installer == null) {
      final url = u.pageUrl.isNotEmpty ? u.pageUrl : 'https://github.com/$updateRepo/releases/latest';
      final ok = await widget.services.openUrl(url);
      _log(ok ? '업데이트 다운로드 페이지를 열었어요' : '업데이트 다운로드 페이지를 열지 못했어요');
      if (!ok) _toast('브라우저를 열지 못했어요. 주소를 직접 열어 주세요: $url');
      return;
    }
    if (_running || _keeping) {
      _toast('예약을 멈춘 뒤에 업데이트해 주세요.');
      return;
    }
    setState(() {
      _updating = true;
      _updateProgress = null;
    });
    _log('새 버전 ${u.version} 을 내려받아요');
    try {
      void progress(double p) {
        if (mounted) setState(() => _updateProgress = p);
      }

      if (installer != null) {
        await installer.installAndRestart(u, oldVersion: _version, onProgress: progress);
        _log('새 버전 ${u.version} 으로 바꾸려고 앱을 종료해요 (도우미가 파일을 바꾸고 앱을 다시 켜요)');
        await widget.services.quit();
        return;
      }
      final dir = await getTemporaryDirectory();
      final apk = await widget.services.updater.download(u, dir.path, onProgress: progress);
      final res = await OpenFilex.open(apk.path, type: 'application/vnd.android.package-archive');
      if (res.type != ResultType.done) {
        _log('설치 창을 열지 못했어요: ${res.message}');
        _toast('설치 창을 열지 못했어요. (${res.message})');
      } else {
        _log('내려받기를 마치고 설치 창을 열었어요');
        _toast('설치 창에서 "설치"를 눌러 주세요. 처음이면 "이 출처 허용"을 켠 뒤 다시 업데이트 버튼을 눌러 주세요.');
      }
    } on UpdateException catch (e) {
      _log('업데이트 실패: ${e.message}');
      if (installer != null) {
        // 스스로 바꾸지 못했으니 다음부터는 다운로드 페이지를 여는 방식으로 돌아간다.
        if (mounted) setState(() => _canAutoInstall = false);
        _toast('${e.message} 다운로드 페이지에서 직접 받아 주세요.');
      } else {
        _toast(e.message);
      }
    } catch (e) {
      _log('업데이트 실패: $e');
      if (installer != null && mounted) setState(() => _canAutoInstall = false);
      _toast('업데이트에 실패했어요. 잠시 후 다시 시도해 주세요.');
    } finally {
      if (mounted) {
        setState(() {
          _updating = false;
          _updateProgress = null;
        });
      }
    }
  }

  Future<void> _loadLayout() async {
    final id = _roomId;
    SeatLayout? layout;
    try {
      layout = id == null ? null : await widget.services.layoutFor(id);
    } catch (e) {
      _log('도면을 읽지 못해 좌석 번호 목록을 사용해요: $e');
    }
    if (mounted && id == _roomId) setState(() => _layout = layout);
  }

  // ---------- 저장 / 복원 ----------

  Future<void> _restore() async {
    final p = await SharedPreferences.getInstance();
    final id = await widget.services.secure.read('id');
    final pw = await widget.services.secure.read('pw');
    final roomId = p.getInt('roomId') ?? _defaultRoomId;
    if (!mounted) return;
    setState(() {
      _id.text = id ?? '';
      _pw.text = pw ?? '';
      _savePw = pw != null || id == null;
      _interval.text = p.getString('interval') ?? '1.5';
      _autoRenew = p.getBool('autoRenew') ?? true;
      _roomId = roomId;
      _selected = p.getStringList('sel_$roomId') ?? [];
    });
  }

  /// 이미 좌석을 갖고 있을 때만 불린다 (예약 루프가 시작할 때 내 좌석을 확인하고 부른다).
  /// 좌석을 잃을 수 있다는 경고는 이때만 보여 준다. 앱이 보이지 않으면 물을 수 없으니 바꾸지 않는다.
  Future<bool> _askReplace(MyCharge held, int rank, {String? target}) async {
    if (!mounted || !_inForeground) return false;
    final where = held.roomName.isEmpty ? '${held.seatCode}번' : '${held.roomName} ${held.seatCode}번';
    final what = held.returnable ? '이용 중인' : '예약한';
    final inList = target != null
        ? '기존 좌석을 내놓고 $target 예약을 한 번 시도해요.'
        : rank > 0
        ? '이 좌석은 선택한 목록에도 있어요. ${held.seatCode}번보다 먼저 고른 좌석이 나면 반납하고 바꾸고, 그보다 뒤에 고른 좌석으로는 바꾸지 않아요.'
        : '선택한 좌석이 나면 ${held.seatCode}번을 반납하고 바꿔요.';
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        scrollable: true,
        title: Text('${held.seatCode}번 좌석을 반납하고 바꿀까요?'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('지금 $what $where 좌석이 있어요. $inList'.keepWords),
          const SizedBox(height: 12),
          Text('바꾸다 실패하면 좌석을 잃을 수 있어요.'.keepWords,
              style: TextStyle(fontSize: 12.5, color: Theme.of(c).colorScheme.error)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('아니요')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('바꾸기')),
        ],
      ),
    );
    return ok == true;
  }

  /// 열람실과 고른 좌석만 저장한다 (좌석을 누를 때마다 불리므로 가볍게 유지한다).
  Future<void> _saveSelection() async {
    final room = _roomId;
    if (room == null) return;
    final selected = List<String>.of(_selected);
    final p = await SharedPreferences.getInstance();
    await p.setInt('roomId', room);
    await p.setStringList('sel_$room', selected);
  }

  /// 자동 연장 스위치. 실행 중이면 바로 적용하고(켜면 도는 실행에 붙이고, 끄면 연장만 멈춘다),
  /// 멈춰 있을 때 켜면 지금 좌석이 있는지 보고 곧바로 지켜보기 시작한다.
  Future<void> _setAutoRenew(bool on, {bool startIfIdle = true}) async {
    if (_autoRenew == on || _phase == _Phase.starting || _phase == _Phase.stopping) return;
    setState(() => _autoRenew = on);
    _log('자동 연장을 ${on ? '켰어요' : '껐어요'}');
    if (_keeping || _phase == _Phase.running) {
      if (on) {
        _spawnRenewer?.call();
      } else {
        _renewer?.stop();
      }
    } else if (on && startIfIdle) {
      unawaited(_startRenewIfSeat());
    }
    final p = await SharedPreferences.getInstance();
    await p.setBool('autoRenew', on);
  }

  /// 멈춰 있을 때 스위치를 켰다: 지금 좌석이 있으면 바로 연장을 지켜보기 시작한다.
  Future<void> _startRenewIfSeat() async {
    if (_phase != _Phase.idle) return;
    if (!_loggedIn) {
      _toast('자동 연장을 켰어요. 로그인한 뒤 "자동 연장만 시작"을 누르면 지켜봐요.');
      return;
    }
    try {
      final mine = await _api.myCharges();
      if (!mounted || _phase != _Phase.idle || !_autoRenew) return;
      if (mine.isEmpty) {
        _log('자동 연장을 켰지만 지금 갖고 있는 좌석이 없어요');
        _toast('자동 연장을 켰어요. 지금 갖고 있는 좌석이 없어요. 좌석을 잡은 뒤 "자동 연장만 시작"을 눌러 주세요.');
        return;
      }
    } catch (e) {
      _log('내 좌석을 확인하지 못했어요: $e');
      _toast('자동 연장을 켰어요. 내 좌석을 확인하지 못했어요. 나중에 "자동 연장만 시작"을 눌러 주세요.');
      return;
    }
    await _start(renewOnly: true);
  }

  /// 저장된 계정으로 새로 로그인한 API 를 돌려주고 화면이 쓰는 API 로 바꾼다. 거절되면 [LoginException].
  Future<LibraryApi> _relogin() => _refreshLogin(_id.text.trim(), _pw.text);

  // 화면과 예약·연장 작업이 동시에 실패해도 같은 로그인 요청을 기다린다.
  Future<LibraryApi> _refreshLogin(String uid, String pw) {
    final generation = _accountGeneration;
    return _refreshingLogin ??= () async {
      try {
        final api = widget.services.newApi();
        await api.login(uid, pw);
        if (!mounted || generation != _accountGeneration) throw SessionException('계정이 변경됐어요.');
        _api = api;
        if (!_loggedIn) setState(() => _loggedIn = true);
        return api;
      } finally {
        if (generation == _accountGeneration) _refreshingLogin = null;
      }
    }();
  }

  void _invalidateAccountRequests() {
    _finishTap(discard: true);
    _accountGeneration++;
    _mineRevision++;
    _refreshingLogin = null;
    _seatRequest++;
    _loadingSeats = false;
    _seatsStale = false;
    _seats = [];
    _seatsApi = [];
    _mine = null;
  }

  bool get _hasAccount => _id.text.trim().isNotEmpty && _pw.text.isNotEmpty;

  /// 내 좌석 화면의 "반납하기"(이용 시작 전이면 "배정 취소"). 성공하면 null, 실패하면 화면에 보일 이유를 돌려준다.
  /// 반납은 되돌릴 수 없으므로 화면에서 확인을 받은 뒤에만 불린다. 도는 자동 연장은 좌석이 없어진 것을 바로 알아채고 끝난다.
  Future<String?> _returnSeat(MyCharge c) async {
    var inUse = c.returnable;
    var what = inUse ? '반납' : '배정 취소';
    final label = '${c.roomName.isEmpty ? '' : '${c.roomName} '}${c.seatCode}번 좌석';
    final generation = _accountGeneration;
    Future<Map<String, dynamic>> call() => inUse ? _api.returnCharge(c.id) : _api.cancelCharge(c.id);

    // 확인 창에 나온 배정만 처리한다. 같은 자리라도 새로 배정됐다면 다시 확인받는다.
    Future<bool> stillHeld({required bool allowLogin}) async {
      try {
        final list = await (allowLogin ? _loadMine() : _api.myCharges());
        if (!mounted || generation != _accountGeneration) return false;
        final current = list.where((x) => x.id == c.id && x.roomId == c.roomId && x.seatCode == c.seatCode).firstOrNull;
        if (current == null) return false;
        if (current.returnable != inUse) {
          inUse = current.returnable;
          what = inUse ? '반납' : '배정 취소';
          _log('$label 은 그사이 상태가 바뀌어 $what 으로 처리해요');
        }
        return true;
      } on LoginException {
        rethrow;
      } catch (e) {
        _log('$what 전 배정 확인 실패: $e');
        return false;
      }
    }

    // 빈 좌석을 노리는 예약이 도는 중이면 먼저 멈춘다. 안 그러면 방금 내놓은 좌석이 비는 순간(또는 원하는 다른 좌석) 곧바로 다시 잡아서
    // "취소해도 다시 배정된다"로 보인다. 자동 연장은 그대로 둔다 (내놓기가 거절돼 좌석이 남으면 계속 연장해야 한다).
    final hunter = _runner;
    final pausedHunt = hunter != null || (_phase == _Phase.starting && _huntRun);
    if (pausedHunt) {
      _huntStoppedAlone = true;
      hunter?.stop();
      _log('좌석을 내놓는 동안 다시 잡지 않도록 좌석을 노리는 예약을 멈췄어요');
    }
    // 좌석 유지도 마찬가지다: 내놓은 좌석을 곧바로 다시 예약해 버리므로 먼저 멈춘다.
    final keeper = _keeper;
    _pendingKeep = null;
    final pausedKeep = _keeping;
    if (pausedKeep) {
      _keepStopRequested = true;
      _keepStoppedForReturn = true;
      keeper?.stop();
      _log('좌석을 내놓는 동안 다시 예약하지 않도록 좌석 유지를 멈췄어요');
    }
    final huntNote = '${pausedHunt ? ' 좌석을 노리던 예약은 멈춘 상태예요. 필요하면 다시 시작해 주세요.' : ''}'
        '${pausedKeep ? ' 좌석 유지는 멈춘 상태예요. 필요하면 다시 시작해 주세요.' : ''}';

    _log('$label $what 요청');
    try {
      final refresh = '기존 배정을 확인하지 못해 요청을 중지했어요. 새로고침한 뒤 다시 선택해 주세요.$huntNote';
      if (!await stillHeld(allowLogin: true)) return refresh;
      var res = await call();
      if (res['code'] == 'error.authentication.needLogin' && _hasAccount && generation == _accountGeneration) {
        _log('$what 중 로그인이 풀려 다시 로그인해요');
        await _relogin();
        if (!await stillHeld(allowLogin: false)) return refresh;
        res = await call();
      }
      if (!mounted || generation != _accountGeneration) return '계정이 바뀌었어요. 내 좌석을 다시 확인해 주세요.';
      if (res['success'] == true) {
        _log('$label $what 완료');
        _returnedByUser = true;
        _setMine(null, null); // 내놓은 좌석은 더 이상 내 좌석이 아니다
        _renewer?.nudge(); // 좌석이 없어진 것을 기다리지 않고 바로 확인하게 한다
        _toast('${inUse ? '$label을 반납했어요.' : '$label 배정을 취소했어요.'}${pausedHunt ? ' 좌석을 노리던 예약도 멈췄어요.' : ''}${pausedKeep ? ' 좌석 유지도 멈췄어요.' : ''}');
        return null;
      }
      final msg = '${res['code'] ?? ''} ${res['message'] ?? ''}'.trim();
      _log('$what 실패: ${msg.isEmpty ? '서버가 거절했어요' : msg}');
      return '$what하지 못했어요. ${msg.isEmpty ? '서버가 거절했어요.' : msg}$huntNote';
    } on LoginException catch (e) {
      _log('$what 실패: 로그인이 거절됐어요 (${e.message})');
      return '로그인이 풀렸는데 다시 로그인하지 못했어요. 학번과 비밀번호를 확인해 주세요.$huntNote';
    } catch (e) {
      // 요청이 서버에 닿은 뒤 응답만 못 받았을 수도 있다. 새로고침으로 확인하라고 알려 준다.
      _log('$what 중 오류: $e');
      return '서버와 연결이 불안정해요. $what이 처리됐을 수도 있으니 새로고침(↻)으로 확인해 주세요. (${_briefError(e)})$huntNote';
    }
  }

  /// 화면에 덧붙일 짧은 오류 설명 (어디서 막혔는지 알 수 있게).
  String _briefError(Object e) {
    final s = e is DioException ? (e.message ?? e.type.name) : (e is ApiException ? e.message : '$e');
    final one = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return one.length > 80 ? '${one.substring(0, 80)}…' : one;
  }

  /// 내 좌석이 없는 것은 정상 응답이다. 조회 자체가 실패했을 때만 복구한다.
  Future<List<MyCharge>> _loadMine() async {
    try {
      final revision = ++_mineRevision;
      final list = await _readWithLogin('내 좌석', (api) => api.myCharges());
      if (mounted && _loggedIn && !_running && !_keeping && revision == _mineRevision) {
        final first = list.firstOrNull;
        _setMine(first?.roomId, first?.seatCode);
      }
      _log('내 좌석을 조회했어요 (${list.length}개)');
      return list;
    } catch (e) {
      _log('내 좌석 조회 실패: $e');
      rethrow;
    }
  }

  /// 내 좌석 화면의 "도서관 안 확인". 서버에 도착 확인(게이트)을 한 번 묻고 결과를 돌려준다 (자동 연장이 연장 직전에 하는 것과 같은 확인).
  /// 읽기만 하는 요청이다. 좌석이 없어도 되므로 열람실은 갖고 있는 좌석의 것, 없으면 고른 열람실을 쓴다.
  /// 로그인이 풀렸으면 저장된 계정으로 한 번 다시 로그인한다. 실패하면 예외를 그대로 던져 화면이 안내한다.
  Future<ArrivalCheck> _checkArrival(int? roomHint) async {
    final roomId = roomHint ?? _roomId ?? _defaultRoomId;
    Future<ArrivalCheck> ask(LibraryApi api) => api.arrivalCheck(roomId, 'GATE');
    try {
      ArrivalCheck r;
      try {
        r = await ask(_api);
      } on SessionException catch (e) {
        if (!_hasAccount) rethrow;
        _log('도서관 안 확인 중 로그인이 풀려 다시 로그인해요 (${e.message})');
        r = await ask(await _relogin());
      }
      final detail = '${r.code} ${r.message}'.trim();
      _log('도서관 안 확인($roomId번 열람실): ${r.confirmed ? '안에 있는 것으로 확인됨' : (r.accepted ? '확인되지 않음' : '서버가 거절함')}'
          '${detail.isEmpty ? '' : ' [$detail]'}');
      return r;
    } catch (e) {
      _log('도서관 안 확인 실패: $e');
      rethrow;
    }
  }

  RenewView _renewView() => RenewView(
        enabled: _autoRenew,
        active: _renewer != null,
        sessionRunning: _running || _keeping,
        threshold: widget.services.renewPolicy.threshold,
        retryAfter: widget.services.renewPolicy.retryAfter,
        status: _renewer != null ? _renewStatus.value : null,
        hunting: _runner != null,
        keeping: _keeping,
      );

  /// 자동 연장이 지금 어떤지 한 줄로 (메뉴에 보인다).
  String _renewSummary() => _renewer != null ? '자동 연장 동작 중' : (_autoRenew ? '자동 연장 켜짐' : '자동 연장 꺼짐');

  void _openMySeat({bool fromMenu = false}) {
    if (fromMenu) Navigator.pop(context); // 메뉴를 닫는다
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ListenableBuilder(
        listenable: Listenable.merge([_uiTick, _renewStatus, _keepStatus]),
        builder: (context, _) => MySeatPage(
          loggedIn: _loggedIn,
          load: _loadMine,
          view: _renewView(),
          keepStatus: _keepStatus.value,
          onKeep: (seat) => _openKeepSeat(forSeat: seat),
          onToggle: _setAutoRenew,
          onStart: () => _start(renewOnly: true),
          onLogin: _login,
          onReturn: _returnSeat,
          onCheckArrival: _checkArrival,
        ),
      ),
    ));
  }

  /// 계정과 확인 간격. 계정은 기기 암호화 저장소에 쓰므로 좌석을 누를 때마다 쓰지 않는다.
  Future<void> _saveAccount() async {
    final uid = _id.text.trim();
    final password = _savePw ? _pw.text : null;
    final p = await SharedPreferences.getInstance();
    await p.setString('interval', _interval.text.trim());
    final store = widget.services.secure;
    await store.write('id', uid);
    if (password != null) {
      await store.write('pw', password);
    } else {
      await store.delete('pw');
    }
    await store.delete(_autoLoginBlocked); // 계정을 새로 저장했으니 자동 로그인을 다시 허용한다
  }

  // ---------- 알림 ----------

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _dialog(String title, String body, {String? detail}) {
    if (!mounted) return Future.value();
    return showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(body.keepWords),
          if (detail != null) ...[
            const SizedBox(height: 12),
            Text(detail, style: TextStyle(fontSize: 12, color: Theme.of(c).colorScheme.outline)),
          ],
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('확인'))],
      ),
    );
  }

  /// 진행 기록에 한 줄 남긴다 ("10-09 14:03:22  내용"). 기록 화면만 다시 그려지고, 앱을 꺼도 남는다.
  void _log(String m) {
    if (!mounted) return;
    _runLog.add('${DateTime.now().toString().substring(5, 19)}  $m');
  }

  Future<void> _loginFailedDialog(LoginException e) => _dialog(
        '로그인에 실패했어요',
        '학번 또는 비밀번호가 올바르지 않아요.\n여러 번 틀리면 5분간 로그인이 막히니, 도서관 홈페이지에서 먼저 로그인해 보고 다시 시도해 주세요.',
        detail: e.message,
      );

  // ---------- 1. 로그인 ----------

  /// 이 값이 저장소에 있으면 자동 로그인을 하지 않는다 (저장된 계정이 거절됐을 때, 계정을 새로 저장할 때까지).
  static const _autoLoginBlocked = 'autoLoginBlocked';

  /// 앱을 켤 때 저장된 계정으로 **딱 한 번** 로그인해 둔다. 로그인 버튼을 누르지 않아도 좌석 목록과 도면이 바로 보인다.
  /// 저장된 계정이 거절되면 그 뒤로는 계정을 새로 저장할 때까지 시도하지 않는다 (켤 때마다 틀린 비밀번호로 시도하면 계정이 잠긴다).
  /// 서버 오류나 인터넷 문제는 계정이 틀린 것이 아니므로 조용히 넘어가고, 다음에 켤 때 다시 시도한다.
  Future<void> _autoLogin() async {
    if (!_savePw || _id.text.trim().isEmpty || _pw.text.isEmpty) return;
    if (await widget.services.secure.read(_autoLoginBlocked) != null) return;
    await _login(auto: true);
  }

  Future<void> _login({bool auto = false}) async {
    if (_loggingIn || _running || _keeping) return;
    if (_id.text.trim().isEmpty || _pw.text.isEmpty) {
      if (!auto) _toast('학번과 비밀번호를 입력해 주세요.');
      return;
    }
    _invalidateAccountRequests();
    final uid = _id.text.trim();
    final pw = _pw.text;
    bool current() => mounted && uid == _id.text.trim() && pw == _pw.text;
    setState(() => _loggingIn = true);
    _log(auto ? '저장된 계정으로 자동 로그인을 시도해요' : '로그인을 시도해요');
    try {
      final api = widget.services.newApi();
      await api.login(uid, pw);
      if (!current()) return;
      _api = api;
      setState(() => _loggedIn = true);
      _log('로그인했어요');
      if (!auto) {
        // 자동 로그인은 이미 저장된 값을 쓴 것이라 다시 쓰지 않는다.
        await _saveAccount();
        await _saveSelection();
      }
      await _loadSeats();
    } on LoginException catch (e) {
      if (!current()) return;
      _log('로그인이 거절됐어요: ${e.message}');
      if (auto) {
        await widget.services.secure.write(_autoLoginBlocked, '1');
        _toast('저장된 학번이나 비밀번호가 맞지 않아 자동 로그인하지 않았어요. 확인한 뒤 직접 로그인해 주세요.');
      } else {
        await _loginFailedDialog(e);
      }
    } on ApiException catch (e) {
      if (!current()) return;
      _log('로그인 중 서버 오류: ${e.message}');
      if (!auto) _toast('도서관 서버가 지금 제대로 응답하지 않아요. 잠시 뒤 다시 시도해 주세요. (${e.message})');
    } catch (e) {
      if (!current()) return;
      _log('로그인 중 오류: $e');
      if (!auto) _toast('네트워크 오류가 발생했어요. 인터넷 연결을 확인해 주세요.');
    } finally {
      if (mounted) setState(() => _loggingIn = false);
    }
  }

  // ---------- 2. 열람실 ----------

  Future<void> _loadRooms() async {
    if (_loadingRooms) return;
    setState(() {
      _loadingRooms = true;
      _roomsError = null;
    });
    try {
      final rooms = await _api.rooms();
      if (!mounted) return;
      setState(() {
        if (rooms.isEmpty) {
          _roomsError = '열람실 목록이 비어 있어요.';
        } else {
          _rooms = rooms;
        }
      });
      _log('열람실 ${rooms.length}곳을 불러왔어요');
    } catch (e) {
      _log('열람실 목록을 불러오지 못했어요: $e');
      if (mounted) setState(() => _roomsError = '열람실 목록을 불러오지 못했어요.');
    } finally {
      if (mounted) setState(() => _loadingRooms = false);
    }
  }

  Future<void> _selectRoom(Room r) async {
    if (_running) return;
    if (!r.chargeable) {
      await _dialog('지금은 이용할 수 없어요', r.message ?? '이 열람실은 현재 예약할 수 없어요.');
      return;
    }
    _finishTap();
    final choice = ++_roomChoice;
    if (r.id == _roomId) return;
    await _saveSelection(); // 이전 열람실 선택 저장
    final p = await SharedPreferences.getInstance();
    if (!mounted || _running || choice != _roomChoice) return;
    setState(() {
      _roomId = r.id;
      _seatsStale = false;
      _seats = [];
      _seatsApi = [];
      _layout = null;
      _selected = p.getStringList('sel_${r.id}') ?? [];
    });
    unawaited(p.setInt('roomId', r.id));
    unawaited(_loadLayout());
    await _loadSeats();
  }

  // ---------- 3. 좌석 ----------

  /// 좌석 번호순 (목록 보기, 번호 범위 선택용). 도면용 API 순서 목록은 건드리지 않는다.
  List<Seat> _sorted(List<Seat> apiOrder) => List<Seat>.of(apiOrder)
    ..sort((a, b) {
      final x = int.tryParse(a.code), y = int.tryParse(b.code);
      if (x != null && y != null) return x.compareTo(y);
      return a.code.compareTo(b.code);
    });

  Future<void> _loadSeats() async {
    final id = _roomId;
    if (id == null || !_loggedIn) return;
    final request = ++_seatRequest;
    setState(() => _loadingSeats = true);
    try {
      final apiOrder = await _loadSeatsFor(id, current: () => request == _seatRequest && id == _roomId);
      if (!mounted || request != _seatRequest || id != _roomId || _running) return;
      final seats = _sorted(apiOrder);
      final codes = seats.where((s) => s.active).map((s) => s.code).toSet();
      final previousCount = _selected.length;
      if (!mounted) return;
      setState(() {
        _seatsStale = false;
        _seatsApi = apiOrder;
        _seats = seats;
        _selected = _selected.where(codes.contains).toSet().toList();
      });
      if (_selected.length != previousCount) unawaited(_saveSelection());
      _log('${_room?.name ?? '열람실'} 좌석 ${seats.length}개를 불러왔어요');
      unawaited(_rememberMySeat(request));
    } on SessionException catch (e) {
      if (!mounted || request != _seatRequest || id != _roomId) return;
      _seatsStale = true;
      _log('좌석을 불러오지 못했어요 (로그인이 풀린 것 같아요): ${e.message}');
      _toast('좌석을 불러오지 못했어요. 다시 로그인해 보세요. (${e.message})');
    } catch (e) {
      if (!mounted || request != _seatRequest || id != _roomId) return;
      _seatsStale = true;
      _log('좌석을 불러오지 못했어요: $e');
      _toast('좌석을 불러오지 못했어요. 잠시 뒤 다시 시도해 주세요.');
    } finally {
      if (mounted && request == _seatRequest) setState(() => _loadingSeats = false);
    }
  }

  /// 좌석 목록을 불러올 때 내 좌석도 한 번 읽어 와서 도면에 색으로 보인다 (읽기만 한다).
  /// 도는 중에는 예약·연장 루프가 알려 주므로 건너뛴다. 실패해도 조용히 넘어간다 (도면 색만 안 보일 뿐이다).
  Future<void> _rememberMySeat(int request) async {
    if (_running || _keeping || !_loggedIn) return;
    try {
      final revision = ++_mineRevision;
      final mine = await _api.myCharges();
      if (!mounted || _running || _keeping || !_loggedIn || request != _seatRequest || revision != _mineRevision) return;
      final first = mine.isEmpty ? null : mine.first;
      _setMine(first?.roomId, first?.seatCode);
    } catch (_) {}
  }

  void _toggle(Seat s) {
    if (_running || !s.active) return;
    setState(() {
      if (!_selected.remove(s.code)) _selected.add(s.code);
    });
    _saveSelection();
  }

  // 좌석마다 따로 두 번 누르기를 판정하면 앞 좌석의 단일 선택이 뒤늦게 적용된다.
  // 다음 자리를 누르는 순간 앞 선택부터 반영한다. 드래그와 확대는 탭으로 들어오지 않는다.
  Timer? _tapTimer;
  Seat? _pendingTap;

  void _finishTap({bool discard = false}) {
    _tapTimer?.cancel();
    _tapTimer = null;
    final pending = _pendingTap;
    _pendingTap = null;
    if (!discard && mounted && pending != null &&
        _seats.any((s) => s.id == pending.id && s.code == pending.code && s.active)) {
      _toggle(pending);
    }
  }

  void _tapSeat(Seat seat, {BuildContext? map}) {
    if (_running || !seat.active) return;
    final first = _pendingTap;
    final same = first != null && first.id == seat.id && first.code == seat.code;
    _finishTap(discard: same);
    if (!_canQuickStart) {
      _toggle(seat);
    } else if (same) {
      _quickStart(first, map: map);
    } else {
      _pendingTap = seat;
      _tapTimer = Timer(kDoubleTapTimeout, _finishTap);
    }
  }

  bool get _canQuickStart => _loggedIn && !_running && !_keeping && !_loggingIn && !_updating;

  void _quickStart(Seat tapped, {BuildContext? map}) {
    if (!_canQuickStart || !tapped.active || (map != null && ModalRoute.of(map)?.isCurrent != true)) return;
    final seat = _seats.where((s) => s.id == tapped.id && s.code == tapped.code).firstOrNull;
    if (seat == null || !seat.active) return;
    if (map != null) Navigator.of(map).pop();
    // 빈자리 단건 예약은 저장된 순위를 바꾸지 않는다. 대기 후보가 없을 때만 누른 자리를 추가한다.
    if (!tapped.available && _selected.isEmpty) _toggle(seat);
    unawaited(_start(immediate: tapped.available ? tapped : null));
  }

  /// 도면을 화면 가득 크게 연다. 여기서 고른 좌석도 같은 선택 목록에 반영된다.
  void _openBigMap() {
    final layout = _layout;
    if (layout == null) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ListenableBuilder(
        listenable: _uiTick,
        builder: (context, _) => SeatMapPage(
          title: _room?.name ?? '좌석 도면',
          layout: layout,
          seats: _seatsApi,
          selected: _selected,
          mine: _mineHere,
          onTap: _running ? null : (seat) => _tapSeat(seat, map: context),
          onRemove: (seat) {
            _finishTap();
            if (_selected.contains(seat.code)) _toggle(seat);
          },
          onClear: _running ? null : _clearAll,
        ),
      ),
    )).then((_) => _finishTap());
  }

  void _clearAll() {
    _finishTap(discard: true);
    setState(() => _selected = []);
    _saveSelection();
  }

  // ---------- 4. 예약 ----------

  /// 지금 앱이 화면에 보이는 중인지. 보이지 않을 때만 시스템 알림으로 결과를 알린다.
  bool get _inForeground =>
      (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) == AppLifecycleState.resumed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 앱으로 돌아오면 그동안 쌓인 결과 안내가 보이도록 다시 그린다.
    if (state == AppLifecycleState.resumed && mounted) {
      setState(() {});
      unawaited(_refreshBattery()); // 설정에서 바꾸고 돌아왔을 수 있다
    }
  }

  /// 예약(좌석을 골랐을 때)과 자동 연장(켜져 있을 때)을 시작한다.
  /// [renewOnly] 이면 좌석을 고른 것과 상관없이 "이미 갖고 있는 좌석의 연장"만 지켜본다.
  Future<void> _start({bool renewOnly = false, Seat? immediate}) async {
    if (_phase != _Phase.idle || _updating || _loggingIn) return;
    if (_keeping) {
      _toast('좌석 유지가 도는 중이에요. 메뉴의 좌석 유지에서 먼저 중지해 주세요.');
      return;
    }
    _finishTap();
    if (renewOnly && !_autoRenew) return;
    // 좌석을 골랐으면 예약 루프를 돌린다. 안 골랐어도 자동 연장이 켜져 있으면 "이미 갖고 있는 좌석의 연장"만 한다.
    final hunt = !renewOnly && (immediate != null || _selected.isNotEmpty);
    if (!renewOnly) {
      if ((hunt || !_autoRenew) && (_roomId == null || _room == null)) {
        _toast('열람실을 먼저 선택해 주세요.');
        return;
      }
      if (!hunt && !_autoRenew) {
        _toast('예약할 좌석을 하나 이상 선택해 주세요.');
        return;
      }
      if (hunt && !_room!.chargeable) {
        await _dialog('지금은 이용할 수 없어요', _room!.message ?? '이 열람실은 현재 예약할 수 없어요.');
        return;
      }
    }
    if (_id.text.trim().isEmpty || _pw.text.isEmpty) {
      _toast('학번과 비밀번호를 입력해 주세요.');
      return;
    }
    final uid = _id.text.trim();
    final pw = _pw.text;
    final roomId = _roomId;
    final roomName = hunt ? _room!.name : '';
    final wanted = immediate == null ? List<String>.of(_selected) : [immediate.code];
    final sec = double.tryParse(_interval.text.trim()) ?? 1.5;
    final interval = Duration(milliseconds: (sec.clamp(_minIntervalSec, 60) * 1000).round());
    final renewPolicy = widget.services.renewPolicy;

    _runStatus.value = null;
    _renewStatus.value = null;
    setState(() {
      _phase = _Phase.starting;
      _huntRun = hunt;
      _gotSeatTitle = null;
      _huntStoppedAlone = false;
      _returnedByUser = false;
      _lastResult = null;
      _lastBeat = null;
      _lastNotif = null;
      _lastServiceText = null;
    });
    final bg = widget.services.background;
    RunOutcome? huntOutcome; // 예약 루프가 끝난 이유
    RenewOutcome? renewOutcome; // 자동 연장이 끝난 이유 (여러 번 껐다 켰으면 마지막 것)
    var huntAnnounced = false; // 예약 결과(배정 완료)를 이미 알리고 연장을 이어 갔는지
    var renewAnnounced = false; // 연장이 오류로 끝난 것을 이미 알렸는지
    ReservationRunner? runner; // 예외가 나도 finally 에서 둘 다 멈출 수 있게 밖에 둔다
    SeatRenewer? renewer;
    Object? setupError;
    try {
      await _saveAccount();
      await _saveSelection();
      await bg.requestPermission();
      final serviceUp = await bg.start(
        title: hunt ? '좌석 예약 실행 중' : '자동 연장 실행 중',
        text: immediate != null
            ? '$roomName · ${immediate.code}번 예약 중'
            : hunt ? '$roomName · ${wanted.length}개 좌석 감시 중' : '내 좌석을 지켜보는 중',
      );
      _log(serviceUp ? '백그라운드 서비스를 시작했어요' : '백그라운드 서비스를 시작하지 못했어요');
      if (!serviceUp) {
        _log('백그라운드 실행을 시작하지 못했어요. 앱을 켜 둔 동안에만 확실히 동작해요.');
        _toast('백그라운드 실행을 시작하지 못했어요. 앱을 켜 둔 채로 사용해 주세요.');
      }
      await RunMarker.begin(roomName, hunt ? wanted.length : 0);
      if (hunt) {
        _log(immediate == null
            ? '$roomName · 좌석 ${wanted.join(', ')} 감시 시작'
            : '$roomName · ${immediate.code}번 바로 예약');
      } else {
        _log('좌석 예약 없이 내 좌석의 연장만 지켜봐요');
      }
      _log(_autoRenew
          ? '자동 연장 켜짐: 이용 종료 ${renewPolicy.threshold.inMinutes}분 전까지는 내 좌석을 다시 조회하지 않고, 그때부터 연장해요. 안 되면 ${renewPolicy.retryAfter.inMinutes}분 뒤 다시 시도해요'
          : '자동 연장 꺼짐');
      if (!_batteryOk) _log('배터리 제한이 켜져 있어요. 화면을 오래 끄면 멈출 수 있으니 메뉴에서 풀어 주세요.');
      // 예약 루프와 연장 루프가 같은 로그인을 나눠 쓴다 (서로의 로그인을 끊지 않게).
      final shared = SharedLogin(() => _refreshLogin(uid, pw));
      SeatRenewer makeRenewer() => SeatRenewer(
            history: _renewHistory,
            policy: renewPolicy,
            api: _loggedIn ? _api : null,
            login: shared.forLoop(() => _loggedIn ? _api : null),
            onLog: _log,
            onStatus: _onRenewStatus,
            onEvent: _onRenewEvent,
            isEnvironmentAlive: serviceUp ? bg.isAlive : null,
            waitForSeat: () => _runner != null, // 좌석을 노리는 예약 루프가 아직 돌면 좌석이 없어도 기다린다
          );
      runner = !hunt
          ? null
          : ReservationRunner(
              roomId: roomId!,
              wanted: wanted,
              immediate: immediate,
              policy: widget.services.policyFor(interval),
              api: _loggedIn ? _api : null,
              login: shared.forLoop(() => _loggedIn ? _api : null),
              onLog: _log,
              onStatus: (s) => _onRunStatus(s, roomName),
              isEnvironmentAlive: serviceUp ? bg.isAlive : null,
              replaceExisting: true,
              confirmReplace: (held, rank) => _askReplace(held, rank,
                  target: immediate == null ? null : '$roomName ${immediate.code}번 좌석'),
            );
      if (_autoRenew) renewer = makeRenewer();

      // 두 루프는 서로 독립이다. 어느 한쪽에서 예외가 나도 다른 쪽이 멈추지 않은 채 남지 않도록, 각자 오류를 결과로 바꿔 둔다.
      Future<void> huntTask(ReservationRunner hunter) async {
        try {
          final o = await hunter.run();
          huntOutcome = o;
          _runner = null;
          _huntRun = false; // 예약 루프는 끝났다. 이제 이 실행은 갖고 있는 좌석의 연장만 지켜본다
          // 좌석을 받았으면 도면에서 내 좌석 색이 바뀌고, 실행 배너가 "배정 완료"로 바뀐다 (계속 "예약 중"처럼 보이지 않게).
          switch (o) {
            case Reserved(:final seat):
              _gotSeatTitle = '${seat.code}번 좌석 배정 완료';
              _setMine(roomId, seat.code);
            case KeepingSeat(:final held, :final best):
              _gotSeatTitle = best ? '${held.seatCode}번 좌석을 이미 갖고 있어요' : '${held.seatCode}번 좌석이 배정돼 있어요';
              _setMine(held.roomId, held.seatCode);
            case ReplaceFailed(:final old, restored: true):
              _setMine(old.roomId, old.seatCode); // 바꾸지 못하고 원래 좌석을 되찾았다
            default:
          }
          _lastNotif = null; // 알림줄 문구("좌석 예약 실행 중")를 기다리지 않고 바로 고치게 한다
          if (mounted) setState(() {}); // 실행 배너가 "연장만 지켜보는 중"으로 바뀌도록
          // 좌석을 갖게 됐거나 (좌석 바꾸기를 "아니요" 해서) 갖고 있는 좌석을 그대로 두기로 했으면, 자동 연장이 켜져 있는 한 끝내지 않고
          // 연장을 이어 간다. 사용자가 직접 멈췄거나 실패한 경우는 연장도 같이 끝낸다.
          // (지금 연장을 지켜보고 있는지는 이 시점의 값을 본다. 실행 중에 스위치를 켜거나 껐을 수 있다.)
          final declined = o is Stopped && !hunter.isStopped;
          // 좌석을 내놓으려고(반납·취소) 예약만 멈춘 경우: 연장은 그대로 둔다. 내놓기가 거절돼 좌석이 남아 있으면 계속 연장해야 하고,
          // 성공했으면 연장 루프가 좌석이 없어진 것을 보고 스스로 끝난다.
          final pausedForReturn = o is Stopped && _huntStoppedAlone;
          final w = _renewer;
          if (w != null && (o is Reserved || o is KeepingSeat || declined)) {
            huntAnnounced = true;
            w.nudge(); // 좌석이 있으니 기다리지 말고 바로 확인한다
            if (!declined && mounted) unawaited(_announceHunt(o, roomName));
          } else if (pausedForReturn) {
            if (w != null) {
              huntAnnounced = true; // 예약 쪽은 알릴 것이 없다. 끝날 때는 연장이 끝난 이유를 알린다
              w.nudge();
            }
          } else {
            _renewer?.stop();
          }
        } catch (e) {
          huntOutcome ??= Crashed(e);
          _runner = null;
          _renewer?.stop();
        }
      }

      Future<void> renewTask(SeatRenewer watcher) async {
        try {
          final o = await watcher.run();
          renewOutcome = o;
          if (identical(_renewer, watcher)) _renewer = null;
          if (mounted) setState(() {}); // "동작 중" 표시가 꺼지도록
          // 연장이 오류로 먼저 끝나도 예약 루프는 계속 돈다. 그럴 때는 바로 알린다 (그 밖의 이유는 예약 루프가 같이 알린다).
          if (o.reason == RenewEndReason.crashed && _runner != null && mounted) {
            renewAnnounced = true;
            unawaited(_announceRenewEnd(o));
          }
        } catch (e) {
          renewOutcome ??= RenewOutcome(RenewEndReason.crashed, message: '$e', error: e);
          if (identical(_renewer, watcher)) _renewer = null;
        }
      }

      final tasks = <Future<void>>[];

      /// 도는 실행에 자동 연장을 새로 붙인다 (실행 중에 스위치를 켰을 때).
      void spawnRenewer() {
        if (_renewer != null || _phase != _Phase.running) return;
        final w = makeRenewer();
        renewer = w;
        _renewer = w;
        _log('도는 실행에 자동 연장을 붙였어요');
        tasks.add(renewTask(w));
        if (mounted) setState(() {});
      }

      final hunter = runner;
      // 서비스 준비 중에 사용자가 좌석을 내놓았다면 첫 조회 전부터 탐색을 중단한다.
      if (_huntStoppedAlone) hunter?.stop();
      _runner = hunter;
      _renewer = renewer;
      if (!mounted) {
        hunter?.stop();
        renewer?.stop();
      }
      if (mounted) setState(() => _phase = _Phase.running);
      _spawnRenewer = spawnRenewer;
      if (hunter != null) tasks.add(huntTask(hunter));
      final first = renewer;
      if (first != null) tasks.add(renewTask(first));
      // 기다리는 동안 새로 붙은 작업(실행 중에 켠 자동 연장)까지 모두 끝나야 실행이 끝난다.
      var waited = 0;
      while (waited < tasks.length) {
        final upto = tasks.length;
        await Future.wait(tasks.sublist(waited, upto));
        waited = upto;
      }
      _spawnRenewer = null; // 끝난 실행에는 더 붙이지 않는다
    } catch (e) {
      setupError = e;
    } finally {
      _spawnRenewer = null;
      runner?.stop(); // 이미 끝났으면 아무 일도 없다
      renewer?.stop();
      _runner = null;
      _renewer = null;
      await RunMarker.end();
      await bg.stop();
      _log('백그라운드 서비스를 정리했어요');
    }
    if (!mounted) return;
    final hunted = huntOutcome ?? (hunt || setupError != null ? Crashed(setupError ?? '예약을 시작하지 못했어요') : null);
    await _finishRun(hunted, renewOutcome, roomName, huntAnnounced: huntAnnounced, renewAnnounced: renewAnnounced);
    final next = _pendingKeep;
    _pendingKeep = null;
    if (mounted && next != null && _loggedIn && renewOutcome?.reason == RenewEndReason.stopped) {
      await _startKeep(next);
    }
  }

  void _stop() {
    if (_phase != _Phase.running) return;
    _log('중지를 눌렀어요');
    setState(() => _phase = _Phase.stopping);
    _runner?.stop();
    _renewer?.stop();
  }

  /// 이미 갖고 있는 좌석은 그대로 두고, 더 원하는 좌석을 찾는 예약만 멈춘다. 자동 연장이 켜져 있으면 그대로 이어 간다.
  void _stopHuntOnly() {
    final hunter = _runner;
    if (_phase != _Phase.running || hunter == null) return;
    _log('좌석 찾기만 멈췄어요 (갖고 있는 좌석${_renewer != null ? '과 자동 연장' : ''}은 그대로)');
    _huntStoppedAlone = true;
    hunter.stop();
  }

  // ---------- 좌석 유지 ----------

  /// 빈 응답도 조회 실패로 다룬다. 빈 목록으로 저장된 좌석 순위를 지우지 않는다.
  Future<List<Seat>> _loadSeatsFor(int roomId, {bool Function()? current}) {
    return _readWithLogin('$roomId번 열람실', (api) async {
      final seats = await api.seats(roomId);
      if (seats.isEmpty) throw ApiException('좌석 목록이 비어 있어요.');
      return seats;
    }, current: current);
  }

  /// 화면의 읽기 요청만 한 번 재시도한다. 예약·반납 같은 쓰기 요청은 여기로 보내지 않는다.
  Future<T> _readWithLogin<T>(String source, Future<T> Function(LibraryApi) read, {bool Function()? current}) async {
    final generation = _accountGeneration;
    final first = _api;
    bool valid() => mounted && _loggedIn && generation == _accountGeneration && (current?.call() ?? true);

    try {
      return await read(first);
    } on Exception catch (e) {
      if (!valid() || !_hasAccount || e is LoginException || (e is DioException && CancelToken.isCancel(e))) rethrow;
      _log('$source 조회 실패로 세션을 확인하고 한 번 더 조회해요');
    }
    // 다른 요청이 이미 세션을 교체했으면 그 세션을 사용한다. 두 번째 실패는 그대로 전달한다.
    try {
      final api = identical(first, _api) ? await _relogin() : _api;
      if (!valid()) throw SessionException('조회 대상이 변경됐어요.');
      return await read(api);
    } on LoginException catch (e) {
      if (mounted && generation == _accountGeneration && _loggedIn) {
        _pendingKeep = null;
        if (_keeping) _stopKeep();
        if (_running) _stop();
        setState(() {
          _invalidateAccountRequests();
          _loggedIn = false;
        });
        await widget.services.secure.write(_autoLoginBlocked, '1');
        if (mounted) unawaited(_loginFailedDialog(e));
      }
      rethrow;
    }
  }

  void _openKeepSeat({bool fromMenu = false, MyCharge? forSeat}) {
    final preset = !_keeping && forSeat != null && forSeat.roomId != null
        ? _keepSettings.copyWith(roomId: forSeat.roomId, seats: [forSeat.seatCode])
        : _keepSettings;
    if (fromMenu) Navigator.pop(context); // 메뉴를 닫는다
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ListenableBuilder(
        listenable: Listenable.merge([_uiTick, _renewStatus]),
        builder: (context, _) => KeepSeatPage(
          loggedIn: _loggedIn,
          rooms: [for (final r in _rooms) if (r.chargeable) r],
          status: _keepStatus,
          running: _keeping,
          initial: _keeping ? _keepSettings : preset,
          currentSeat: _mine,
          renewMinutes: widget.services.renewPolicy.threshold.inMinutes,
          renewFailure: _keeping && _renewStatus.value?.held?.id == _keepStatus.value?.held?.id &&
                  (_renewStatus.value?.failStreak ?? 0) > 0
              ? _renewStatus.value?.lastFailure
              : null,
          transitioning: _pendingKeep != null,
          reloadRooms: _loadingRooms ? null : _loadRooms,
          loadSeats: _loadSeatsFor,
          loadLayout: widget.services.layoutFor,
          loadMine: _loadMine,
          onStart: _startKeep,
          onStop: _stopKeep,
          onLogin: () async {
            if (_hasAccount) {
              await _login();
            } else if (context.mounted) {
              Navigator.popUntil(context, (route) => route.isFirst);
            }
          },
          onSave: (s) {
            _keepSettings = s;
            unawaited(s.save());
          },
          blockedReason: _pendingKeep != null
              ? '좌석 유지로 전환하고 있어요.'
              : _running && !_canSwitchToKeep ? '예약이 도는 중이라 시작할 수 없어요. 먼저 메인 화면에서 중지해 주세요.' : null,
          autoRenewOn: _autoRenew,
          onToggleRenew: (on) => _setAutoRenew(on, startIfIdle: false),
          renewing: _renewer != null && !_renewer!.isStopped,
          lastResult: _keepLastResult,
        ),
      ),
    ));
  }

  /// 좌석 유지를 시작한다: 고른 좌석을 예약해 두고, 사라지면 다시 예약한다. 멈추거나 종료 시각이 될 때까지 이 함수는 끝나지 않는다.
  /// 이용 중인 좌석을 끝나기 전에 연장하는 자동 연장도 (켜져 있으면) 함께 돈다.
  Future<void> _startKeep(KeepSettings s) async {
    if (_keeping || _updating) return;
    if (_canSwitchToKeep) {
      // 기존 실행이 백그라운드 서비스를 정리한 뒤 유지와 연장을 함께 시작한다.
      _pendingKeep = s;
      _stop();
      return;
    }
    if (_running) {
      _toast('예약이 도는 중이에요. 먼저 메인 화면에서 중지해 주세요.');
      return;
    }
    final roomId = s.roomId;
    if (!_loggedIn || !_hasAccount) {
      _toast('먼저 로그인해 주세요.');
      return;
    }
    if (roomId == null || s.seats.isEmpty) {
      _toast('열람실과 좌석을 골라 주세요.');
      return;
    }
    final roomName = _rooms.where((r) => r.id == roomId).map((r) => r.name).firstOrNull ?? '열람실';
    final uid = _id.text.trim();
    final pw = _pw.text;
    final sec = double.tryParse(_interval.text.trim()) ?? 1.5;
    final interval = Duration(milliseconds: (sec.clamp(_minIntervalSec, 60) * 1000).round());
    final endAt = s.endAtFrom(DateTime.now());
    _keepSettings = s;
    unawaited(s.save());
    _keepStatus.value = null;
    setState(() {
      _keepStopRequested = false;
      _keeping = true;
      _keepLastResult = null;
      _lastResult = null;
      _returnedByUser = false;
      _keepStoppedForReturn = false;
      _lastBeat = null;
      _lastNotif = null;
      _lastServiceText = null;
    });
    final bg = widget.services.background;
    String? renewalLoginError;
    KeepOutcome? outcome;
    Object? setupError;
    SeatKeeper? keeper;
    SeatRenewer? renewer;
    Future<void>? renewTask;
    try {
      await bg.requestPermission();
      final serviceUp = await bg.start(title: '좌석 유지 실행 중', text: '$roomName · ${s.seats.length}개 좌석');
      _log(serviceUp ? '백그라운드 서비스를 시작했어요' : '백그라운드 서비스를 시작하지 못했어요');
      if (!serviceUp) _toast('백그라운드 실행을 시작하지 못했어요. 앱을 켜 둔 채로 사용해 주세요.');
      await RunMarker.begin('좌석 유지 · $roomName', s.seats.length);
      _log('좌석 유지 시작: $roomName · 좌석 ${s.seats.join(', ')}${endAt == null ? ' · 끝나는 시각 없음' : ' · ${_hm(endAt)}까지'}');
      // 좌석 유지와 자동 연장이 같은 로그인을 나눠 쓴다 (서로의 로그인을 끊지 않게).
      final shared = SharedLogin(() => _refreshLogin(uid, pw));
      void startRenewal() {
        if (!mounted || _keepStopRequested || _renewer != null || !_autoRenew) return;
        _renewStatus.value = null;
        final w = SeatRenewer(
          history: _renewHistory,
          policy: widget.services.renewPolicy,
          api: _loggedIn ? _api : null,
          login: shared.forLoop(() => _loggedIn ? _api : null),
          onLog: _log,
          onStatus: _onRenewStatus,
          onEvent: _onRenewEvent,
          isEnvironmentAlive: serviceUp ? bg.isAlive : null,
          waitForSeat: () => true, // 좌석이 사라져도 끝내지 않고, 좌석 유지가 새로 잡으면 이어서 지켜본다
        );
        renewer = w;
        _renewer = w;
        setState(() {});
        renewTask = w.run().then<void>((o) {
          if (!identical(_renewer, w)) return;
          _renewer = null;
          _log('자동 연장이 끝났어요 (${o.reason.name})');
          if (!mounted) return;
          setState(() {});
          if (o.reason == RenewEndReason.stopped && _autoRenew && _spawnRenewer != null) {
            startRenewal();
          }
          if (o.reason == RenewEndReason.loginRejected) {
            _keepStopRequested = true;
            _keeper?.stop();
            renewalLoginError = o.message;
          }
        });
      }
      _spawnRenewer = startRenewal;
      startRenewal();
      final k = SeatKeeper(
        roomId: roomId,
        wanted: List<String>.of(s.seats),
        runPolicy: widget.services.policyFor(interval),
        policy: widget.services.keepPolicy,
        login: shared.forLoop(() => _loggedIn ? _api : null),
        api: _api,
        onLog: _log,
        onStatus: _onKeepStatus,
        onEvent: _onKeepEvent,
        endAt: endAt,
        cancelAtEnd: s.cancelAtEnd,
        isEnvironmentAlive: serviceUp ? bg.isAlive : null,
        onSeatChanged: () => _renewer?.nudge(), // 새 좌석을 자동 연장이 바로 보게 한다
      );
      keeper = k;
      _keeper = k;
      if (!mounted || _keepStopRequested) k.stop();
      outcome = await k.run();
    } catch (e) {
      setupError = e;
    } finally {
      _spawnRenewer = null;
      keeper?.stop();
      renewer?.stop();
      final pendingRenewal = renewTask;
      if (pendingRenewal != null) {
        try {
          await pendingRenewal.timeout(const Duration(seconds: 5));
        } catch (_) {}
      }
      _keeper = null;
      _renewer = null;
      await RunMarker.end();
      await bg.stop();
      _log('백그라운드 서비스를 정리했어요');
    }
    if (!mounted) return;
    final rejection = renewalLoginError;
    if (rejection != null) {
      outcome = KeepOutcome(KeepEndReason.loginRejected, message: rejection);
    }
    await _finishKeep(outcome, setupError);
  }

  void _stopKeep() {
    _keepStopRequested = true;
    _renewer?.stop();
    final k = _keeper;
    if (k == null) return;
    _log('좌석 유지 중지를 눌렀어요');
    k.stop();
  }

  /// 좌석 유지가 확인할 때마다 불린다. 상태 화면과 도면의 내 좌석 색, 알림 문구를 고친다.
  void _onKeepStatus(KeepStatus s) {
    if (!mounted) return;
    _keepStatus.value = s;
    _setMine(s.held?.roomId, s.held?.seatCode);
    final now = DateTime.now();
    _beat(now);
    _setServiceText(
      '좌석 유지 중',
      '${_keepStateText(s)} · ${_hm(now)} 확인',
      now,
    );
  }

  /// 좌석을 다시 잡지 못하고 있을 때만 알린다 (앱이 보이면 잠깐 뜨는 안내, 안 보이면 시스템 알림). 재예약 성공은 화면과 기록에 남기고 알리지 않는다.
  void _onKeepEvent(KeepEvent e) {
    if (!mounted || e.kind != KeepEventKind.trouble) return;
    const title = '좌석을 다시 잡지 못하고 있어요';
    if (widget.services.desktop || !_inForeground) {
      unawaited(widget.services.notifier.show(title: title, body: e.message));
    } else {
      _toast('$title ${e.message}');
    }
  }

  Future<void> _finishKeep(KeepOutcome? o, Object? setupError) async {
    final lastHeld = _keepStatus.value?.held;
    final forReturn = _keepStoppedForReturn;
    String summary;
    _Notice? notice;
    String? loginRejected;
    Object? crash;
    if (o == null) {
      crash = setupError ?? '좌석 유지를 시작하지 못했어요';
      summary = '좌석 유지를 시작하지 못했어요.';
      notice = _Notice(title: '좌석 유지를 시작하지 못했어요', body: '$crash');
    } else {
      switch (o.reason) {
        case KeepEndReason.stopped:
          summary = '좌석 유지를 멈췄어요 (다시 예약 ${o.reserved}번).';
        case KeepEndReason.timeUp:
          summary = '정한 시각이 돼서 좌석 유지를 마쳤어요 (다시 예약 ${o.reserved}번).';
          notice = _Notice(
            good: true,
            title: '좌석 유지를 마쳤어요',
            body: '정한 종료 시각이 돼서 멈췄어요. 이번 실행에서 ${o.reserved}번 예약했어요.${o.cancelledAtEnd ? ' 배정만 된 좌석은 취소했어요.' : ''}',
          );
        case KeepEndReason.loginRejected:
          summary = '로그인에 실패해 좌석 유지를 멈췄어요.';
          loginRejected = o.message;
          notice = const _Notice(
            title: '로그인에 실패해 좌석 유지를 멈췄어요',
            body: '학번 또는 비밀번호가 올바르지 않아요. 여러 번 틀리면 5분간 로그인이 막히니, 도서관 홈페이지에서 먼저 로그인해 보고 다시 시도해 주세요.',
          );
        case KeepEndReason.environmentLost:
          summary = '백그라운드 실행이 끝나 좌석 유지를 멈췄어요.';
          notice = const _Notice(title: '백그라운드 실행이 끝나 좌석 유지를 멈췄어요', body: '시스템이 서비스를 종료했어요. 앱을 열고 다시 시작해 주세요.');
        case KeepEndReason.crashed:
          summary = '오류로 좌석 유지가 멈췄어요.';
          crash = o.error ?? o.message;
          notice = _Notice(title: '오류로 좌석 유지가 멈췄어요', body: o.message);
      }
    }
    if (crash != null) unawaited(CrashLog.record(crash, null));
    _log(notice?.title ?? summary);
    setState(() {
      _keeping = false;
      _keepLastResult = summary;
      _lastResult = notice;
      if (loginRejected != null) _loggedIn = false; // 다시 로그인하도록
    });
    _keepStatus.value = null;
    if (loginRejected != null) {
      _setMine(null, null);
      unawaited(widget.services.secure.write(_autoLoginBlocked, '1')); // 저장된 계정이 틀렸다
    } else if (o != null && o.cancelledAtEnd) {
      _setMine(null, null);
    }
    if (notice == null) {
      // 사용자가 멈췄다. 좌석은 건드리지 않았으니, 배정만 된 좌석이 남아 있으면 알려 준다 (그대로 두면 정해진 시간 뒤에 풀린다).
      if (!forReturn) {
        _toast(lastHeld != null && !lastHeld.returnable
            ? '좌석 유지를 멈췄어요. ${lastHeld.seatCode}번 좌석은 배정만 된 상태예요. 필요 없으면 내 좌석에서 취소해 주세요.'
            : '좌석 유지를 멈췄어요.');
      }
      return;
    }
    await _tell(notice, loginRejectedMessage: loginRejected);
  }

  Widget _keepBanner() {
    final scheme = Theme.of(context).colorScheme;
    final fg = scheme.onPrimaryContainer;
    return GestureDetector(
      onTap: _openKeepSeat,
      child: BannerCard(
        color: scheme.primaryContainer,
        leading: Icon(Icons.push_pin, size: 22, color: fg),
        trailing: Icon(Icons.chevron_right, color: fg),
        child: ValueListenableBuilder<KeepStatus?>(
          valueListenable: _keepStatus,
          builder: (context, s, _) {
            return Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 3, children: [
              Text('좌석 유지 중', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: fg)),
              Text(
                  _keepStateText(s),
                  style: TextStyle(fontSize: 12.5, color: fg)),
              Text('예약 순서와 종료 시간 보기 · 중지', style: TextStyle(fontSize: 13, color: fg)),
            ]);
          },
        ),
      ),
    );
  }

  String _keepStateText(KeepStatus? status) => switch (status?.phase) {
    null => '현재 좌석 확인 중',
    KeepPhase.troubled => '다시 시도 중',
    KeepPhase.acquiring => status!.lost == 0 ? '빈자리 찾는 중' : '다시 예약하는 중',
    KeepPhase.holding => '${status!.held?.seatCode}번 좌석 · ${status.held?.returnable == true ? '이용 중' : '확정 전'}',
  };

  String _keepSummary() => _keeping ? '동작 중 · ${_keepStateText(_keepStatus.value)}' : '좌석이 풀리면 자동으로 다시 예약';

  /// "살아 있음" 기록을 남기는 간격과, 알림 문구를 고치는 최소 간격. 조회는 1~2초마다 오지만 이 정도면 충분하다.
  static const _beatEvery = Duration(seconds: 60);

  /// 좌석 상태가 그대로인지 (id, 사용 여부, 남은 시간). 그대로면 도면과 목록을 다시 만들지 않는다.
  static bool _sameSeats(List<Seat> a, List<Seat> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i], y = b[i];
      if (x.id != y.id || x.code != y.code || x.chargeTime != y.chargeTime || x.reservable != y.reservable ||
          x.occupied != y.occupied || x.active != y.active || x.remainingTime != y.remainingTime) {
        return false;
      }
    }
    return true;
  }

  void _beat(DateTime now) {
    if (_lastBeat != null && now.difference(_lastBeat!) < _beatEvery) return;
    _lastBeat = now;
    RunMarker.beat(at: now);
  }

  /// 포그라운드 서비스 알림 문구를 고친다. 문구가 바뀌었을 때만, [_beatEvery] 에 한 번 이하로 고친다.
  void _setServiceText(String title, String text, DateTime now) {
    if (_lastNotif != null && now.difference(_lastNotif!) < _beatEvery) return;
    final key = '$title|$text';
    if (key == _lastServiceText) return;
    _lastNotif = now;
    _lastServiceText = key;
    widget.services.background.update(title: title, text: text);
  }

  /// 조회할 때마다 불린다. 실행 배너만 갱신하고, 도면과 목록은 좌석 상태가 바뀐 때만 다시 그린다.
  void _onRunStatus(RunStatus s, String roomName) {
    if (!mounted) return;
    _runStatus.value = s;
    final heldHere = s.heldCode;
    if (heldHere != null && _roomId != null) _setMine(_roomId, heldHere); // 도면에 내 좌석 색으로 보이게
    if (s.seats.isNotEmpty && !_sameSeats(_seatsApi, s.seats)) {
      setState(() {
        _seatsApi = s.seats;
        _seats = _sorted(s.seats);
      });
    }
    final now = DateTime.now();
    _beat(now);
    final shaky = s.errorStreak > 0 ? ' · 서버 응답 불안정' : '';
    final renew = _renewer != null ? ' · 자동 연장 켜짐' : '';
    _setServiceText('좌석 예약 실행 중', '$roomName · 빈 좌석 ${s.free}개 (${_hm(now)})$shaky$renew', now);
  }

  /// 자동 연장이 내 좌석을 확인할 때마다 불린다.
  void _onRenewStatus(RenewStatus s) {
    if (!mounted) return;
    _renewStatus.value = s;
    if (!_keeping) _setMine(s.held?.roomId, s.held?.seatCode);
    if (s.held != null) _returnedByUser = false; // 반납한 뒤 새 좌석을 받았다면 그 좌석은 평소처럼 알린다
    final now = DateTime.now();
    _beat(now);
    // 예약 루프나 좌석 유지가 도는 동안은 거기서 알림 문구를 정한다. 연장만 지켜보는 중일 때만 여기서 정한다.
    if (_runner != null || _keeping) return;
    final held = s.held;
    final rem = held?.remainingMinutes;
    final shaky = s.errorStreak > 0 ? ' · 서버 응답 불안정' : '';
    _setServiceText(
      '자동 연장 실행 중',
      held == null
          ? '좌석을 기다리는 중 (${_hm(now)})$shaky'
          : '${held.seatCode}번 좌석${rem == null ? '' : ' · 남은 ${longRemaining(rem)}'} · 연장 ${s.renewed}번 (${_hm(now)})$shaky',
      now,
    );
  }

  /// 연장에 성공하거나 실패했을 때 알린다. 앱이 보이면 잠깐 뜨는 안내, 안 보이면 시스템 알림이다 (팝업으로 가로막지 않는다).
  void _onRenewEvent(RenewEvent e) {
    if (!mounted) return;
    final where = e.seat.roomName.isEmpty ? '' : '${e.seat.roomName} ';
    final String title, body;
    if (e.kind == RenewEventKind.renewed) {
      title = '연장했어요';
      body = '$where${e.seat.seatCode}번 좌석을 연장했어요. (이번 실행 ${e.count}번째)';
    } else {
      if (e.failStreak != 1) return; // 실패가 이어져도 처음 한 번만 알린다 (다시 시도하는 건 기록에 남는다)
      final retry = e.retryIn?.inMinutes ?? 5;
      title = '연장하지 못했어요';
      body = '$where${e.seat.seatCode}번 좌석: ${e.message}. $retry분 뒤에 다시 시도해요. 도서관 밖이라면 안으로 들어와 주세요.';
    }
    if (widget.services.desktop || !_inForeground) {
      unawaited(widget.services.notifier.show(title: title, body: body));
    } else {
      _toast('$title $body');
    }
  }

  /// 예약 루프가 끝난 이유를 알릴 문구. [watching] 이면 좌석을 받은 뒤 자동 연장을 이어 가는 중이다.
  _Notice? _huntNotice(RunOutcome outcome, String roomName, {bool watching = false}) {
    final minutes = widget.services.renewPolicy.threshold.inMinutes;
    return switch (outcome) {
      Reserved(:final seat) => _Notice(
          good: true,
          title: '배정 완료!',
          body: '$roomName ${seat.code}번 좌석이 배정됐어요. 도서관 홈페이지에서 확인해 주세요.'
              '${watching ? ' 자동 연장이 켜져 있어서, 이 좌석을 계속 지켜보다가 이용 종료 $minutes분 전에 연장해요. 앱을 끄지만 않으면 돼요.' : ''}',
        ),
      Stopped() => null,
      LoginRejected() => const _Notice(
          title: '로그인에 실패해 예약을 멈췄어요',
          body: '학번 또는 비밀번호가 올바르지 않아요. 여러 번 틀리면 5분간 로그인이 막히니, 도서관 홈페이지에서 먼저 로그인해 보고 다시 시도해 주세요.',
        ),
      ServerUnavailable(:final downFor, :final lastError) => _Notice(
          title: '서버가 응답하지 않아 예약을 멈췄어요',
          body: '${downFor.inMinutes}분 넘게 도서관 서버에 연결되지 않았어요. ($lastError) 잠시 뒤 다시 시작해 주세요.',
        ),
      ReserveRejected(:final seat, :final message, immediate: true) => _Notice(
          title: '${seat.code}번 좌석 예약을 마치지 못했어요',
          body: message,
        ),
      ReserveRejected(:final seat, :final message) => _Notice(
          title: '${seat.code}번 좌석 예약이 계속 거절돼 멈췄어요',
          body: '$message\n이미 좌석을 배정받았거나 이용 제한 중일 수 있어요. 도서관 홈페이지에서 확인해 주세요.',
        ),
      KeepingSeat(:final held, best: true) => _Notice(
          good: true,
          title: '이미 가장 원하는 좌석이에요',
          body: watching
              ? '${held.roomName} ${held.seatCode}번 좌석을 이미 갖고 있어요. 더 바꿀 좌석이 없어서 예약은 마치고, 자동 연장만 계속해요.'
              : '${held.roomName} ${held.seatCode}번 좌석을 이미 갖고 있어요. 더 바꿀 좌석이 없어서 멈췄어요.',
        ),
      // 예약 요청의 응답을 받지 못했거나 다른 곳(홈페이지)에서 잡은 좌석이 이미 있어서 더 예약하지 않고 마친 경우
      KeepingSeat(:final held) => _Notice(
          good: true,
          title: '좌석이 이미 배정돼 있어요',
          body: '${held.roomName} ${held.seatCode}번 좌석이 이미 배정돼 있어서 더 예약하지 않고 마쳤어요. '
              '(예약 요청의 응답을 받지 못했거나, 다른 곳에서 예약한 좌석이에요.)'
              '${watching ? ' 자동 연장만 계속해요.' : ''}',
        ),
      ReplaceFailed(:final wanted, :final old, :final restored, :final message) => _Notice(
          title: restored ? '${wanted.code}번으로 바꾸지 못했어요' : '좌석을 바꾸다 실패했어요',
          body: restored
              ? '${wanted.code}번으로 바꾸지 못해 원래 ${old.seatCode}번 좌석을 다시 예약했어요. '
                  '${old.returnable ? '이용 시간과 배정 확정 여부를 확인해 주세요.' : ''}'
              : '${old.seatCode}번에서 ${wanted.code}번으로 바꾸는 중 문제가 생겼어요. $message '
                  '지금 도서관 홈페이지에서 좌석을 확인해 주세요.',
        ),
      EnvironmentLost() => const _Notice(
          title: '백그라운드 실행이 끝나 예약을 멈췄어요',
          body: '시스템이 예약 서비스를 종료했어요. 앱을 열고 다시 시작해 주세요.',
        ),
      Crashed(:final error) => _Notice(title: '오류로 예약이 멈췄어요', body: '$error'),
    };
  }

  /// 자동 연장이 끝난 이유를 알릴 문구. 사용자가 멈춘 것이면 null.
  _Notice? _renewNotice(RenewOutcome o) {
    final seat = o.lastSeat?.seatCode;
    return switch (o.reason) {
      RenewEndReason.stopped => null,
      // 준비 중 반납하면 연장이 첫 조회에서 이미 빈 목록을 받을 수 있다.
      RenewEndReason.seatEnded || RenewEndReason.noSeat when _returnedByUser => null,
      // 이용을 시작하기 전(배정만 된 상태)에 사라졌다: 시간 안에 도서관 안에서 배정확정을 못 했거나 다른 곳에서 취소했을 수 있다.
      RenewEndReason.seatEnded when o.lastSeat != null && !o.lastSeat!.returnable => _Notice(
          title: '배정된 좌석이 사라졌어요',
          body: '${seat ?? ''}번 좌석이 이용을 시작하기 전에 없어졌어요. 정해진 시간 안에 도서관 안에서 배정확정을 하지 않았거나, '
              '다른 곳에서 취소했을 수 있어요. 도서관 홈페이지에서 확인해 주세요.',
        ),
      RenewEndReason.seatEnded => o.failing
          ? _Notice(
              title: '연장하지 못한 채 이용이 끝났어요',
              body: '${seat ?? ''}번 좌석을 연장하지 못했어요. (${o.message}) 도서관 안에서 홈페이지로 직접 연장해 보거나, 좌석을 다시 예약해 주세요.',
            )
          : _Notice(
              good: true,
              title: '좌석 이용이 끝났어요',
              body: '${seat ?? ''}번 좌석 이용이 끝나 자동 연장을 멈췄어요.${o.renewed > 0 ? ' 이번에 ${o.renewed}번 연장했어요.' : ''}',
            ),
      RenewEndReason.noSeat => const _Notice(
          title: '연장할 좌석이 없어요',
          body: '지금 갖고 있는 좌석이 없어서 자동 연장을 시작하지 않았어요. 좌석을 잡은 뒤 다시 시작해 주세요.',
        ),
      RenewEndReason.loginRejected => const _Notice(
          title: '로그인에 실패해 자동 연장을 멈췄어요',
          body: '학번 또는 비밀번호가 올바르지 않아요. 여러 번 틀리면 5분간 로그인이 막히니, 도서관 홈페이지에서 먼저 로그인해 보고 다시 시도해 주세요.',
        ),
      RenewEndReason.serverUnavailable => _Notice(
          title: '서버가 응답하지 않아 자동 연장을 멈췄어요',
          body: '${o.downFor?.inMinutes ?? 0}분 넘게 도서관 서버에 연결되지 않았어요. (${o.message}) 잠시 뒤 다시 시작해 주세요.',
        ),
      RenewEndReason.environmentLost => const _Notice(
          title: '백그라운드 실행이 끝나 자동 연장을 멈췄어요',
          body: '시스템이 서비스를 종료했어요. 앱을 열고 다시 시작해 주세요.',
        ),
      RenewEndReason.crashed => _Notice(title: '오류로 자동 연장이 멈췄어요', body: o.message),
    };
  }

  /// 안내를 알린다. 컴퓨터에서는 창이 떠 있어도 다른 창에 가려 있거나 다른 일을 하는 중일 수 있어서 늘 시스템 알림으로 알린다.
  /// 폰에서는 앱이 보일 때만 팝업, 안 보이면 알림이다. [loginRejectedMessage] 가 있으면 로그인 실패 전용 팝업을 쓴다.
  Future<void> _tell(_Notice notice, {String? loginRejectedMessage}) async {
    if (widget.services.desktop || !_inForeground) {
      await widget.services.notifier.show(title: notice.title, body: notice.body);
    }
    if (_inForeground) {
      if (loginRejectedMessage != null) {
        await _loginFailedDialog(LoginException(loginRejectedMessage));
      } else {
        await _dialog(notice.title, notice.body);
      }
    }
  }

  /// 좌석을 받았는데 자동 연장이 켜져 있어 세션을 끝내지 않을 때, 예약 결과만 먼저 알린다.
  Future<void> _announceHunt(RunOutcome outcome, String roomName) async {
    final notice = _huntNotice(outcome, roomName, watching: true);
    if (notice == null) return;
    _log(notice.title);
    try {
      await _tell(notice);
    } catch (e) {
      debugPrint('안내를 알리지 못했어요: $e');
    }
  }

  /// 예약 루프는 계속 도는데 자동 연장만 오류로 끝났을 때 바로 알린다.
  Future<void> _announceRenewEnd(RenewOutcome o) async {
    final notice = _renewNotice(o);
    if (notice == null) return;
    unawaited(CrashLog.record(o.error ?? o.message, null));
    _log(notice.title);
    try {
      await _tell(notice);
    } catch (e) {
      debugPrint('안내를 알리지 못했어요: $e');
    }
  }

  /// 끝난 이유를 사용자에게 알린다. 앱이 보이면 팝업, 안 보이면 시스템 알림, 어느 쪽이든 화면 위에 안내를 남긴다.
  /// 좌석을 받은 뒤 연장을 이어 가다 끝난 경우([huntAnnounced])에는 연장이 끝난 이유를, 그 밖에는 예약 루프의 결과를 알린다.
  Future<void> _finishRun(
    RunOutcome? hunt,
    RenewOutcome? renew,
    String roomName, {
    bool huntAnnounced = false,
    bool renewAnnounced = false,
  }) async {
    _Notice? notice;
    String? loginRejected; // 로그인이 거절돼 끝났으면 그 메시지
    Object? crash; // 오류로 끝났으면 그 오류
    if (hunt != null && !huntAnnounced) {
      notice = _huntNotice(hunt, roomName);
      if (hunt is LoginRejected) loginRejected = hunt.message;
      if (hunt is Crashed) crash = hunt.error;
    } else if (renew != null && !renewAnnounced) {
      notice = _renewNotice(renew);
      if (renew.reason == RenewEndReason.loginRejected) loginRejected = renew.message;
      if (renew.reason == RenewEndReason.crashed) crash = renew.error ?? renew.message;
    }
    if (crash != null) unawaited(CrashLog.record(crash, null));
    _log(notice?.title ?? (hunt == null || huntAnnounced ? '자동 연장을 멈췄어요' : '예약을 멈췄어요'));
    setState(() {
      _phase = _Phase.idle;
      _lastResult = notice;
      if (loginRejected != null) _loggedIn = false; // 다시 로그인하도록
      // 좌석 이용이 끝났거나 계정이 거절됐으면 더는 내 좌석으로 보이지 않는다 (사용자가 멈춘 것이면 좌석은 그대로다).
      final ended = renew?.reason;
      if (loginRejected != null || ended == RenewEndReason.seatEnded || ended == RenewEndReason.noSeat) _mine = null;
    });
    if (loginRejected != null) unawaited(widget.services.secure.write(_autoLoginBlocked, '1')); // 저장된 계정이 틀렸다
    if (notice == null) return;
    await _tell(notice, loginRejectedMessage: loginRejected);
  }

  Future<void> _showCrashLog() async {
    final list = await CrashLog.read();
    if (!mounted) return;
    final text = list.join('\n\n');
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('오류 기록'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(child: SelectableText(text, style: const TextStyle(fontSize: 11.5))),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (c.mounted) Navigator.pop(c);
              _toast('복사했어요. 개발자에게 붙여 넣어 보내 주세요.');
            },
            child: const Text('복사'),
          ),
          TextButton(
            onPressed: () async {
              await CrashLog.clear();
              if (c.mounted) Navigator.pop(c);
              if (mounted) setState(() => _crashes = []);
            },
            child: const Text('지우기'),
          ),
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('닫기')),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _tapTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _runner?.stop();
    _renewer?.stop();
    _keeper?.stop();
    _id.dispose();
    _pw.dispose();
    _interval.dispose();
    _runStatus.dispose();
    _renewStatus.dispose();
    _keepStatus.dispose();
    CrashLog.listener = null;
    _runLog.dispose();
    _uiTick.dispose();
    super.dispose();
  }

  // ---------- 메뉴 ----------

  /// 확인 간격을 고치는 창. 예약이 도는 동안에는 바꿀 수 없다.
  Future<void> _editInterval() async {
    Navigator.pop(context); // 메뉴를 닫는다
    if (_running) {
      _toast('예약이 도는 동안에는 바꿀 수 없어요. 멈춘 뒤에 바꿔 주세요.');
      return;
    }
    final before = _interval.text;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('확인 간격(초)'),
        content: TextField(
          controller: _interval,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            helperText: '곧 비는 좌석이 있을 때의 간격이에요. 멀면 자동으로 늦춰요. 최소 ${_minIntervalSec.toInt()}초'.keepWords,
            helperMaxLines: 3,
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('취소')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('확인')),
        ],
      ),
    );
    if (!mounted) return;
    final value = double.tryParse(_interval.text.trim());
    if (ok != true || value == null || !value.isFinite) {
      if (ok == true) _toast('숫자로 입력해 주세요. 예: 1.5');
      setState(() => _interval.text = before);
      return;
    }
    setState(() => _interval.text = '${value.clamp(_minIntervalSec, 60)}'.replaceAll(RegExp(r'\.0$'), ''));
    final p = await SharedPreferences.getInstance();
    await p.setString('interval', _interval.text);
  }

  void _openLog() {
    Navigator.pop(context); // 메뉴를 닫는다
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RunLogPage(log: _runLog)));
  }

  /// 메인 화면에 둘 필요가 없는 것들 (기록, 설정, 업데이트, 배터리, 오류 기록).
  Widget _menu() {
    final scheme = Theme.of(context).colorScheme;
    return Drawer(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      child: SafeArea(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 16),
              child: Row(children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: scheme.primary,
                  child: const Icon(Icons.event_seat, size: 20, color: Colors.white),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('도서관 좌석 예약', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                    if (_version.isNotEmpty)
                      Text('버전 $_version', style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant)),
                  ]),
                ),
              ]),
            ),
            const Divider(height: 1),
            const SizedBox(height: 4),
            ListTile(
              leading: Icon(_renewer != null ? Icons.autorenew : Icons.event_seat_outlined,
                  color: _renewer != null ? kGreen : null),
              title: const Text('내 좌석'),
              subtitle: Text(_renewSummary()),
              onTap: () => _openMySeat(fromMenu: true),
            ),
            ListTile(
              leading: Icon(_keeping ? Icons.push_pin : Icons.push_pin_outlined, color: _keeping ? kGreen : null),
              title: const Text('좌석 유지'),
              subtitle: Text(_keepSummary()),
              onTap: () => _openKeepSeat(fromMenu: true),
            ),
            ListTile(leading: const Icon(Icons.history), title: const Text('진행 기록'), onTap: _openLog),
            ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: const Text('확인 간격'),
              subtitle: Text('${_interval.text.trim()}초'),
              onTap: _editInterval,
            ),
            const Divider(height: 16, indent: 16, endIndent: 16),
            if (!widget.services.desktop) // 배터리 제한은 폰에만 있다
              ListTile(
                leading: Icon(_batteryOk ? Icons.battery_charging_full : Icons.battery_alert),
                title: const Text('배터리 제한'),
                isThreeLine: !_batteryOk,
                subtitle: Text(
                    (_batteryOk ? '풀려 있어요' : '켜져 있으면 화면을 끈 채 오래 두었을 때 예약이 멈출 수 있어요').keepWords),
                trailing: _batteryOk ? null : TextButton(onPressed: _requestBattery, child: const Text('제한 풀기')),
              ),
            ListTile(
              leading: const Icon(Icons.system_update_alt),
              title: Text(_checkingUpdate ? '확인하는 중…' : '업데이트 확인'),
              subtitle: Text(_version.isEmpty ? '앱 버전' : '앱 버전 $_version'),
              onTap: _checkingUpdate || _updating
                  ? null
                  : () {
                      Navigator.pop(context);
                      _checkUpdate(manual: true);
                    },
            ),
            if (_crashes.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.bug_report_outlined),
                title: Text('오류 기록 ${_crashes.length}건'),
                onTap: () {
                  Navigator.pop(context);
                  _showCrashLog();
                },
              ),
          ],
        ),
      ),
    );
  }

  // ---------- 화면 ----------

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 960 && MediaQuery.textScalerOf(context).scale(16) <= 22;
    final pin = size.width < 700 && size.height >= 500 &&
        MediaQuery.viewInsetsOf(context).bottom == 0 && !_keeping &&
        (_running || (_loggedIn && _selected.isNotEmpty));
    return Scaffold(
      bottomNavigationBar: pin
          ? Material(
              color: Colors.white,
              child: SafeArea(
                top: false,
                minimum: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (!_running) ...[
                    _renewChip(Theme.of(context).colorScheme),
                    const SizedBox(height: 8),
                  ],
                  _primaryAction(),
                ]),
              ),
            )
          : null,
      appBar: AppBar(
        leading: Builder(
          builder: (c) => IconButton(
            icon: const Icon(Icons.menu),
            tooltip: '메뉴',
            onPressed: () => Scaffold.of(c).openDrawer(),
          ),
        ),
        title: const Text('도서관 좌석 예약', maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (size.width >= 370 && MediaQuery.textScalerOf(context).scale(14) <= 16) ...[
            Tooltip(message: '내 좌석 열기', child: TextButton(onPressed: _openMySeat, child: const Text('내 자리'))),
            Tooltip(message: '좌석 유지 열기', child: TextButton(
              onPressed: _openKeepSeat,
              child: Text(_keeping ? '유지 상태' : '좌석 유지하기'),
            )),
            const SizedBox(width: 8),
          ] else ...[
            IconButton(tooltip: '내 좌석 열기', onPressed: _openMySeat, icon: const Icon(Icons.event_seat_outlined)),
            Tooltip(message: '좌석 유지 열기', child: TextButton(
              onPressed: _openKeepSeat,
              child: Text(_keeping ? '유지 상태' : '좌석 유지하기', textScaler: const TextScaler.linear(1.0)),
            )),
          ],
        ],
      ),
      drawer: _menu(),
      body: SafeArea(

        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: wide ? 1120 : 640),
            child: ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                if (_update != null)
                  UpdateBanner(
                    currentVersion: _version,
                    newVersion: _update!.version,
                    notes: _update!.notes,
                    progress: _updateProgress,
                    busy: _updating,
                    // 스스로 바꿀 수 있는 컴퓨터(Windows)는 폰과 같은 모양(업데이트 버튼, 진행 표시, 예약 중에는 막음)이다.
                    blocked: (_running || _keeping) && (!widget.services.desktop || _canAutoInstall),
                    desktop: widget.services.desktop && !_canAutoInstall,
                    onUpdate: _installUpdate,
                  ),
                if (_lastResult != null && !_running) _resultCard(_lastResult!),
                if (_keeping) _keepBanner(),
                if (_running) _runningBanner(),
                if (wide)
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(flex: 4, child: Column(children: [_loginStep(), _roomStep(), if (!_keeping) _startStep()])),
                    const SizedBox(width: 16),
                    Expanded(flex: 6, child: _seatStep()),
                  ])
                else ...[
                  _loginStep(),
                  _roomStep(),
                  _seatStep(),
                  if (!_keeping && !pin) _startStep() else if (_phase == _Phase.running) _huntControls(),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _runningBanner() {
    final scheme = Theme.of(context).colorScheme;
    final fg = scheme.onPrimaryContainer;
    // 이번 실행에서 좌석을 받고 자동 연장만 이어 가는 중이면 "찾는 중" 표시(돌아가는 아이콘) 대신 배정 완료를 보인다.
    final gotSeat = _phase == _Phase.running && _runner == null && _renewer != null ? _gotSeatTitle : null;
    return BannerCard(
      color: scheme.primaryContainer,
      leading: gotSeat != null
          ? const Icon(Icons.check_circle, color: kGreen)
          : SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4, color: fg)),
      // 조회마다 바뀌는 값은 여기만 다시 그린다 (화면 전체를 다시 그리지 않는다).
      child: ListenableBuilder(
        listenable: Listenable.merge([_runStatus, _renewStatus]),
        builder: (context, _) {
              final s = _runStatus.value;
              final soonest = s?.soonest;
              // 좌석을 받은 뒤 자동 연장만 이어 가는 중이거나, 처음부터 연장만 지켜보는 실행이면 예약 루프는 없다.
              // 시작하는 중에는 아직 루프가 없으므로 어떤 실행을 시작했는지(_huntRun)로 정한다.
              final watching = switch (_phase) {
                _Phase.starting => !_huntRun,
                _Phase.running => _runner == null && _renewer != null,
                _ => _runner == null,
              };
              final title = switch (_phase) {
                _Phase.starting => watching ? '자동 연장을 시작하는 중이에요' : '예약을 시작하는 중이에요',
                _Phase.stopping => '멈추는 중이에요',
                _ => watching ? (gotSeat ?? '자동 연장을 지켜보는 중이에요') : '빈 좌석을 찾는 중이에요',
              };
              return Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 3, children: [
                Text(title, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: fg)),
                if (!watching)
                  Text(
                    s == null ? '첫 확인을 기다리는 중…' : '선택한 ${s.wanted}개 중 지금 빈 좌석 ${s.free}개 · ${s.checks}회 확인',
                    style: TextStyle(fontSize: 12.5, color: fg),
                  ),
                if (!watching && s != null && s.errorStreak > 0)
                  Text('서버 응답이 불안정해요 (${s.errorStreak}번째 재시도). 자동으로 계속 시도해요.',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: scheme.error)),
                // 이미 좌석이 있는데도 도는 이유: 사용자가 "바꾸기"를 해서 더 원하는 좌석이 나기를 기다리는 중이다.
                if (!watching && s?.heldCode != null)
                  Text('지금 ${s!.heldCode}번 좌석을 갖고 있어요. 더 원하는 좌석이 나면 바꿔요.'.keepWords,
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: fg)),
                if (!watching && soonest != null)
                  Text('가장 빨리 비는 좌석: ${soonest.code}번 (이용 종료까지 ${longRemaining(soonest.remainingMinutes!)})',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: fg)),
                ..._renewLines(fg, scheme),
                Text(
                    (widget.services.desktop
                            ? '창을 최소화하거나 가려도 계속 동작해요. 창을 닫으면 ${watching ? '자동 연장' : '예약'}도 멈춰요.'
                            : '홈 화면으로 나가도 계속 동작해요. 최근 앱 목록에서 밀어서 끄면 ${watching ? '자동 연장' : '예약'}도 멈춰요.')
                        .keepWords,
                    style: TextStyle(fontSize: 12, height: 1.35, color: fg.withValues(alpha: 0.8))),
              ]);
        },
      ),
    );
  }

  /// 실행 배너에 붙는 자동 연장 상태. 지금 동작 중인지, 꺼져 있는지가 한눈에 보이게 맨 위에 표시를 둔다.
  List<Widget> _renewLines(Color fg, ColorScheme scheme) {
    final style = TextStyle(fontSize: 12.5, color: fg);
    Widget badge(IconData icon, String text, {bool bold = true}) => Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Row(children: [
            Icon(icon, size: 16, color: fg),
            const SizedBox(width: 6),
            Expanded(child: Text(text, style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.bold : null, color: fg))),
          ]),
        );
    // 시작하는 중에는 아직 연장 루프가 없지만 꺼진 것은 아니다.
    if (_renewer == null && _phase == _Phase.starting && _autoRenew) {
      return [badge(Icons.autorenew, '자동 연장 켜짐', bold: false)];
    }
    if (_renewer == null) return [badge(Icons.pause_circle_outline, '자동 연장 꺼짐', bold: false)];
    final p = widget.services.renewPolicy;
    final r = _renewStatus.value;
    final held = r?.held;
    final timing = (held == null || r == null) ? null : renewTimingText(held, r.checkedAt, p.threshold);
    return [
      badge(Icons.autorenew, '자동 연장 동작 중'),
      if (r == null) Text('내 좌석을 확인하는 중…', style: style),
      if (r != null && held == null) Text('연장할 좌석이 아직 없어요. 좌석이 생기면 지켜봐요.'.keepWords, style: style),
      if (held != null && r != null) ...[
        Text(
            '${held.seatCode}번 좌석${held.remainingMinutes == null ? '' : ' · 이용 종료까지 ${longRemaining(held.remainingMinutes!)}'}'
                    ' (${_hm(r.checkedAt)} 확인)'
                .keepWords,
            style: style),
        if (timing != null) Text(timing.keepWords, style: style),
      ],
      if (r != null && r.renewed > 0) Text('이번 실행에서 ${r.renewed}번 연장했어요.', style: style),
      if (r != null && r.failStreak > 0)
        Text('연장에 실패했어요 (${r.lastFailure}). ${p.retryAfter.inMinutes}분마다 다시 시도해요.'.keepWords,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: scheme.error)),
      if (r != null && r.errorStreak > 0)
        Text('서버 응답이 불안정해요 (${r.errorStreak}번째). 자동으로 계속 시도해요.',
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: scheme.error)),
    ];
  }

  /// 마지막 결과 안내 (배정 완료, 중단 사유, 중간에 멈춤). 닫을 수 있다.
  Widget _resultCard(_Notice n) {
    final scheme = Theme.of(context).colorScheme;
    final bg = n.good ? const Color(0xFFE6F4E8) : scheme.errorContainer;
    final fg = n.good ? const Color(0xFF1B5E20) : scheme.onErrorContainer;
    return BannerCard(
      color: bg,
      leading: Icon(n.good ? Icons.check_circle : Icons.warning_amber_rounded, color: fg),
      trailing: IconButton(
        tooltip: '닫기',
        visualDensity: VisualDensity.compact,
        onPressed: () => setState(() => _lastResult = null),
        icon: Icon(Icons.close, size: 20, color: fg),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 3, children: [
        Text(n.title, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: fg)),
        Text(n.body.keepWords, style: TextStyle(fontSize: 12.5, height: 1.4, color: fg)),
      ]),
    );
  }

  Widget _loginStep() {
    if (_loggedIn) {
      return StepCard(
        step: 1,
        title: '로그인',
        subtitle: '${_id.text.trim()} 님으로 로그인됨',
        done: true,
        trailing: TextButton(
          onPressed: _running || _keeping
              ? null
              : () => setState(() {
                    _invalidateAccountRequests();
                    _loggedIn = false;
                  }),
          child: const Text('변경'),
        ),
      );
    }
    return StepCard(
      step: 1,
      title: '로그인',
      subtitle: '도서관 홈페이지 계정으로 로그인하세요.',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(
          controller: _id,
          readOnly: _running,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.next,
          autofillHints: const [AutofillHints.username],
          decoration: const InputDecoration(labelText: '학번', prefixIcon: Icon(Icons.person_outline)),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _pw,
          readOnly: _running,
          obscureText: true,
          autofillHints: const [AutofillHints.password],
          onSubmitted: (_) => _login(),
          decoration: const InputDecoration(labelText: '비밀번호', prefixIcon: Icon(Icons.lock_outline)),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          controlAffinity: ListTileControlAffinity.leading,
          value: _savePw,
          onChanged: (v) => setState(() => _savePw = v ?? true),
          title: Text(widget.services.desktop ? '이 컴퓨터에 안전하게 저장하고 자동 로그인' : '이 폰에 안전하게 저장하고 자동 로그인'),

        ),
        const SizedBox(height: 4),
        FilledButton(
          onPressed: _loggingIn ? null : _login,
          child: _loggingIn
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('로그인'),
        ),
      ]),
    );
  }

  Widget _roomStep() {
    Widget body;
    if (_loadingRooms && _rooms.isEmpty) {
      body = const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()));
    } else if (_roomsError != null && _rooms.isEmpty) {
      body = Column(children: [
        Text(_roomsError!),
        TextButton(onPressed: _loadRooms, child: const Text('다시 시도')),
      ]);
    } else {
      body = LayoutBuilder(builder: (context, box) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final columns = ((box.maxWidth + 8) / (102 * scale)).floor().clamp(1, 4);
        final w = _rooms.length == 1 ? box.maxWidth : (box.maxWidth - 8 * (columns - 1)) / columns - 0.01;
        return Wrap(spacing: 8, runSpacing: 8, children: [
          for (final r in _rooms)
            SizedBox(
              width: w,
              child: RoomGauge(room: r, horizontal: _rooms.length == 1, selected: r.id == _roomId, onTap: () => _selectRoom(r)),
            ),
        ]);
      });
    }
    return StepCard(
      step: 2,
      title: '열람실 선택',
      done: _room != null,
      trailing: IconButton(
        tooltip: '새로고침',
        onPressed: _loadingRooms ? null : _loadRooms,
        icon: const Icon(Icons.refresh),
      ),
      child: _roomsError != null && _rooms.isNotEmpty
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _hint('열람실 정보를 갱신하지 못해 이전 목록을 표시해요.'),
              body,
            ])
          : body,
    );
  }

  Widget _hint(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text(text, style: TextStyle(fontSize: 13.5, color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );

  Widget _seatStep() {
    final room = _room;
    Widget body;
    if (room == null) {
      body = _hint('먼저 위에서 열람실을 선택해 주세요.');
    } else if (!_loggedIn) {
      body = _hint('로그인하면 이 열람실의 좌석이 나타나요.');
    } else if (_loadingSeats && _seats.isEmpty) {
      body = const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()));
    } else if (_seats.isEmpty) {
      body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _hint('좌석을 아직 불러오지 못했어요.'),
        TextButton.icon(onPressed: _loadSeats, icon: const Icon(Icons.refresh), label: const Text('다시 불러오기')),
      ]);
    } else if (_layout case final layout?) {
      // 도면이 있는 열람실: 작은 미리보기와, 크게 열어 고르는 버튼만 둔다 (범례·설명·고르기 도구는 크게 연 화면에 있다).
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SeatMapPreview(layout: layout, seats: _seatsApi, selected: _selected, mine: _mineHere,
            onOpen: _openBigMap, onDoubleTap: _canQuickStart ? _quickStart : null),
        if (_selected.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text([for (var i = 0; i < _selected.length; i++) '${i + 1}순위 ${_selected[i]}번'].join(' · '),
              maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, height: 1.5, fontWeight: FontWeight.w600)),
        ],
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: _openBigMap,
          icon: const Icon(Icons.open_in_full, size: 18),
          label: Text(_running ? '도면 크게 보기' : '도면에서 좌석 고르기'),
        ),
      ]);
    } else {
      // 도면이 없는 열람실(또는 도면을 못 읽었을 때)에서만 쓰는 대체 화면: 번호 카드를 눌러 고른다.
      body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SeatLegend(showMine: _mineHere != null),
        const SizedBox(height: 12),
        SeatGrid(seats: _seats, selected: _selected, mine: _mineHere,
            onTap: _running ? null : _tapSeat),
        const SizedBox(height: 10),
        ActionChip(
          avatar: const Icon(Icons.clear, size: 18),
          label: const Text('모두 해제'),
          visualDensity: VisualDensity.compact,
          onPressed: _running || _selected.isEmpty ? null : _clearAll,
        ),
      ]);
    }
    return StepCard(
      step: 3,
      title: '좌석 선택',
      subtitle: room == null ? null : '${room.name} · ${_selected.length}개 선택됨',
      done: _selected.isNotEmpty,
      trailing: (room != null && _loggedIn)
          ? IconButton(
              tooltip: '좌석 새로고침',
              onPressed: _loadingSeats || _running ? null : _loadSeats,
              icon: _loadingSeats
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh),
            )
          : null,
      child: _seatsStale && _seats.isNotEmpty
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _hint('새로고침에 실패해 이전 좌석 상태를 표시해요.'),
              body,
            ])
          : body,
    );
  }

  Widget _huntControls() {
    final scheme = Theme.of(context).colorScheme;
    return           ValueListenableBuilder<RunStatus?>(
            valueListenable: _runStatus,
            builder: (context, s, _) {
              final held = s?.heldCode;
              if (_runner == null || held == null) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text('지금 $held번 좌석을 갖고 있어요. 더 원하는 좌석이 나면 바꾸려고 계속 찾는 중이에요.'.keepWords,
                      style: TextStyle(fontSize: 12.5, height: 1.4, color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 6),
                  OutlinedButton(
                    onPressed: _stopHuntOnly,
                    child: Text('좌석 찾기만 멈추기${_renewer != null ? ' (자동 연장은 계속)' : ''}'),
                  ),
                ]),
              );
            },
          );
  }

  Widget _startStep() {
    final scheme = Theme.of(context).colorScheme;
    // 자동 연장만 할 거면(좌석을 안 골랐거나, 연장만 도는 중이면) "예약"이라고 부르지 않는다.
    final renewOnly = _autoRenew && (_phase == _Phase.idle ? _selected.isEmpty : !_huntRun);
    // 좌석을 받은 뒤 자동 연장만 이어 가는 중이면 "시작"이 아니라 하고 있는 중이라고 보여 준다 (예약은 이미 끝났다).
    final watchingOnly = _watchingOnly;
    final got = watchingOnly ? _gotSeatTitle : null;
    return StepCard(
      step: 4,
      title: watchingOnly ? '자동 연장 중' : (renewOnly ? '자동 연장 시작' : '예약 시작'),
      subtitle: got,
      done: got != null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _primaryAction(),
        if (_phase == _Phase.running) _huntControls(),
        // 도는 동안에는 위의 실행 배너가 자동 연장 상태를 보여 준다. 멈춰 있을 때만 켜짐/꺼짐을 알려 준다.
        if (!_running) ...[
          const SizedBox(height: 10),
          _renewChip(scheme),
        ],
      ]),
    );
  }

  bool get _watchingOnly => _phase == _Phase.running && _runner == null && _renewer != null;

  Widget _primaryAction() {
    final scheme = Theme.of(context).colorScheme;
    final watchingOnly = _watchingOnly;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: FilledButton.icon(
        onPressed: switch (_phase) {
          _Phase.idle => _keeping || _loggingIn ? null : _start,
          _Phase.running => _stop,
          _ => null, // 시작하는 중, 멈추는 중에는 누를 수 없다
        },
        // 빈 좌석을 노리는 중일 때만 빨간 "중지하기". 예약이 끝나고 연장만 지켜보는 중이면 "예약 중"처럼 보이지 않게 차분한 색이다.
        style: _phase != _Phase.running
            ? null
            : (watchingOnly
                ? FilledButton.styleFrom(
                    backgroundColor: scheme.secondaryContainer, foregroundColor: scheme.onSecondaryContainer)
                : FilledButton.styleFrom(backgroundColor: scheme.error)),
        icon: switch (_phase) {
          _Phase.idle => const Icon(Icons.play_arrow),
          _Phase.running => const Icon(Icons.stop),
          _ => const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        },
        label: Text(
          switch (_phase) {
            _Phase.starting => '시작하는 중…',
            _Phase.stopping => '멈추는 중…',
            _Phase.running => watchingOnly ? '자동 연장 중지' : '중지하기',
            _Phase.idle => _selected.isEmpty ? (_autoRenew ? '자동 연장만 시작' : '예약 시작') : '선택한 ${_selected.length}개 좌석 예약 시작',
          },
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }

  /// 자동 연장이 켜져 있는지 보여 준다. 누르면 내 좌석 화면으로 가서 켜고 끌 수 있다.
  Widget _renewChip(ColorScheme scheme) {
    final on = _autoRenew;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: _openMySeat,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(color: kAppBg, borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          Icon(on ? Icons.autorenew : Icons.pause_circle_outline, size: 18, color: on ? scheme.primary : scheme.outline),
          const SizedBox(width: 8),
          Expanded(
            child: Text(on ? '자동 연장 켜짐 · 시작하면 함께 동작해요' : '자동 연장 꺼짐',
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
          ),
          Icon(Icons.chevron_right, size: 18, color: scheme.outline),
        ]),
      ),
    );
  }
}
