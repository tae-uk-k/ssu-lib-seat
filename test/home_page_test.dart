import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lib_seat/api.dart';
import 'package:lib_seat/auto_renewer.dart';
import 'package:lib_seat/background.dart';
import 'package:lib_seat/main.dart';
import 'package:lib_seat/my_seat_page.dart';
import 'package:lib_seat/reservation_runner.dart';
import 'package:lib_seat/seat_keeper.dart';
import 'package:lib_seat/seat_map.dart';
import 'package:lib_seat/run_state.dart';
import 'package:lib_seat/seat_layout.dart';
import 'package:lib_seat/services.dart';
import 'package:lib_seat/update_check.dart';
import 'package:lib_seat/windows_installer.dart';
import 'package:lib_seat/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ---------- 가짜들 ----------

final _layout53 = SeatLayout.fromJson(
  jsonDecode(File('assets/layouts/r53.json').readAsStringSync()) as Map<String, dynamic>,
);

class FakeLibrary implements LibraryApi {
  FakeLibrary({
    List<List<Seat>>? script,
    this.loginError,
    this.reserveResult = const {'success': true},
    this.held = const [],
  }) : script = script ?? [_seats()];

  /// 조회할 때마다 차례로 돌려준다 (끝나면 마지막 것을 반복).
  final List<List<Seat>> script;
  final Exception? loginError;
  Future<void> Function()? onLogin;
  Future<List<Seat>> Function(int roomId)? onSeats;
  final Map<String, dynamic> reserveResult;

  /// 예약이 성공하면 내 좌석이 이 좌석으로 생긴다 (없으면 생기지 않는다).
  MyCharge? grantOnReserve;

  /// 내 좌석을 조회할 때 던질 오류 (없으면 정상).
  Exception? heldFailure;

  /// 다음 한 번만 던질 오류 (로그인이 풀렸다가 다시 로그인하면 정상으로 돌아오는 상황).
  Exception? heldFailureOnce;

  /// 연장 요청에 대한 서버 응답과, 도서관 안에 있다고 확인되는지.
  Map<String, dynamic> renewResult = const {'success': true};
  bool arrived = true;

  /// 내가 이미 갖고 있는 좌석 (비어 있으면 없음). 취소하면 사라진다.
  final List<MyCharge> held;
  int logins = 0, seatCalls = 0, reserveCalls = 0, heldCalls = 0;
  final reservedIds = <int>[];

  /// 상태를 바꾼 요청의 순서 ('cancel:예약번호', 'return:예약번호', 'reserve:좌석id').
  final calls = <String>[];

  @override
  Future<void> login(String uid, String pw) async {
    logins++;
    if (loginError != null) throw loginError!;
    await onLogin?.call();
  }

  @override
  Future<List<Room>> rooms() async => [
        Room(id: 53, name: '숭실스퀘어ON(2F)', floor: 2, chargeable: true, message: null, total: 12, available: 2, occupied: 10),
      ];

  @override
  Future<List<Seat>> seats(int roomId) async {
    final i = seatCalls++;
    if (onSeats != null) return onSeats!(roomId);
    return script[i < script.length ? i : script.length - 1];
  }

  @override
  Future<Map<String, dynamic>> reserve(int seatId) async {
    reserveCalls++;
    reservedIds.add(seatId);
    calls.add('reserve:$seatId');
    if (reserveResult['success'] == true && grantOnReserve != null) held.add(grantOnReserve!);
    return reserveResult;
  }

  @override
  Future<List<MyCharge>> myCharges() async {
    heldCalls++;
    final once = heldFailureOnce;
    if (once != null) {
      heldFailureOnce = null;
      throw once;
    }
    if (heldFailure != null) throw heldFailure!;
    return List.of(held);
  }

  /// 반납·취소 요청에 차례로 돌려줄 응답 (비면 성공). 성공하면 내 좌석에서 사라진다.
  final releaseScript = <Map<String, dynamic>>[];

  /// 다음 반납·취소 요청 한 번에 던질 오류 (연결이 끊긴 상황).
  Exception? releaseFailureOnce;

  Map<String, dynamic> _release(int chargeId) {
    final failure = releaseFailureOnce;
    if (failure != null) {
      releaseFailureOnce = null;
      throw failure;
    }
    final res = releaseScript.isEmpty ? <String, dynamic>{'success': true} : releaseScript.removeAt(0);
    if (res['success'] == true) held.removeWhere((c) => c.id == chargeId);
    return res;
  }

  @override
  Future<Map<String, dynamic>> cancelCharge(int chargeId) async {
    calls.add('cancel:$chargeId');
    return _release(chargeId);
  }

  @override
  Future<Map<String, dynamic>> returnCharge(int chargeId) async {
    calls.add('return:$chargeId');
    return _release(chargeId);
  }

  @override
  Future<Map<String, dynamic>> renewCharge(int chargeId) async {
    calls.add('renew:$chargeId');
    return renewResult;
  }

  @override
  Future<bool> checkArrival(int roomId, String method) async {
    calls.add('arrival:$method');
    return arrived;
  }

  /// 내 좌석 화면의 "도서관 안 확인"이 받는 응답. 비어 있으면 [arrived] 로 만든다. [arrivalFailure] 가 있으면 대신 던진다.
  ArrivalCheck? arrivalResult;
  Exception? arrivalFailure;

  /// 다음 한 번만 던질 오류 (로그인이 풀렸다가 다시 로그인하면 정상으로 돌아오는 상황).
  Exception? arrivalFailureOnce;
  final arrivalRooms = <int>[];

  @override
  Future<ArrivalCheck> arrivalCheck(int roomId, String method) async {
    arrivalRooms.add(roomId);
    calls.add('arrivalCheck:$method');
    final once = arrivalFailureOnce;
    if (once != null) {
      arrivalFailureOnce = null;
      throw once;
    }
    if (arrivalFailure != null) throw arrivalFailure!;
    return arrivalResult ?? ArrivalCheck(accepted: true, confirmed: arrived);
  }
}

/// 좌석을 반납하면 그 7번 좌석이 비어 보이게 되는 서버 (반납 직후 예약 루프가 같은 좌석을 다시 잡는지 보려고).
class _FreeingLibrary extends FakeLibrary {
  _FreeingLibrary({super.script, super.held});

  @override
  Future<Map<String, dynamic>> returnCharge(int chargeId) async {
    final r = await super.returnCharge(chargeId);
    if (r['success'] == true) script.add(_seats(free: {7}));
    return r;
  }
}

/// 예약 요청에는 "거절"이라고 답하지만 실제로는 좌석이 배정돼 있는 서버 (응답과 달리 배정된 경우).
class _AssignedButRejectedLibrary extends FakeLibrary {
  _AssignedButRejectedLibrary({super.script}) : super(held: []);

  @override
  Future<Map<String, dynamic>> reserve(int seatId) async {
    await super.reserve(seatId); // 호출 횟수를 센다
    // 노린 좌석이 아니라 다른 좌석(3번)이 배정돼 있다 (응답을 놓친 예약이 아니라 다른 곳에서 잡은 경우)
    held.add(MyCharge(id: 900, seatId: 103, seatCode: '3', roomId: 53, roomName: '숭실스퀘어ON(2F)', returnable: false));
    return {'success': false, 'code': 'error.x', 'message': '처리 중 오류가 났어요'};
  }
}

/// 12개 좌석(번호 1~12). [free] 에 든 번호만 비어 있다. 사용 중인 좌석은 남은 시간이 있다.
List<Seat> _seats({Set<int> free = const {}}) => [
      for (var i = 1; i <= 12; i++)
        Seat(
          id: 100 + i,
          code: '$i',
          active: true,
          occupied: !free.contains(i),
          remainingTime: free.contains(i) ? 0 : 30 + i,
          chargeTime: free.contains(i) ? 0 : 240,
        ),
    ];

class FakeBackground implements BackgroundService {
  int inits = 0, starts = 0, stops = 0, updates = 0, batteryRequests = 0;
  bool startOk = true, alive = true;

  /// 배터리 최적화에서 제외돼 있는지. 기본은 true 라서 대부분의 시험에는 안내 팝업이 뜨지 않는다.
  bool batteryOk = true;

  /// 시스템 허용 창에서 사용자가 "허용"을 누른 것으로 칠지.
  bool batteryGrant = true;

  /// 있으면 stop() 이 이 Completer 가 끝날 때까지 기다린다 ("멈추는 중" 상태를 눈으로 확인하려고).
  Completer<void>? stopGate;

  /// 있으면 start() 가 이 Completer 가 끝날 때까지 기다린다 ("시작하는 중" 상태를 눈으로 확인하려고).
  Completer<void>? startGate;

  @override
  Future<void> init() async => inits++;
  @override
  Future<void> requestPermission() async {}
  @override
  Future<bool> start({required String title, required String text}) async {
    starts++;
    final g = startGate;
    if (g != null) await g.future;
    return startOk;
  }

  @override
  Future<void> update({required String title, required String text}) async => updates++;
  @override
  Future<void> stop() async {
    stops++;
    final g = stopGate;
    if (g != null) await g.future;
  }

  @override
  Future<bool> isAlive() async => alive;
  @override
  Future<bool> isBatteryUnrestricted() async => batteryOk;
  @override
  Future<bool> requestBatteryUnrestricted() async {
    batteryRequests++;
    if (batteryGrant) batteryOk = true;
    return batteryOk;
  }
}

class FakeNotifier implements ResultNotifier {
  final shown = <String>[];
  @override
  Future<void> init() async {}
  @override
  Future<void> show({required String title, required String body}) async => shown.add('$title | $body');
}

/// 앱 안에서 스스로 새 버전으로 바뀌는 것(Windows)을 흉내 낸다.
class FakeInstaller implements AppInstaller {
  bool can = true;
  Object? failure;
  final installed = <String>[];

  @override
  Future<bool> canInstall(UpdateInfo u) async => can;

  @override
  Future<void> installAndRestart(UpdateInfo u, {required String oldVersion, void Function(double)? onProgress}) async {
    onProgress?.call(0.5);
    final f = failure;
    if (f != null) throw f;
    installed.add('${u.version} from $oldVersion');
  }
}

/// 저장된 기록을 흉내 낸다 (앱을 껐다 켜도 남는지 시험한다).
class MemoryLogStore implements LogStore {
  MemoryLogStore([List<String> saved = const []]) : lines = List.of(saved);
  final List<String> lines;
  @override
  Future<List<String>> load() async => List.of(lines);
  @override
  void append(String line) => lines.add(line);
  @override
  Future<void> clear() async => lines.clear();
}

class MemoryStore implements SecureStore {
  final data = <String, String>{};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
  @override
  Future<void> delete(String key) async => data.remove(key);
}

/// 업데이트 서버: 릴리스가 아직 없다고(404) 답한다.
class _NoRelease implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? s, Future<void>? c) async =>
      ResponseBody.fromString(jsonEncode({'message': 'Not Found'}), 404, headers: {
        Headers.contentTypeHeader: ['application/json'],
      });
  @override
  void close({bool force = false}) {}
}

/// 업데이트 서버: 지금보다 높은 버전(1.0.9)의 릴리스가 있다고 답한다.
class _NewRelease implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? s, Future<void>? c) async =>
      ResponseBody.fromString(
          jsonEncode({
            'tag_name': 'v1.0.9',
            'html_url': 'https://github.com/tae-uk-k/ssu-lib-seat/releases/tag/v1.0.9',
            'draft': false,
            'prerelease': false,
            'body': '시험용 릴리스',
            'assets': [
              {'name': 'ssu-lib-seat-1.0.9.apk', 'browser_download_url': 'https://x/a.apk', 'size': 3},
            ],
          }),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          });
  @override
  void close({bool force = false}) {}
}

Duration _sameInterval(Duration base, int? soonestMinutes) => base;

class Rig {
  Rig({
    FakeLibrary? api,
    FakeBackground? bg,
    FakeNotifier? notifier,
    MemoryLogStore? logStore,
    this.installer,
    this.desktop = false,
    this.newRelease = false,
    this.withMap = false,
  })  : api = api ?? FakeLibrary(),
        logStore = logStore ?? MemoryLogStore(),
        bg = bg ?? FakeBackground(),
        notifier = notifier ?? FakeNotifier();

  final FakeLibrary api;
  final FakeBackground bg;
  final FakeNotifier notifier;
  final MemoryLogStore logStore;
  final store = MemoryStore();

  /// 앱 안에서 스스로 새 버전으로 바뀌는 것 (없으면 다운로드 페이지를 여는 방식).
  final FakeInstaller? installer;

  /// 앱을 끝내라고 한 횟수.
  int quits = 0;

  /// 컴퓨터(Windows/macOS)용 동작으로 시험한다.
  final bool desktop;

  /// 새 버전이 나와 있다고 답하는 업데이트 서버를 쓴다.
  final bool newRelease;

  /// 53번 열람실에 홈페이지 도면이 있는 것으로 한다. 끄면 도면이 없는 열람실이라 번호 카드로 좌석을 고른다 (대부분의 시험이 이쪽이 편하다).
  final bool withMap;
  bool layoutFails = false;

  /// 컴퓨터용 업데이트 안내가 연 웹 주소들.
  final openedUrls = <String>[];

  AppServices get services => AppServices(
        newApi: () => api,
        background: bg,
        notifier: notifier,
        secure: store,
        updater: UpdateChecker(dio: Dio()..httpClientAdapter = newRelease ? _NewRelease() : _NoRelease()),
        desktop: desktop,
        openUrl: (url) async {
          openedUrls.add(url);
          return true;
        },
        layoutFor: (room) async {
          if (layoutFails) throw const FormatException('invalid layout');
          return withMap && room == 53 ? _layout53 : null;
        },
        logStore: logStore,
        installer: installer,
        quit: () async => quits++,
        // 자동 연장 시간표도 시험용으로 아주 짧게 (문턱 30분은 그대로)
        renewPolicy: const RenewPolicy(
          retryAfter: Duration(milliseconds: 60),
          maxPoll: Duration(milliseconds: 20),
          minPoll: Duration(milliseconds: 5),
          seatWait: Duration(milliseconds: 20),
          confirmGap: Duration(milliseconds: 5),
          afterRenew: Duration(seconds: 5), // 실제 시계로 재므로, 시험 동안 같은 좌석을 두 번 연장하지 않게 길게
          errorBackoff: Duration(milliseconds: 5),
          maxErrorBackoff: Duration(milliseconds: 20),
        ),
        keepPolicy: const KeepPolicy(
          unconfirmedPoll: Duration(milliseconds: 40),
          edgePoll: Duration(milliseconds: 10),
          confirmedPoll: Duration(milliseconds: 40),
          afterReserve: Duration(milliseconds: 5),
          minuteLength: Duration(milliseconds: 1),
          minWait: Duration(milliseconds: 5),
          rejectedWait: Duration(milliseconds: 50),
          errorBackoff: Duration(milliseconds: 5),
          maxErrorBackoff: Duration(milliseconds: 20),
          aliveEvery: Duration(milliseconds: 40),
        ),
        // 확인 간격을 시험용으로 아주 짧게
        policyFor: (_) => const RunPolicy(
          interval: Duration(milliseconds: 20),
          maxBackoff: Duration(milliseconds: 40),
          giveUpAfter: Duration(milliseconds: 400),
          maxReserveFailures: 3,
          pacing: _sameInterval, // 남은 시간이 있어도 시험에서는 늘 짧은 간격
        ),
      );
}

Future<void> _pumpApp(WidgetTester tester, Rig rig) async {
  tester.view.physicalSize = const Size(800, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(App(services: rig.services));
  await tester.pump(const Duration(milliseconds: 50));
}

/// 잠깐씩 시간을 흘려 보낸다 (가짜 시계 위에서 타이머와 Future 가 진행되게).
Future<void> _settle(WidgetTester tester, {int ms = 200}) async {
  for (var i = 0; i < ms ~/ 20; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// 팝업, 펼침 같은 애니메이션이 끝날 때까지 기다린다 (예약이 도는 중에는 진행 표시가 계속 돌아서 쓰지 않는다).
Future<void> _settleAnim(WidgetTester tester) => tester.pumpAndSettle(const Duration(milliseconds: 50));

/// 왼쪽 위 메뉴(서랍)를 연다.
Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.byTooltip('메뉴'));
  await _settleAnim(tester);
}

/// 메뉴에서 "내 좌석" 화면을 연다. 예약이 도는 중에는 진행 표시가 계속 돌아서 pumpAndSettle 을 쓸 수 없다.
Future<void> _openMySeat(WidgetTester tester, {bool running = false}) async {
  await tester.tap(find.byTooltip('메뉴'));
  await (running ? _settle(tester, ms: 400) : _settleAnim(tester));
  await tester.tap(find.text('내 좌석'));
  await (running ? _settle(tester, ms: 600) : _settleAnim(tester));
}

/// 메뉴에서 "진행 기록" 화면을 연다.
Future<void> _openLog(WidgetTester tester, {bool running = false}) async {
  await tester.tap(find.byTooltip('메뉴'));
  await (running ? _settle(tester, ms: 400) : _settleAnim(tester));
  await tester.tap(find.text('진행 기록'));
  await (running ? _settle(tester, ms: 600) : _settleAnim(tester));
}

Future<void> _login(WidgetTester tester) async {
  await tester.enterText(find.widgetWithText(TextField, '학번'), '20240001');
  await tester.enterText(find.widgetWithText(TextField, '비밀번호'), 'pw1234');
  await tester.tap(find.widgetWithText(FilledButton, '로그인'));
  await _settle(tester);
}

/// 도면에서 내가 예약한 좌석 색(초록 바탕 + 진한 초록 테두리)으로 칠해진 칸. 화면의 다른 초록 원(완료 표시)과 구별하려고 테두리까지 본다.
Finder _mineTiles() => find.byWidgetPredicate((w) {
      if (w is! DecoratedBox || w.decoration is! BoxDecoration) return false;
      final d = w.decoration as BoxDecoration;
      final border = d.border;
      return d.color == kMineBg && border is Border && border.top.color == kMineBorder && d.shape == BoxShape.rectangle;
    });

/// 도면에서 "내가 고른 좌석" 색(분홍)으로 칠해진 칸 (사용 중인 좌석은 조금 연하게 칠한다).
Finder _pickedTiles() => find.byWidgetPredicate((w) {
      if (w is! DecoratedBox || w.decoration is! BoxDecoration) return false;
      final c = (w.decoration as BoxDecoration).color;
      return c == kPicked || c == kPicked.withValues(alpha: 0.78);
    });

Future<void> _pickList(WidgetTester tester, List<String> codes) async {
  // 도면이 없는 열람실이라 번호 카드가 보인다. 카드를 직접 눌러 고른다.
  for (final c in codes) {
    await tester.tap(find.text(c).first);
    await tester.pump(const Duration(milliseconds: 350));
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'autoRenew': false}); // 자동 연장은 시험 대부분에서 끄고, 필요한 시험에서만 켠다
    PackageInfo.setMockInitialValues(
      appName: 'lib_seat',
      packageName: 'kr.ssu.libseat.lib_seat',
      version: '1.0.1',
      buildNumber: '2',
      buildSignature: '',
    );
  });

  testWidgets('앱이 뜨고, 열람실 목록이 보이고, 서비스가 초기화된다', (tester) async {
    final rig = Rig();
    await _pumpApp(tester, rig);
    expect(find.text('도서관 좌석 예약'), findsOneWidget);
    expect(find.text('숭실스퀘어ON(2F)'), findsWidgets);
    expect(rig.bg.inits, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('로그인 → 좌석 선택 → 예약 시작 → 좌석이 나면 배정 완료 (앱이 보일 때는 팝업)', (tester) async {
    final api = FakeLibrary(
      script: [_seats(), _seats(), _seats(free: {5}), _seats(free: {5})],
    );
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5', '8']);

    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 400);

    expect(rig.bg.starts, 1);
    expect(api.reservedIds, [105]); // 5번 좌석(id 105)
    expect(find.text('배정 완료!'), findsWidgets); // 팝업
    expect(rig.notifier.shown, isEmpty); // 앱이 보이는 중이라 시스템 알림은 없다
    expect(rig.bg.stops, 1); // 끝나면 서비스도 정리
    expect(await RunMarker.readInterrupted(), isNull);

    await tester.tap(find.widgetWithText(TextButton, '확인'));
    await _settleAnim(tester); // 팝업이 닫히는 애니메이션
    expect(find.byType(AlertDialog), findsNothing); // 팝업은 닫혔고
    expect(find.textContaining('5번 좌석이 배정됐어요'.keepWords), findsOneWidget); // 화면 위 결과 카드에 남아 있다
  });

  testWidgets('앱이 백그라운드에 있을 때 배정되면 시스템 알림으로 알린다', (tester) async {
    final api = FakeLibrary(script: [_seats(), _seats(free: {5})]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);

    // 시작한 뒤 홈 화면으로 나간 상태. (예약이 몇십 ms 안에 끝나므로 시작 전에 맞춰 둔다. inactive 는 화면 갱신은 계속된다)
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 400);

    expect(rig.notifier.shown, hasLength(1));
    expect(rig.notifier.shown.single, contains('배정 완료'));
    expect(rig.notifier.shown.single, contains('5번'));
    expect(find.byType(AlertDialog), findsNothing); // 팝업은 띄우지 않는다
  });

  testWidgets('시작 버튼을 연달아 눌러도 서비스와 예약 루프는 한 번만 시작된다', (tester) async {
    final api = FakeLibrary(script: [_seats()]); // 계속 빈자리 없음
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);

    final start = find.textContaining('좌석 예약 시작');
    await tester.tap(start);
    await tester.tap(start, warnIfMissed: false);
    await tester.tap(start, warnIfMissed: false);
    await _settle(tester, ms: 200);

    expect(rig.bg.starts, 1);
    expect(find.text('중지하기'), findsOneWidget);

    // 멈춤
    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 200);
    expect(find.textContaining('좌석 예약 시작'), findsOneWidget);
    expect(rig.bg.stops, 1);
  });

  testWidgets('멈추는 중에는 다시 시작할 수 없고, 끝난 뒤 다시 시작해도 루프는 하나만 돈다', (tester) async {
    final gate = Completer<void>();
    final bg = FakeBackground()..stopGate = gate; // 서비스 종료가 끝나기 전까지 "멈추는 중"에 머문다
    final api = FakeLibrary(script: [_seats()]);
    final rig = Rig(api: api, bg: bg);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);

    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 100);
    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 100);

    expect(find.text('멈추는 중…'), findsOneWidget);
    expect(find.textContaining('좌석 예약 시작'), findsNothing); // 멈추는 중에는 시작 버튼이 없다 -> 겹쳐 시작할 수 없다
    expect(bg.starts, 1);

    gate.complete(); // 서비스 종료 끝
    await _settle(tester, ms: 100);
    expect(find.textContaining('좌석 예약 시작'), findsOneWidget);

    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 100);
    expect(bg.starts, 2);

    // 조회 속도는 루프 "하나"의 속도여야 한다 (20ms 간격이면 200ms 동안 많아야 십여 번. 두 개가 돌면 두 배가 된다)
    final before = api.seatCalls;
    await _settle(tester, ms: 200);
    expect(api.seatCalls - before, lessThanOrEqualTo(14));
    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 100);
  });

  testWidgets('로그인이 거절되면 재시도 없이 멈추고 안내한다', (tester) async {
    final api = FakeLibrary(loginError: LoginException('error.authentication'));
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester); // 첫 로그인 시도 1번
    expect(find.text('로그인에 실패했어요'), findsOneWidget);
    expect(api.logins, 1);
  });

  testWidgets('백그라운드 서비스를 못 띄워도 예약은 돌고, 사용자에게 알린다', (tester) async {
    final rig = Rig(bg: FakeBackground()..startOk = false, api: FakeLibrary(script: [_seats()]));
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 100);
    expect(find.text('중지하기'), findsOneWidget); // 돌고 있다
    expect(find.textContaining('백그라운드 실행을 시작하지 못했어요'), findsWidgets);
    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 100);
  });

  testWidgets('서비스가 시스템에 의해 끝나면 예약을 멈추고 알린다', (tester) async {
    final bg = FakeBackground();
    final rig = Rig(bg: bg, api: FakeLibrary(script: [_seats()]));
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 100);
    expect(find.text('중지하기'), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    bg.alive = false; // 시스템이 서비스를 종료
    await _settle(tester, ms: 200);

    expect(rig.notifier.shown.single, contains('백그라운드 실행이 끝나'));
    expect(find.textContaining('좌석 예약 시작'), findsOneWidget); // 멈춘 상태로 돌아왔다
  });

  testWidgets('지난 예약이 중간에 멈췄다면 앱을 켤 때 안내한다 (그리고 안내는 한 번만)', (tester) async {
    SharedPreferences.setMockInitialValues({
      'autoRenew': false,
      'run_active': true,
      'run_room': '숭실스퀘어ON(2F)',
      'run_count': 3,
      'run_since': DateTime(2026, 10, 3, 1, 0).toIso8601String(),
      'run_last': DateTime(2026, 10, 3, 3, 27).toIso8601String(),
    });
    final rig = Rig();
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);

    expect(find.text('지난 예약이 중간에 멈췄어요'), findsOneWidget);
    expect(find.textContaining('03:27'.keepWords), findsOneWidget);
    expect(await RunMarker.readInterrupted(), isNull); // 표시는 지워졌다 -> 다음에 켜도 또 뜨지 않는다

    await tester.tap(find.byTooltip('닫기'));
    await tester.pump();
    expect(find.text('지난 예약이 중간에 멈췄어요'), findsNothing);
  });

  testWidgets('처음 실행하고 배터리 제한이 켜져 있으면 안내 후 시스템 허용 창을 띄운다 (한 번만)', (tester) async {
    final rig = Rig(bg: FakeBackground()..batteryOk = false);
    await _pumpApp(tester, rig);
    await _settleAnim(tester);
    expect(find.text('배터리 제한을 풀어 주세요'), findsOneWidget);
    expect(rig.bg.batteryRequests, 0); // 설명을 읽기 전에는 시스템 창을 띄우지 않는다

    await tester.tap(find.text('확인'));
    await _settleAnim(tester);
    expect(rig.bg.batteryRequests, 1);
    expect(find.text('배터리 제한을 풀었어요.'), findsOneWidget);

    // 같은 기기에서 앱을 다시 켜면 (제한이 다시 켜져 있어도) 또 묻지 않는다.
    await tester.pumpWidget(const SizedBox()); // 앱을 완전히 내렸다가 새로 띄운다 (같은 화면 상태를 재사용하지 않도록)
    final again = Rig(bg: FakeBackground()..batteryOk = false);
    await _pumpApp(tester, again);
    await _settleAnim(tester);
    expect(find.text('배터리 제한을 풀어 주세요'), findsNothing);
    expect(again.bg.batteryRequests, 0);
  });

  testWidgets('안내에서 "나중에"를 누르면 시스템 창을 띄우지 않고, 메뉴에서 다시 풀 수 있다', (tester) async {
    final rig = Rig(bg: FakeBackground()..batteryOk = false);
    await _pumpApp(tester, rig);
    await _settleAnim(tester);
    await tester.tap(find.text('나중에'));
    await _settleAnim(tester);
    expect(rig.bg.batteryRequests, 0);

    await _openMenu(tester);
    expect(find.textContaining('켜져 있으면 화면을 끈 채'.keepWords), findsOneWidget);
    await tester.tap(find.text('제한 풀기'));
    await _settleAnim(tester);
    expect(rig.bg.batteryRequests, 1);
    expect(find.text('제한 풀기'), findsNothing); // 풀렸으니 버튼이 사라진다
    expect(find.textContaining('풀려 있어요'.keepWords), findsOneWidget);
  });

  testWidgets('배터리 제한이 이미 풀려 있으면 안내를 띄우지 않는다', (tester) async {
    final rig = Rig();
    await _pumpApp(tester, rig);
    await _settleAnim(tester);
    expect(find.text('배터리 제한을 풀어 주세요'), findsNothing);
    expect(rig.bg.batteryRequests, 0);
    await _openMenu(tester);
    expect(find.textContaining('풀려 있어요'.keepWords), findsOneWidget);
    expect(find.text('제한 풀기'), findsNothing);
  });

  // ---------- 좌석 바꾸기 ----------

  MyCharge heldSeat({bool returnable = false}) => MyCharge(
        id: 900,
        seatId: 107,
        seatCode: '7',
        roomId: 53,
        roomName: '숭실스퀘어ON(2F)',
        returnable: returnable,
      );

  Future<void> startAndWait(WidgetTester tester, {int ms = 400}) async {
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: ms);
  }

  testWidgets('좌석을 갖고 있으면 시작할 때 한 번 묻고, 바꾸기를 누르면 반납한 뒤 예약한다', (tester) async {
    final api = FakeLibrary(script: [_seats(), _seats(), _seats(free: {5})], held: [heldSeat()]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);

    await startAndWait(tester, ms: 100);
    expect(find.text('7번 좌석을 반납하고 바꿀까요?'), findsOneWidget);
    expect(find.textContaining('바꾸다 실패하면 좌석을 잃을 수 있어요'.keepWords), findsOneWidget); // 이 경고는 좌석이 있을 때만 나온다
    expect(api.calls, isEmpty); // 대답하기 전에는 아무것도 건드리지 않는다

    await tester.tap(find.text('바꾸기'));
    await _settle(tester, ms: 400);

    expect(api.calls, ['cancel:900', 'reserve:105']); // 내 7번을 내놓고(확정 전이라 취소) → 5번 예약
    expect(find.text('배정 완료!'), findsWidgets);
  });

  testWidgets('"아니요"를 누르면 아무것도 하지 않고 예약도 시작하지 않는다', (tester) async {
    final api = FakeLibrary(script: [_seats(free: {5})], held: [heldSeat()]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);

    await startAndWait(tester, ms: 100);
    await tester.tap(find.text('아니요'));
    await _settle(tester, ms: 300);

    expect(api.calls, isEmpty);
    expect(find.text('중지하기'), findsNothing); // 도는 중이 아니다
    expect(rig.bg.stops, 1); // 시작해 둔 백그라운드 서비스도 정리됐다
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('좌석이 없으면 묻지 않고, "좌석을 잃을 수 있어요" 경고도 어디에도 나오지 않는다', (tester) async {
    final api = FakeLibrary(script: [_seats(), _seats(free: {5})]); // 갖고 있는 좌석 없음
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    expect(find.textContaining('잃을 수'), findsNothing); // 시작 전 화면에 없다
    await _login(tester);
    await _pickList(tester, ['5']);

    await startAndWait(tester);

    expect(find.textContaining('반납하고 바꿀까요'), findsNothing); // 물어볼 일이 없다
    expect(api.calls, ['reserve:105']); // 반납 없이 예약만
    expect(find.textContaining('잃을 수'), findsNothing);
    expect(find.text('배정 완료!'), findsWidgets);
  });

  testWidgets('선택 목록에 내 좌석이 있으면 그 사실과 바꾸는 기준을 알려 주며 묻는다', (tester) async {
    final api = FakeLibrary(script: [_seats()], held: [heldSeat()]); // 나는 7번, 선택은 5번 → 7번
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5', '7']);

    await startAndWait(tester, ms: 100);
    expect(find.textContaining('이 좌석은 선택한 목록에도 있어요'.keepWords), findsOneWidget);
    expect(find.textContaining('7번보다 먼저 고른 좌석이 나면'.keepWords), findsOneWidget);

    await tester.tap(find.text('아니요'));
    await _settle(tester, ms: 200);
  });

  testWidgets('이미 이용 중(확정)인 좌석은 "이용 중인"이라고 알리고, 허락하면 반납 요청을 보낸다', (tester) async {
    final api = FakeLibrary(script: [_seats(), _seats(free: {5})], held: [heldSeat(returnable: true)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);

    await startAndWait(tester, ms: 100);
    expect(find.textContaining('지금 이용 중인'.keepWords), findsOneWidget);
    await tester.tap(find.text('바꾸기'));
    await _settle(tester, ms: 400);

    expect(api.calls, ['return:900', 'reserve:105']);
  });

  testWidgets('바꾸다 실패해 원래 좌석도 못 되찾으면 홈페이지에서 확인하라고 알린다', (tester) async {
    final api = FakeLibrary(
      script: [_seats(free: {5})],
      held: [heldSeat()],
      reserveResult: {'success': false, 'code': 'error.x', 'message': '이미 예약됨'},
    );
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);

    await startAndWait(tester, ms: 100);
    await tester.tap(find.text('바꾸기'));
    await _settle(tester, ms: 400);

    expect(api.calls, ['cancel:900', 'reserve:105', 'reserve:107']);
    expect(find.text('좌석을 바꾸다 실패했어요'), findsWidgets);
    expect(find.textContaining('홈페이지에서 좌석을 확인해 주세요'.keepWords), findsWidgets);
  });

  // ---------- 컴퓨터(Windows/macOS)용 ----------

  testWidgets('컴퓨터용: 예약이 끝나면 앱이 보이는 중에도 시스템 알림을 띄운다 (팝업과 함께)', (tester) async {
    final api = FakeLibrary(script: [_seats(), _seats(free: {5})]);
    final rig = Rig(api: api, desktop: true);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);

    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 400);

    expect(rig.notifier.shown, hasLength(1));
    expect(rig.notifier.shown.single, contains('배정 완료'));
    expect(rig.notifier.shown.single, contains('5번'));
    expect(find.text('배정 완료!'), findsWidgets); // 창이 보이는 중이라 팝업도 뜬다
  });

  testWidgets('컴퓨터용: 예약이 중간에 멈춰도(서비스 종료) 알림으로 알린다', (tester) async {
    final bg = FakeBackground();
    final rig = Rig(bg: bg, api: FakeLibrary(script: [_seats()]), desktop: true);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 100);
    bg.alive = false; // 실행 환경이 사라졌다
    await _settle(tester, ms: 300);

    expect(rig.notifier.shown, hasLength(1));
    expect(rig.notifier.shown.single, contains('백그라운드 실행이 끝나 예약을 멈췄어요'));
  });

  testWidgets('컴퓨터용: 배터리 안내와 메뉴의 배터리 줄이 없다', (tester) async {
    final rig = Rig(bg: FakeBackground()..batteryOk = false, desktop: true); // 폰이라면 안내가 뜰 상태
    await _pumpApp(tester, rig);
    await _settleAnim(tester);
    expect(find.text('배터리 제한을 풀어 주세요'), findsNothing);
    expect(rig.bg.batteryRequests, 0);

    await _openMenu(tester);
    expect(find.text('진행 기록'), findsOneWidget); // 메뉴는 열렸는데
    expect(find.textContaining('배터리'), findsNothing);
    expect(find.text('제한 풀기'), findsNothing);
  });

  testWidgets('컴퓨터용: 화면 어디에도 폰 기준 문구가 없다 (로그인 칸, 실행 중 안내)', (tester) async {
    final rig = Rig(api: FakeLibrary(script: [_seats()]), desktop: true);
    await _pumpApp(tester, rig);
    expect(find.textContaining('폰'), findsNothing);
    expect(find.textContaining('이 컴퓨터에 안전하게 저장'), findsOneWidget);
    expect(find.textContaining('어디로도 전송되지'), findsNothing);

    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 200);
    expect(find.textContaining('폰'), findsNothing);
    expect(find.textContaining('최근 앱'), findsNothing);
    expect(find.textContaining('창을 닫으면 예약도 멈춰요'.keepWords), findsOneWidget);

    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 200);
  });

  testWidgets('컴퓨터용: 지난 예약이 중간에 멈췄다는 안내도 창 기준으로 적는다', (tester) async {
    SharedPreferences.setMockInitialValues({
      'autoRenew': false,
      'run_active': true,
      'run_room': '숭실스퀘어ON(2F)',
      'run_count': 3,
      'run_since': DateTime(2026, 10, 3, 1, 0).toIso8601String(),
      'run_last': DateTime(2026, 10, 3, 3, 27).toIso8601String(),
    });
    final rig = Rig(desktop: true);
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);
    expect(find.text('지난 예약이 중간에 멈췄어요'), findsOneWidget);
    expect(find.textContaining('창을 닫거나 앱이 종료되면'.keepWords), findsOneWidget);
    expect(find.textContaining('최근 앱'), findsNothing);
  });

  testWidgets('폰용: 배터리 안내가 뜨고, 메뉴에도 배터리 줄이 있다', (tester) async {
    final rig = Rig(bg: FakeBackground()..batteryOk = false);
    await _pumpApp(tester, rig);
    await _settleAnim(tester);
    expect(find.text('배터리 제한을 풀어 주세요'), findsOneWidget);
    await tester.tap(find.text('나중에'));
    await _settleAnim(tester);
    await _openMenu(tester);
    expect(find.text('배터리 제한'), findsOneWidget);
  });

  testWidgets('컴퓨터용: 새 버전이 있으면 다운로드 페이지를 열고, 예약이 도는 중에도 누를 수 있다', (tester) async {
    final api = FakeLibrary(script: [_seats()]); // 계속 빈자리 없음
    final rig = Rig(api: api, desktop: true, newRelease: true);
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);
    expect(find.text('새 버전 1.0.9이 나왔어요'), findsOneWidget);
    expect(find.text('업데이트'), findsNothing); // 폰용 버튼은 없다

    await tester.tap(find.text('다운로드 페이지 열기'));
    await tester.pump();
    expect(rig.openedUrls, ['https://github.com/tae-uk-k/ssu-lib-seat/releases/tag/v1.0.9']);

    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 200);
    expect(find.text('중지하기'), findsOneWidget);

    // 예약이 도는 중에도 웹 페이지는 열 수 있다 (앱을 건드리지 않으니 막을 이유가 없다).
    await tester.tap(find.text('다운로드 페이지 열기'));
    await tester.pump();
    expect(rig.openedUrls, hasLength(2));
    expect(find.textContaining('예약을 멈춘 뒤에'.keepWords), findsNothing);

    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 200);
  });

  testWidgets('폰용: 새 버전이 있어도 예약이 도는 중에는 업데이트를 막는다 (기존 동작)', (tester) async {
    final api = FakeLibrary(script: [_seats()]);
    final rig = Rig(api: api, newRelease: true);
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);
    expect(find.text('업데이트'), findsOneWidget);
    expect(find.text('다운로드 페이지 열기'), findsNothing);

    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 200);
    expect(find.textContaining('예약을 멈춘 뒤에'.keepWords), findsOneWidget);
    expect(rig.openedUrls, isEmpty);

    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 200);
  });

  testWidgets('넓은 창에서도 내용은 폭 640 안에 가운데로 모인다', (tester) async {
    final rig = Rig(desktop: true);
    await _pumpApp(tester, rig); // 시험 창 폭은 800
    final box = tester.getRect(find.byType(ListView));
    expect(box.width, lessThanOrEqualTo(640));
    expect(box.center.dx, closeTo(400, 1)); // 가운데
  });

  testWidgets('저장된 오류 기록이 있으면 메뉴에 보이고 지울 수 있다', (tester) async {
    await CrashLog.record(StateError('시험용 오류'), null);
    final rig = Rig();
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);

    await _openMenu(tester);
    expect(find.text('오류 기록 1건'), findsOneWidget);
    await tester.tap(find.text('오류 기록 1건'));
    await _settleAnim(tester);
    expect(find.textContaining('시험용 오류'), findsOneWidget);
    await tester.tap(find.text('지우기'));
    await _settleAnim(tester);
    await _openMenu(tester);
    expect(find.text('오류 기록 1건'), findsNothing);
    expect(await CrashLog.read(), isEmpty);
  });

  // ---------- 메뉴와 정리된 화면 ----------

  testWidgets('메인 화면에는 설명 글과 설정이 없고, 메뉴에 모여 있다', (tester) async {
    SharedPreferences.setMockInitialValues({}); // 자동 연장 기본값(켜짐)
    final rig = Rig(api: FakeLibrary(script: [_seats()]), withMap: true);
    await _pumpApp(tester, rig);
    await _login(tester);
    // 지운 것들
    for (final gone in [
      '지금 빈 좌석만', '고급 설정', '선택한 좌석 (우선순위 순)', '노란 숫자는 우선순위', '도면을 누르면 크게 열려요', '사용 중인 좌석도 고를 수 있',
      '아래 순서대로 따라 해 보세요', '진행 기록', '전체 선택', '모두 해제', '번호로 한 번에 선택', '목록으로 보기', '도면으로 보기', '내가 고른 좌석',
    ]) {
      expect(find.textContaining(gone), findsNothing, reason: gone);
    }
    expect(find.text('자동 연장'), findsNothing); // 스위치는 메뉴에 있다 (시작 버튼 글자 "자동 연장만 시작"과는 다르다)
    // 남은 것들: 도면 미리보기와 크게 여는 버튼, 시작 버튼
    expect(find.byType(SeatMapPreview), findsOneWidget);
    expect(find.text('도면에서 좌석 고르기'), findsOneWidget);
    expect(find.text('자동 연장만 시작'), findsOneWidget);

    await _openMenu(tester);
    for (final item in ['내 좌석', '진행 기록', '확인 간격', '업데이트 확인', '배터리 제한']) {
      expect(find.text(item), findsOneWidget, reason: item);
    }
    expect(find.textContaining('버전 1.0.1'), findsWidgets);
  });

  testWidgets('도면을 크게 열면 범례와 모두 해제가 있고, 사용 설명 글은 없다', (tester) async {
    final rig = Rig(api: FakeLibrary(script: [_seats()]), withMap: true);
    await _pumpApp(tester, rig);
    await _login(tester);
    await tester.tap(find.text('도면에서 좌석 고르기'));
    await _settleAnim(tester);

    expect(find.byType(SeatMapPage), findsOneWidget);
    expect(find.text('내가 고른 좌석'), findsOneWidget); // 구역 색 범례는 크게 연 화면에만
    for (final gone in ['확대/축소', '한 손가락', '이용 종료까지 남은 시간', '1:40']) {
      expect(find.textContaining(gone), findsNothing, reason: gone);
    }
    final clear = find.widgetWithText(TextButton, '모두 해제');
    expect(clear, findsOneWidget);
    expect(tester.widget<TextButton>(clear).onPressed, isNull); // 고른 좌석이 없으면 누를 수 없다

    // 보이는 좌석 하나를 눌러 고른다
    final viewer = tester.getRect(find.byType(InteractiveViewer)).deflate(30);
    String? hit;
    for (var i = 1; i <= 12 && hit == null; i++) {
      final f = find.text('$i');
      if (f.evaluate().length == 1 && viewer.contains(tester.getCenter(f))) {
        hit = '$i';
        await tester.tapAt(tester.getCenter(f));
        await tester.pump(const Duration(milliseconds: 350));
      }
    }
    expect(hit, isNotNull);
    expect(find.text('1개 선택'), findsOneWidget);
    expect(tester.widget<TextButton>(clear).onPressed, isNotNull);

    // 우선순위에서 좌석을 찾으면 가운데로 이동한다. 선택은 그대로다.
    await tester.tap(find.byTooltip('$hit번 위치 보기'));
    await tester.pump();
    final center = tester.getCenter(find.byType(InteractiveViewer));
    final labels = find.descendant(of: find.byType(SeatCanvas), matching: find.text(hit!));
    expect((tester.getCenter(labels.first) - center).distance, lessThan(18));
    expect(find.text('1개 선택'), findsOneWidget);

    await tester.tap(clear);
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('0개 선택'), findsOneWidget);
    expect((await SharedPreferences.getInstance()).getStringList('sel_53'), isEmpty);

    await tester.tap(find.text('완료'));
    await _settleAnim(tester);
    expect(find.text('숭실스퀘어ON(2F) · 0개 선택됨'), findsOneWidget); // 메인의 좌석 단계에도 반영
  });

  testWidgets('예약이 도는 동안에는 도면을 크게 열어도 모두 해제가 없다', (tester) async {
    SharedPreferences.setMockInitialValues({'autoRenew': false, 'sel_53': ['5']}); // 5번을 골라 둔 상태
    final rig = Rig(api: FakeLibrary(script: [_seats()]), withMap: true);
    await _pumpApp(tester, rig);
    await _login(tester);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 200);

    await tester.tap(find.text('도면 크게 보기'));
    await _settle(tester, ms: 600);
    expect(find.byType(SeatMapPage), findsOneWidget);
    expect(find.text('모두 해제'), findsNothing);
    await tester.tap(find.text('완료'));
    await _settle(tester, ms: 400);
    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 200);
  });

  testWidgets('도면이 없는 열람실에서는 번호 카드로 고르고, 거기에 모두 해제가 있다', (tester) async {
    final rig = Rig(api: FakeLibrary(script: [_seats()])); // withMap: false
    await _pumpApp(tester, rig);
    await _login(tester);
    expect(find.byType(SeatMapPreview), findsNothing);
    expect(find.text('도면에서 좌석 고르기'), findsNothing);
    await _pickList(tester, ['5', '8']);
    expect(find.textContaining('2개 선택됨'), findsOneWidget);
    await tester.tap(find.text('모두 해제'));
    await tester.pump();
    expect(find.textContaining('0개 선택됨'), findsOneWidget);
    for (final gone in ['전체 선택', '번호로 한 번에 선택', '목록으로 보기']) {
      expect(find.textContaining(gone), findsNothing, reason: gone);
    }
  });

  testWidgets('좌석을 고르고 시작하면 메뉴의 진행 기록에 쌓인다', (tester) async {
    final rig = Rig(api: FakeLibrary(script: [_seats()]));
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 200);

    await tester.tap(find.byTooltip('메뉴'));
    await _settle(tester, ms: 400); // 예약이 도는 중이라 pumpAndSettle 은 쓰지 않는다
    await tester.tap(find.text('진행 기록'));
    await _settle(tester, ms: 800);
    expect(find.textContaining('감시 시작'), findsOneWidget);
    await tester.pageBack();
    await _settle(tester, ms: 400);
    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 200);
  });

  testWidgets('메뉴에서 확인 간격을 바꾸면 저장된다 (잘못 입력하면 그대로)', (tester) async {
    final rig = Rig();
    await _pumpApp(tester, rig);
    await _openMenu(tester);
    expect(find.text('1.5초'), findsOneWidget);

    await tester.tap(find.text('확인 간격'));
    await _settleAnim(tester);
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), '3');
    await tester.tap(find.widgetWithText(TextButton, '확인'));
    await _settleAnim(tester);
    expect((await SharedPreferences.getInstance()).getString('interval'), '3');
    await _openMenu(tester);
    expect(find.text('3초'), findsOneWidget);

    await tester.tap(find.text('확인 간격'));
    await _settleAnim(tester);
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'abc');
    await tester.tap(find.widgetWithText(TextButton, '확인'));
    await _settleAnim(tester);
    expect((await SharedPreferences.getInstance()).getString('interval'), '3'); // 그대로
    await _openMenu(tester);
    expect(find.text('3초'), findsOneWidget);
  });

  testWidgets('예약이 도는 동안에는 확인 간격을 바꿀 수 없다고 알려 준다', (tester) async {
    final rig = Rig(api: FakeLibrary(script: [_seats()]));
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 200);
    await tester.tap(find.byTooltip('메뉴'));
    await _settle(tester, ms: 400);
    await tester.tap(find.text('확인 간격'));
    await _settle(tester, ms: 400);
    expect(find.textContaining('예약이 도는 동안에는 바꿀 수 없어요'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 200);
  });

  testWidgets('앱을 켤 때 업데이트 확인은 최근에 "새 버전 없음"이었다면 건너뛴다 (직접 누르면 항상 확인)', (tester) async {
    SharedPreferences.setMockInitialValues({
      'autoRenew': false,
      'updateCheckedAt': DateTime.now().subtract(const Duration(hours: 1)).millisecondsSinceEpoch,
    });
    final rig = Rig(newRelease: true); // 서버에는 새 버전이 있지만
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);
    expect(find.text('새 버전 1.0.9이 나왔어요'), findsNothing); // 켤 때는 묻지 않았다

    await _openMenu(tester);
    await tester.tap(find.text('업데이트 확인'));
    await _settle(tester, ms: 200);
    expect(find.text('새 버전 1.0.9이 나왔어요'), findsOneWidget); // 직접 누르면 확인한다
  });

  testWidgets('새 버전이 있다고 나온 동안에는 켤 때마다 확인해서 안내를 보여 준다', (tester) async {
    SharedPreferences.setMockInitialValues({'autoRenew': false}); // 확인 기록 없음
    final rig = Rig(newRelease: true);
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);
    expect(find.text('새 버전 1.0.9이 나왔어요'), findsOneWidget);
    expect((await SharedPreferences.getInstance()).getInt('updateCheckedAt'), isNull); // 새 버전이 있으니 기록하지 않는다
  });

  testWidgets('도면 오류 시 번호 목록으로 좌석 선택을 계속한다', (tester) async {
    final rig = Rig(withMap: true)..layoutFails = true;
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);
    expect(find.textContaining('1개 선택됨'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final failure in ['세션 만료', '연결 오류', '빈 응답']) {
    testWidgets('좌석 조회 복구: $failure 뒤 한 번만 재로그인하고 기존 순위를 보존한다', (tester) async {
      SharedPreferences.setMockInitialValues({'sel_53': ['5', '7']});
      final rig = Rig();
      final api = rig.api;
      api.onSeats = (_) async {
        if (api.seatCalls > 1) return _seats();
        if (failure == '빈 응답') return [];
        if (failure == '세션 만료') throw SessionException('로그인 필요');
        throw DioException.connectionError(requestOptions: RequestOptions(), reason: 'offline');
      };
      await _pumpApp(tester, rig);
      await _login(tester);
      expect(api.logins, 2);
      expect(api.seatCalls, 2);
      expect(find.textContaining('2개 선택됨'), findsOneWidget);
      expect(api.calls, isEmpty);
    });
  }

  testWidgets('좌석 조회 복구: 새로고침이 두 번 비어도 기존 좌석과 순위는 남긴다', (tester) async {
    final rig = Rig(api: FakeLibrary(script: [_seats(), [], []]));
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.byTooltip('좌석 새로고침'));
    await _settle(tester);
    expect(rig.api.logins, 2);
    expect(rig.api.seatCalls, 3);
    expect(find.textContaining('1개 선택됨'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);
  });

  testWidgets('좌석 조회 복구: 재로그인 거절은 자동 로그인을 차단하고 멈춘다', (tester) async {
    final rig = Rig(api: FakeLibrary(script: [[]]));
    rig.api.onLogin = () async {
      if (rig.api.logins > 1) throw LoginException('계정 확인');
    };
    await _pumpApp(tester, rig);
    await _login(tester);
    await _settle(tester, ms: 500);
    expect(rig.api.logins, 2);
    expect(rig.api.seatCalls, 1);
    expect(rig.store.data['autoLoginBlocked'], '1');
    expect(find.widgetWithText(TextField, '비밀번호'), findsOneWidget);
  });

  testWidgets('좌석 조회 복구: 계정 변경 후 뒤늦게 실패한 조회는 재로그인하지 않는다', (tester) async {
    final rig = Rig();
    await _pumpApp(tester, rig);
    await _login(tester);
    final lateSeats = Completer<List<Seat>>();
    rig.api.onSeats = (_) => lateSeats.future;
    await tester.tap(find.byTooltip('좌석 새로고침'));
    await _settle(tester);
    await tester.tap(find.text('변경'));
    await _settle(tester);
    lateSeats.completeError(SessionException('만료'));
    await _settle(tester);
    expect(rig.api.logins, 1);
    expect(find.textContaining('다시 로그인해 보세요'), findsNothing);
  });

  // ---------- 자동 로그인 ----------

  /// 저장된 계정이 있는 상태로 앱을 켠다.
  Future<Rig> launchWithSaved(WidgetTester tester, {FakeLibrary? api, bool savePw = true}) async {
    final rig = Rig(api: api ?? FakeLibrary(script: [_seats()]));
    rig.store.data['id'] = '20240001';
    if (savePw) rig.store.data['pw'] = 'pw1234';
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 200);
    return rig;
  }

  testWidgets('저장된 계정이 있으면 앱을 켤 때 한 번 자동으로 로그인하고 좌석을 불러온다', (tester) async {
    final rig = await launchWithSaved(tester);
    expect(rig.api.logins, 1);
    expect(rig.api.seatCalls, 1); // 로그인 직후 좌석 목록까지
    expect(find.textContaining('20240001 님으로 로그인됨'), findsOneWidget);
    expect(find.widgetWithText(TextField, '비밀번호'), findsNothing); // 입력칸 대신 로그인된 모습
    expect(find.textContaining('자동 로그인하지 않았어요'), findsNothing);
  });

  testWidgets('저장된 계정이 없거나 비밀번호를 저장하지 않았으면 자동 로그인하지 않는다', (tester) async {
    final none = Rig(api: FakeLibrary());
    await _pumpApp(tester, none);
    await _settle(tester, ms: 200);
    expect(none.api.logins, 0);

    await tester.pumpWidget(const SizedBox());
    final noPw = await launchWithSaved(tester, savePw: false); // 학번만 저장됨
    expect(noPw.api.logins, 0);
    expect(find.widgetWithText(TextField, '비밀번호'), findsOneWidget);
  });

  testWidgets('저장된 계정이 거절되면 안내하고, 다음에 켤 때는 다시 시도하지 않는다 (계정 잠김 방지)', (tester) async {
    final rig = await launchWithSaved(tester, api: FakeLibrary(loginError: LoginException('틀림')));
    expect(rig.api.logins, 1);
    expect(find.textContaining('자동 로그인하지 않았어요'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing); // 켜자마자 팝업으로 가로막지 않는다
    expect(find.widgetWithText(TextField, '비밀번호'), findsOneWidget); // 직접 고칠 수 있게 입력칸이 보인다
    expect(rig.store.data['autoLoginBlocked'], '1');

    // 앱을 다시 켜도 (같은 저장소) 로그인을 시도하지 않는다.
    await tester.pumpWidget(const SizedBox());
    final again = Rig(api: FakeLibrary(loginError: LoginException('틀림')));
    again.store.data.addAll(rig.store.data);
    await _pumpApp(tester, again);
    await _settle(tester, ms: 200);
    expect(again.api.logins, 0);
    expect(find.textContaining('자동 로그인하지 않았어요'), findsNothing);
  });

  testWidgets('서버나 인터넷 문제로 자동 로그인이 안 돼도 조용히 넘어가고, 다음에 다시 시도한다', (tester) async {
    final rig = await launchWithSaved(tester, api: FakeLibrary(loginError: ApiException('서버 오류 (HTTP 503)')));
    expect(rig.api.logins, 1);
    expect(find.byType(SnackBar), findsNothing); // 안내 없음
    expect(find.widgetWithText(TextField, '비밀번호'), findsOneWidget);
    expect(rig.store.data.containsKey('autoLoginBlocked'), isFalse); // 계정이 틀린 게 아니니 막지 않는다

    await tester.pumpWidget(const SizedBox());
    final again = Rig(api: FakeLibrary(script: [_seats()]));
    again.store.data.addAll(rig.store.data);
    await _pumpApp(tester, again);
    await _settle(tester, ms: 200);
    expect(again.api.logins, 1); // 다시 시도해서
    expect(find.textContaining('20240001 님으로 로그인됨'), findsOneWidget);
  });

  testWidgets('자동 로그인이 막힌 뒤 직접 로그인에 성공하면 자동 로그인이 다시 허용된다', (tester) async {
    final rig = Rig(api: FakeLibrary(script: [_seats()]));
    rig.store.data['id'] = '20240001';
    rig.store.data['pw'] = 'pw1234';
    rig.store.data['autoLoginBlocked'] = '1';
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 200);
    expect(rig.api.logins, 0); // 막혀 있어서 시도하지 않았다

    await _login(tester); // 직접 로그인 (성공)
    expect(rig.api.logins, 1);
    expect(rig.store.data.containsKey('autoLoginBlocked'), isFalse);
  });

  // ---------- 자동 연장 ----------

  MyCharge mine({int id = 900, int remaining = 20, String code = '5', bool? renewable = true, List<String> methods = const [], bool inUse = true}) => MyCharge(
        id: id,
        seatId: 105,
        seatCode: code,
        roomId: 53,
        roomName: '숭실스퀘어ON(2F)',
        returnable: inUse,
        remainingMinutes: remaining,
        renewable: renewable,
        arrivalMethods: methods,
      );

  testWidgets('자동 연장은 기본으로 켜져 있고, 끄면 저장되고 시작 버튼 글자가 바뀐다', (tester) async {
    SharedPreferences.setMockInitialValues({}); // 저장된 값 없음 = 기본값
    final rig = Rig();
    await _pumpApp(tester, rig);
    expect(find.byType(Switch), findsNothing); // 메인에는 스위치가 없다
    expect(find.text('자동 연장 켜짐 · 시작하면 함께 동작해요'), findsOneWidget); // 대신 켜져 있다는 표시가 있다
    expect(find.text('자동 연장만 시작'), findsOneWidget); // 좌석을 안 골랐고 자동 연장이 켜져 있으면
    await _openMenu(tester);
    expect(find.text('자동 연장 켜짐'), findsOneWidget); // 메뉴의 "내 좌석" 아래에도
    await tester.tap(find.text('내 좌석'));
    await _settleAnim(tester);
    final sw = find.byType(Switch);
    expect(tester.widget<Switch>(sw).value, isTrue);

    await tester.tap(sw);
    await _settleAnim(tester);
    expect(tester.widget<Switch>(sw).value, isFalse);
    expect(find.text('꺼져 있어요'), findsOneWidget);
    expect((await SharedPreferences.getInstance()).getBool('autoRenew'), isFalse);

    await tester.pageBack(); // 메인으로 돌아오면 표시와 버튼 글자도 바뀌어 있다
    await _settleAnim(tester);
    expect(find.text('예약 시작'), findsWidgets);
    expect(find.text('자동 연장 꺼짐'), findsOneWidget);
  });

  testWidgets('연장만 지켜보는 중에 내 좌석 화면에서 스위치를 끄면 실행이 끝난다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 100)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await tester.tap(find.text('자동 연장만 시작'));
    await _settle(tester, ms: 200);
    await _openMySeat(tester, running: true);
    // 실행 중에도 스위치를 바꿀 수 있다 (바로 적용된다)
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNotNull);
    expect(find.text('동작 중'), findsOneWidget);
    await tester.tap(find.byType(Switch)); // 끈다
    await _settle(tester, ms: 400);
    expect(rig.bg.stops, 1); // 연장만 지켜보던 실행이었으니 실행이 끝난다
    expect(find.text('꺼져 있어요'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
  });

  testWidgets('좌석을 안 골랐고 자동 연장도 껐으면 시작할 수 없다', (tester) async {
    final rig = Rig(); // autoRenew: false
    await _pumpApp(tester, rig);
    await _login(tester);
    await tester.tap(find.text('예약 시작').last);
    await _settle(tester, ms: 100);
    expect(find.textContaining('예약할 좌석을 하나 이상 선택해 주세요'), findsOneWidget);
    expect(rig.bg.starts, 0);
  });

  testWidgets('자동 연장만 시작: 남은 시간이 30분 이하인 내 좌석을 연장하고 계속 지켜본다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 20, methods: ['GATE'])]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);

    await tester.tap(find.text('자동 연장만 시작'));
    await _settle(tester, ms: 300);

    expect(api.calls, ['arrival:GATE', 'renew:900']); // 도서관 안 확인 → 연장, 서버 값이 바로 안 바뀌어도 한 번만
    expect(rig.bg.starts, 1);
    expect(find.text('자동 연장 중지'), findsOneWidget); // 계속 지켜본다
    expect(find.text('자동 연장을 지켜보는 중이에요'), findsOneWidget);
    expect(find.textContaining('이번 실행에서 1번 연장했어요'), findsOneWidget);
    expect(find.textContaining('5번 좌석을 연장했어요'), findsOneWidget); // 앱이 보이는 중이라 알림 대신 안내

    await tester.tap(find.text('자동 연장 중지'));
    await _settle(tester, ms: 200);
    expect(find.text('자동 연장만 시작'), findsOneWidget);
    expect(rig.bg.stops, 1);
    expect(await RunMarker.readInterrupted(), isNull);
  });

  testWidgets('연장이 실패하면 안내하고 다시 시도하다가, 되면 성공으로 알린다 (백그라운드면 시스템 알림)', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 20)])
      ..renewResult = {'success': false, 'code': 'error.outside', 'message': '도서관 밖입니다'};
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive); // 폰이 백그라운드에 있다
    await tester.tap(find.text('자동 연장만 시작'));
    await _settle(tester, ms: 300);

    expect(api.calls.where((c) => c == 'renew:900').length, greaterThanOrEqualTo(2)); // 계속 다시 시도한다
    expect(find.textContaining('연장에 실패했어요'.keepWords), findsOneWidget);
    expect(find.textContaining('도서관 밖입니다'.keepWords), findsWidgets);
    final failures = rig.notifier.shown.where((n) => n.startsWith('연장하지 못했어요')).toList();
    expect(failures, hasLength(1), reason: '실패가 이어져도 알림은 처음 한 번만');
    expect(failures.single, contains('도서관 밖입니다'));

    api.renewResult = const {'success': true}; // 도서관에 들어왔다
    await _settle(tester, ms: 300);
    expect(find.textContaining('연장에 실패했어요'.keepWords), findsNothing);
    expect(rig.notifier.shown.last, startsWith('연장했어요'));

    await tester.tap(find.text('자동 연장 중지'));
    await _settle(tester, ms: 200);
  });

  testWidgets('연장할 좌석이 없으면 알려 주고 끝낸다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(); // 갖고 있는 좌석 없음
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await tester.tap(find.text('자동 연장만 시작'));
    await _settle(tester, ms: 300);
    expect(find.text('연장할 좌석이 없어요'), findsWidgets);
    expect(find.text('자동 연장만 시작'), findsOneWidget); // 끝나서 다시 시작할 수 있다
    expect(rig.bg.stops, 1);
    expect(api.calls, isEmpty);
  });

  testWidgets('이미 가장 원하는 좌석이 있으면 예약은 마치고 자동 연장만 이어 간다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(script: [_seats()], held: [mine(remaining: 100)]); // 5번을 이미 갖고 있고 아직 시간이 많다
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 300);

    expect(find.text('이미 가장 원하는 좌석이에요'), findsWidgets); // 팝업
    expect(find.textContaining('자동 연장만 계속해요'.keepWords), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '확인'));
    await _settleAnimRunning(tester);
    expect(find.text('자동 연장 중지'), findsOneWidget); // 끝나지 않고 연장을 지켜본다
    expect(find.text('5번 좌석을 이미 갖고 있어요'), findsNWidgets(2)); // 실행 배너와 4단계 카드. "빈 좌석을 찾는 중"이 아니라 이미 갖고 있다고 보인다
    expect(find.text('빈 좌석을 찾는 중이에요'), findsNothing);
    expect(find.textContaining('이용 종료까지 1시간 40분'.keepWords), findsOneWidget);
    expect(api.calls, isEmpty); // 아직 때가 아니라 연장하지 않았다
    expect(rig.bg.stops, 0);

    await tester.tap(find.text('자동 연장 중지'));
    await _settle(tester, ms: 200);
    expect(rig.bg.stops, 1);
  });

  testWidgets('좌석 바꾸기를 "아니요" 해도 갖고 있는 좌석의 자동 연장은 이어 간다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(script: [_seats()], held: [mine(remaining: 20, code: '5')]); // 8번을 노리는데 5번을 갖고 있다
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['8']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 200);
    expect(find.text('5번 좌석을 반납하고 바꿀까요?'), findsOneWidget); // 바꿀지 묻는다
    await tester.tap(find.text('아니요'));
    await _settle(tester, ms: 400);

    expect(find.text('자동 연장 중지'), findsOneWidget); // 끝나지 않고
    expect(find.text('자동 연장을 지켜보는 중이에요'), findsOneWidget); // 연장을 이어 간다
    expect(api.calls, contains('renew:900')); // 남은 시간이 20분이라 연장했다
    expect(api.calls.where((c) => c.startsWith('cancel') || c.startsWith('return')), isEmpty); // 좌석은 건드리지 않았다
    expect(rig.bg.stops, 0);

    await tester.tap(find.text('자동 연장 중지'));
    await _settle(tester, ms: 200);
    expect(rig.bg.stops, 1);
  });

  testWidgets('좌석 바꾸기를 "아니요" 하고 자동 연장도 꺼 두면 예전처럼 멈춘다', (tester) async {
    final api = FakeLibrary(script: [_seats()], held: [mine(remaining: 20, code: '5')]);
    final rig = Rig(api: api); // autoRenew: false
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['8']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 200);
    await tester.tap(find.text('아니요'));
    await _settle(tester, ms: 300);
    expect(find.text('중지하기'), findsNothing);
    expect(rig.bg.stops, 1);
    expect(api.calls, isEmpty);
  });

  // ---------- Windows 앱 안 업데이트 ----------

  testWidgets('Windows: 스스로 업데이트할 수 있으면 폰처럼 "업데이트" 버튼이 나오고, 누르면 바꾸고 앱을 끝낸다', (tester) async {
    final inst = FakeInstaller();
    final rig = Rig(desktop: true, newRelease: true, installer: inst);
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);
    expect(find.text('새 버전 1.0.9이 나왔어요'), findsOneWidget);
    expect(find.text('업데이트'), findsOneWidget);
    expect(find.text('다운로드 페이지 열기'), findsNothing); // 페이지를 여는 방식이 아니다

    await tester.tap(find.text('업데이트'));
    await _settle(tester, ms: 200);
    expect(inst.installed, ['1.0.9 from 1.0.1']);
    expect(rig.quits, 1); // 도우미가 파일을 바꾸도록 앱을 끝낸다
    expect(rig.openedUrls, isEmpty);
    await _openLog(tester);
    expect(find.textContaining('새 버전 1.0.9 을 내려받아요'), findsOneWidget);
    expect(find.textContaining('앱 안에서 바로 업데이트할 수 있어요'), findsOneWidget);
    expect(find.textContaining('앱을 종료해요'), findsOneWidget);
  });

  testWidgets('Windows: 예약이 도는 중에는 업데이트할 수 없다고 막는다 (앱이 끝나면 예약도 멈추니까)', (tester) async {
    final inst = FakeInstaller();
    final rig = Rig(api: FakeLibrary(script: [_seats()]), desktop: true, newRelease: true, installer: inst);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 300);
    expect(find.textContaining('예약을 멈춘 뒤에 업데이트할 수 있어요'.keepWords), findsOneWidget);
    // FilledButton.icon 은 내부적으로 FilledButton 의 하위 종류라서 하위 종류까지 찾는다.
    final button = find.ancestor(of: find.text('업데이트'), matching: find.bySubtype<FilledButton>());
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    expect(inst.installed, isEmpty);
    expect(rig.quits, 0);
    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 200);
  });

  testWidgets('Windows: 앱 폴더에 쓸 수 없는 등 스스로 못 바꾸면 지금처럼 다운로드 페이지를 연다', (tester) async {
    final inst = FakeInstaller()..can = false;
    final rig = Rig(desktop: true, newRelease: true, installer: inst);
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);
    expect(find.text('다운로드 페이지 열기'), findsOneWidget);
    expect(find.text('업데이트'), findsNothing);
    await tester.tap(find.text('다운로드 페이지 열기'));
    await _settle(tester, ms: 100);
    expect(rig.openedUrls, ['https://github.com/tae-uk-k/ssu-lib-seat/releases/tag/v1.0.9']);
    expect(inst.installed, isEmpty);
  });

  testWidgets('Windows: 스스로 바꾸다 실패하면 알리고, 앱을 끝내지 않고, 다운로드 페이지를 여는 방식으로 돌아간다', (tester) async {
    final inst = FakeInstaller()..failure = UpdateException('내려받은 파일이 올바르지 않아요. 다시 시도해 주세요.');
    final rig = Rig(desktop: true, newRelease: true, installer: inst);
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);
    await tester.tap(find.text('업데이트'));
    await _settle(tester, ms: 200);
    expect(find.textContaining('내려받은 파일이 올바르지 않아요'), findsWidgets);
    expect(find.textContaining('다운로드 페이지에서 직접 받아 주세요'), findsOneWidget);
    expect(rig.quits, 0);
    expect(find.text('다운로드 페이지 열기'), findsOneWidget); // 이제 페이지를 여는 버튼
    expect(find.text('업데이트'), findsNothing);
  });

  testWidgets('맥(설치 도우미 없음)은 예전처럼 다운로드 페이지를 연다', (tester) async {
    final rig = Rig(desktop: true, newRelease: true); // installer 없음
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);
    expect(find.text('다운로드 페이지 열기'), findsOneWidget);
    expect(find.text('업데이트'), findsNothing);
  });

  testWidgets('폰은 설치 도우미가 있어도(있을 리 없지만) 컴퓨터용 방식을 쓰지 않는다', (tester) async {
    final inst = FakeInstaller();
    final rig = Rig(newRelease: true, installer: inst); // desktop: false
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);
    expect(find.text('업데이트'), findsOneWidget);
    expect(inst.installed, isEmpty);
    expect(rig.quits, 0);
  });

  // ---------- 내 좌석 화면 ----------

  testWidgets('내 좌석: 갖고 있는 좌석과 남은 시간, 종료 예정, 이용 상태가 보인다', (tester) async {
    final api = FakeLibrary(held: [mine(remaining: 100)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);

    expect(find.text('숭실스퀘어ON(2F) · 5번'), findsOneWidget);
    expect(find.text('이용 중'), findsOneWidget);
    expect(find.text('1시간 40분'), findsOneWidget);
    expect(find.text('종료 예정'), findsOneWidget);
    expect(find.text('확인한 시각'), findsOneWidget);
    expect(find.text('꺼져 있어요'), findsOneWidget); // 시험 기본값은 자동 연장 꺼짐
    expect(api.heldCalls, 2, reason: '좌석 목록을 불러올 때 한 번(도면에 내 좌석 색을 보이려고), 이 화면을 열 때 한 번');
  });

  testWidgets('내 좌석: 이용 시작 전 좌석은 그렇게 표시하고 연장할 수 없다고 알려 준다', (tester) async {
    final charge = MyCharge(
        id: 901, seatId: 108, seatCode: '8', roomId: 53, roomName: '숭실스퀘어ON(2F)', returnable: false, remainingMinutes: 20, renewable: false);
    final rig = Rig(api: FakeLibrary(held: [charge]));
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    expect(find.text('이용 시작 전'), findsOneWidget);
    expect(find.textContaining('이용을 시작하면 연장할 수 있어요'.keepWords), findsOneWidget);
  });

  testWidgets('내 좌석: 좌석이 없으면 없다고 알려 준다', (tester) async {
    final rig = Rig(api: FakeLibrary());
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    expect(find.text('지금 갖고 있는 좌석이 없어요.'), findsOneWidget);
  });

  testWidgets('내 좌석: 좌석이 없어도 "도서관 안 확인"으로 서버에 물어 결과를 보여 주고 기록에 남긴다 (예약·연장은 건드리지 않는다)', (tester) async {
    final api = FakeLibrary()
      ..arrivalResult = const ArrivalCheck(accepted: true, confirmed: false, code: 'success.confirmed');
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    expect(find.text('지금 갖고 있는 좌석이 없어요.'), findsOneWidget);
    expect(api.arrivalRooms, isEmpty, reason: '버튼을 누르기 전에는 묻지 않는다');

    await tester.tap(find.text('지금 확인'));
    await _settleAnim(tester);
    expect(api.arrivalRooms, [53]); // 좌석이 없으니 고른 열람실
    expect(find.text('도서관 안에서는 확인되지 않았어요'.keepWords), findsOneWidget);
    expect(api.calls, ['arrivalCheck:GATE']); // 예약·연장·반납 요청은 없다
    expect(rig.logStore.lines.any((l) => l.contains('도서관 안 확인(53번 열람실): 확인되지 않음 [success.confirmed]')), isTrue);

    api.arrivalResult = const ArrivalCheck(accepted: true, confirmed: true, code: 'success.confirmed');
    await tester.tap(find.text('지금 확인'));
    await _settleAnim(tester);
    expect(find.text('도서관 안에 있는 것으로 확인됐어요'.keepWords), findsOneWidget);
    expect(rig.logStore.lines.any((l) => l.contains('안에 있는 것으로 확인됨')), isTrue);
  });

  testWidgets('내 좌석: 도서관 안 확인은 갖고 있는 좌석의 열람실로 묻고, 로그인이 풀렸으면 다시 로그인해서 한 번 더 묻는다', (tester) async {
    final api = FakeLibrary(held: [mine(remaining: 100)])
      ..arrivalResult = const ArrivalCheck(accepted: true, confirmed: true);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    expect(api.logins, 1);

    api.arrivalFailureOnce = SessionException('로그인이 필요합니다');
    await tester.tap(find.text('지금 확인'));
    await _settleAnim(tester);
    expect(api.logins, 2);
    expect(api.arrivalRooms, [53, 53]); // 실패한 요청과 다시 로그인한 뒤의 요청
    expect(find.text('도서관 안에 있는 것으로 확인됐어요'.keepWords), findsOneWidget);
  });

  testWidgets('내 좌석: 도서관 안 확인이 연결 오류로 실패하면 안내하고 기록에 남긴다', (tester) async {
    final api = FakeLibrary()..arrivalFailure = ApiException('서버 오류 (HTTP 503)');
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    await tester.tap(find.text('지금 확인'));
    await _settleAnim(tester);
    expect(find.text('확인하지 못했어요. 잠시 뒤 다시 시도해 주세요.'.keepWords), findsOneWidget);
    expect(rig.logStore.lines.any((l) => l.contains('도서관 안 확인 실패')), isTrue);
  });

  testWidgets('내 좌석 조회 복구: 일시 오류 때 한 번 재로그인하지만 정상 빈 목록은 재시도하지 않는다', (tester) async {
    final rig = Rig();
    await _pumpApp(tester, rig);
    await _login(tester);
    rig.api.heldFailureOnce = ApiException('503');
    await _openMySeat(tester);
    expect(rig.api.logins, 2);
    expect(rig.api.heldCalls, 3);
    expect(find.text('지금 갖고 있는 좌석이 없어요.'), findsOneWidget);
  });

  testWidgets('내 좌석: 조회가 실패하면 안내하고 다시 시도할 수 있다', (tester) async {
    final api = FakeLibrary(held: [mine(remaining: 100)])..heldFailure = ApiException('서버 오류 (HTTP 503)');
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    expect(find.text('내 좌석을 불러오지 못했어요. 잠시 뒤 다시 시도해 주세요.'), findsOneWidget);

    api.heldFailure = null;
    await tester.tap(find.text('다시 시도'));
    await _settleAnim(tester);
    expect(find.text('숭실스퀘어ON(2F) · 5번'), findsOneWidget);
  });

  testWidgets('내 좌석: 로그인이 안 돼 있으면 로그인 버튼이 있고, 누르면 로그인해서 좌석을 보여 준다', (tester) async {
    final api = FakeLibrary(held: [mine(remaining: 100)]);
    final rig = Rig(api: api);
    rig.store.data['id'] = '20240001';
    rig.store.data['pw'] = 'pw1234';
    rig.store.data['autoLoginBlocked'] = '1'; // 켜자마자 자동 로그인하지 않게
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);
    await _openMySeat(tester);
    expect(find.text('로그인하면 내 좌석을 볼 수 있어요.'), findsOneWidget);

    // 메인 화면에도 로그인 버튼이 있으니, 내 좌석 화면 안의 것만 누른다.
    await tester.tap(find.descendant(of: find.byType(MySeatPage), matching: find.widgetWithText(FilledButton, '로그인')));
    await _settleAnim(tester);
    expect(api.logins, 1);
    expect(find.text('숭실스퀘어ON(2F) · 5번'), findsOneWidget);
  });

  testWidgets('내 좌석: 로그인이 풀려 있으면 저장된 계정으로 한 번 다시 로그인해서 읽어 온다', (tester) async {
    final api = FakeLibrary(held: [mine(remaining: 100)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    expect(api.logins, 1);
    api.heldFailureOnce = SessionException('로그인이 필요합니다'); // 다음 조회가 "로그인 필요"로 거절된다
    await _openMySeat(tester);
    expect(api.logins, 2); // 다시 로그인했고
    expect(find.text('숭실스퀘어ON(2F) · 5번'), findsOneWidget); // 이어서 읽어 왔다
  });

  testWidgets('내 좌석: 켜 두었지만 시작하지 않았으면 그렇게 말하고, 자동 연장만 시작을 누르면 지켜보기 시작한다', (tester) async {
    SharedPreferences.setMockInitialValues({}); // 자동 연장 켜짐
    final api = FakeLibrary(held: [mine(remaining: 100)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    expect(find.text('자동 연장 대기 중'), findsOneWidget);
    expect(rig.bg.starts, 0);

    await tester.tap(find.text('자동 연장만 시작'));
    await _settle(tester, ms: 400);
    expect(rig.bg.starts, 1);
    expect(find.text('동작 중'), findsOneWidget);
    expect(find.textContaining('연장은 '.keepWords), findsWidgets); // 언제부터 연장하는지 (메인 배너에도 같은 글이 있다)
    expect(find.textContaining('쯤 시작해요'.keepWords), findsWidgets);
    expect(find.text('자동 연장만 시작'), findsNothing);

    await tester.tap(find.byType(Switch)); // 끈다 -> 실행이 끝난다
    await _settle(tester, ms: 400);
    expect(rig.bg.stops, 1);
  });

  testWidgets('내 좌석: 연장 시간이 됐으면 "지금 연장할 시간이에요"와 연장 횟수가 보인다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 20)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await tester.tap(find.text('자동 연장만 시작'));
    await _settle(tester, ms: 300);
    await _openMySeat(tester, running: true);
    expect(find.text('동작 중'), findsOneWidget);
    expect(find.textContaining('이번 실행에서 1번 연장했어요'.keepWords), findsWidgets);
    expect(find.textContaining('지금 연장할 시간이에요'.keepWords), findsWidgets);
    expect(api.calls, contains('renew:900'));
    await tester.tap(find.byType(Switch));
    await _settle(tester, ms: 400);
  });

  testWidgets('내 좌석: 연장이 실패하는 중이면 이유와 재시도 간격이 보인다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 20)])..renewResult = {'success': false, 'code': 'error.outside', 'message': '도서관 밖입니다'};
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await tester.tap(find.text('자동 연장만 시작'));
    await _settle(tester, ms: 300);
    await _openMySeat(tester, running: true);
    expect(find.textContaining('연장에 실패했어요'.keepWords), findsWidgets);
    expect(find.textContaining('도서관 밖입니다'.keepWords), findsWidgets);
    await tester.tap(find.byType(Switch));
    await _settle(tester, ms: 400);
  });

  // ---------- 스위치를 켜고 끌 때 ----------

  testWidgets('멈춰 있을 때 켜면 지금 좌석이 있을 때 바로 지켜보기 시작한다', (tester) async {
    final api = FakeLibrary(held: [mine(remaining: 100)]);
    final rig = Rig(api: api); // 자동 연장 꺼짐으로 시작
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    expect(find.text('꺼져 있어요'), findsOneWidget);

    await tester.tap(find.byType(Switch));
    await _settle(tester, ms: 400);
    expect(rig.bg.starts, 1);
    expect(find.text('동작 중'), findsOneWidget);
    expect((await SharedPreferences.getInstance()).getBool('autoRenew'), isTrue);

    await tester.tap(find.byType(Switch));
    await _settle(tester, ms: 400);
    expect(rig.bg.stops, 1);
    expect((await SharedPreferences.getInstance()).getBool('autoRenew'), isFalse);
  });

  testWidgets('멈춰 있을 때 켰는데 좌석이 없으면 시작하지 않고 알려 준다', (tester) async {
    final rig = Rig(api: FakeLibrary());
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    await tester.tap(find.byType(Switch));
    await _settle(tester, ms: 300);
    expect(rig.bg.starts, 0);
    expect(find.textContaining('지금 갖고 있는 좌석이 없어요'), findsWidgets);
    expect(find.text('자동 연장 대기 중'), findsOneWidget);
  });

  testWidgets('멈춰 있을 때 켰는데 로그인 전이면 켜 두기만 하고 안내한다', (tester) async {
    final rig = Rig(api: FakeLibrary());
    await _pumpApp(tester, rig);
    await _openMySeat(tester);
    await tester.tap(find.byType(Switch));
    await _settle(tester, ms: 200);
    expect(rig.bg.starts, 0);
    expect(find.textContaining('로그인한 뒤'), findsOneWidget);
    expect((await SharedPreferences.getInstance()).getBool('autoRenew'), isTrue);
  });

  testWidgets('좌석을 노리는 중에 켜면 도는 실행에 자동 연장이 붙고, 끄면 연장만 멈춘다 (예약은 계속)', (tester) async {
    final api = FakeLibrary(script: [_seats()], held: []); // 8번은 계속 사용 중, 내 좌석은 아직 없다
    final rig = Rig(api: api); // 자동 연장 꺼짐
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['8']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 300);
    expect(find.text('자동 연장 꺼짐'), findsOneWidget); // 실행 배너의 표시

    api.held.add(mine(remaining: 20)); // 그 사이 다른 방법으로 좌석을 잡았다
    await _openMySeat(tester, running: true);
    await tester.tap(find.byType(Switch)); // 켠다
    await _settle(tester, ms: 400);
    expect(find.text('동작 중'), findsOneWidget);
    expect(api.calls, contains('renew:900')); // 붙자마자 연장 시간이라 연장했다
    expect(rig.bg.starts, 1); // 서비스를 새로 띄우지 않았다

    await tester.tap(find.byType(Switch)); // 끈다
    await _settle(tester, ms: 400);
    expect(find.text('꺼져 있어요'), findsOneWidget);
    await tester.pageBack();
    await _settle(tester, ms: 400);
    expect(find.text('중지하기'), findsOneWidget); // 예약은 계속 돈다
    expect(rig.bg.stops, 0);
    expect(find.text('자동 연장 꺼짐'), findsOneWidget);

    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 300);
    expect(rig.bg.stops, 1);
  });

  testWidgets('실행 배너에 자동 연장 동작 중 표시와 연장 예정 시각이 보인다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 100)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await tester.tap(find.text('자동 연장만 시작'));
    await _settle(tester, ms: 300);
    expect(find.text('자동 연장 동작 중'), findsOneWidget);
    expect(find.textContaining('연장은 '.keepWords), findsOneWidget);
    expect(find.text('자동 연장 켜짐 · 시작하면 함께 동작해요'), findsNothing); // 도는 동안에는 배너가 대신한다
    await tester.tap(find.text('자동 연장 중지'));
    await _settle(tester, ms: 300);
  });

  testWidgets('자동 연장만 시작하는 중에는 "예약을 시작한다"고 하지 않고 자동 연장이 켜져 있다고 보여 준다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 100)]);
    final rig = Rig(api: api);
    rig.bg.startGate = Completer<void>(); // 서비스가 뜨기를 기다리는 동안 "시작하는 중" 화면이 유지된다
    await _pumpApp(tester, rig);
    await _login(tester);
    await tester.tap(find.text('자동 연장만 시작'));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('시작하는 중…'), findsOneWidget);
    expect(find.text('자동 연장을 시작하는 중이에요'), findsOneWidget);
    expect(find.text('예약을 시작하는 중이에요'), findsNothing);
    expect(find.text('첫 확인을 기다리는 중…'), findsNothing); // 빈 좌석을 찾는 얘기도 하지 않는다
    expect(find.text('자동 연장 꺼짐'), findsNothing);
    expect(find.text('자동 연장 켜짐'), findsOneWidget);
    expect(find.text('예약 시작'), findsNothing); // 4단계 제목도 "자동 연장 시작"
    expect(find.text('자동 연장 시작'), findsOneWidget);
    expect(find.text('자동 연장 중'), findsNothing); // 아직 시작하는 중이다

    rig.bg.startGate!.complete();
    await _settle(tester, ms: 300);
    expect(find.text('자동 연장을 지켜보는 중이에요'), findsOneWidget);
    expect(find.text('자동 연장 중'), findsOneWidget); // 도는 중에는 "시작"이 아니라 하고 있는 중이라고 보인다
    expect(find.text('자동 연장 시작'), findsNothing);
    await tester.tap(find.text('자동 연장 중지'));
    await _settle(tester, ms: 300);
  });

  testWidgets('좌석을 골라 예약을 시작하는 중에는 "예약을 시작하는 중"이라고 하고, 자동 연장은 켜져 있다고 보여 준다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final rig = Rig(api: FakeLibrary(script: [_seats()]));
    rig.bg.startGate = Completer<void>();
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['8']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('예약을 시작하는 중이에요'), findsOneWidget);
    expect(find.text('자동 연장을 시작하는 중이에요'), findsNothing);
    expect(find.text('자동 연장 켜짐'), findsOneWidget); // 아직 연장 루프가 없는 시작 단계여도 "꺼짐"이라고 하지 않는다
    expect(find.text('자동 연장 꺼짐'), findsNothing);
    expect(find.text('예약 시작'), findsOneWidget); // 4단계 제목은 그대로 "예약 시작"

    rig.bg.startGate!.complete();
    await _settle(tester, ms: 300);
    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 300);
  });

  // ---------- 반납 ----------

  /// 내 좌석 화면에서 "반납하기"(또는 [button])를 누르고 확인 창에서 [confirm] 을 누른다.
  Future<void> returnFromMySeat(WidgetTester tester, {String button = '반납하기', String confirm = '반납', bool running = false}) async {
    await tester.tap(find.text(button));
    await (running ? _settle(tester, ms: 200) : _settleAnim(tester));
    await tester.tap(find.widgetWithText(TextButton, confirm));
    await (running ? _settle(tester, ms: 800) : _settleAnim(tester));
  }

  for (final change in ['같은 자리 새 배정', '배정 소멸', '조회 실패', '재로그인 도중 재배정']) {
    testWidgets('반납 대상 재확인: $change 때 다른 배정에 반납 요청을 보내지 않는다', (tester) async {
      final api = FakeLibrary(held: [mine()]);
      final rig = Rig(api: api);
      await _pumpApp(tester, rig);
      await _login(tester);
      await _openMySeat(tester);
      switch (change) {
        case '같은 자리 새 배정':
          api.held[0] = mine(id: 901);
        case '배정 소멸':
          api.held.clear();
        case '조회 실패':
          api.heldFailure = ApiException('서버 오류');
        case '재로그인 도중 재배정':
          api.releaseScript.add({'success': false, 'code': 'error.authentication.needLogin'});
          api.onLogin = () async { api.held[0] = mine(id: 901); };
      }
      await returnFromMySeat(tester);
      expect(api.calls, change == '재로그인 도중 재배정' ? ['return:900'] : isEmpty);
      expect(find.textContaining('새로고침'.keepWords), findsWidgets);
    });
  }

  testWidgets('내 좌석 화면에서 반납하면 서버에 반납을 요청하고, 좌석이 없다고 보이고, 기록이 남는다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 100)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    await returnFromMySeat(tester);

    expect(api.calls, ['return:900']); // 이용 중인 좌석은 반납(취소가 아니다)
    expect(find.text('지금 갖고 있는 좌석이 없어요.'), findsOneWidget);
    expect(find.textContaining('5번 좌석을 반납했어요'), findsOneWidget);
    expect(rig.logStore.lines.any((l) => l.contains('5번 좌석 반납 완료')), isTrue);
  });

  testWidgets('이용 시작 전(배정만 된) 좌석은 취소 요청을 보낸다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 100, renewable: false, inUse: false)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    expect(find.text('반납하기'), findsNothing);
    await returnFromMySeat(tester, button: '배정 취소하기', confirm: '배정 취소');

    expect(api.calls, ['cancel:900']);
    expect(find.text('지금 갖고 있는 좌석이 없어요.'), findsOneWidget);
    expect(find.textContaining('5번 좌석 배정을 취소했어요'), findsOneWidget);
  });

  testWidgets('확인 창에서 "아니요"를 누르면 서버에 아무것도 보내지 않는다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 100)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    await tester.tap(find.text('반납하기'));
    await _settleAnim(tester);
    await tester.tap(find.text('아니요'));
    await _settleAnim(tester);
    expect(api.calls, isEmpty);
    expect(find.text('반납하기'), findsOneWidget);
  });

  testWidgets('서버가 거절하면 이유를 보여 주고 좌석은 그대로다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 100)])
      ..releaseScript.add({'success': false, 'code': 'error.x', 'message': '이용 중인 좌석이 아니에요'});
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    await returnFromMySeat(tester);

    expect(find.textContaining('반납하지 못했어요. error.x 이용 중인 좌석이 아니에요'.keepWords), findsOneWidget);
    expect(find.text('반납하기'), findsOneWidget); // 좌석이 그대로 있고 다시 시도할 수 있다
    expect(find.textContaining('반납했어요'), findsNothing);
    expect(rig.logStore.lines.any((l) => l.contains('반납 실패: error.x 이용 중인 좌석이 아니에요')), isTrue);
  });

  testWidgets('연결이 끊기면 처리됐을 수도 있다고 알려 주고, 새로고침으로 확인할 수 있다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 100)])..releaseFailureOnce = TimeoutException('느려요');
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    await returnFromMySeat(tester);

    expect(find.textContaining('반납이 처리됐을 수도 있으니 새로고침'.keepWords), findsOneWidget);
    expect(find.text('반납하기'), findsOneWidget);
  });

  testWidgets('반납 중 로그인이 풀렸으면 저장된 계정으로 다시 로그인해서 한 번 더 요청한다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 100)])
      ..releaseScript.add({'success': false, 'code': 'error.authentication.needLogin', 'message': '로그인이 필요합니다'});
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    expect(api.logins, 1);
    await _openMySeat(tester);
    await returnFromMySeat(tester);

    expect(api.logins, 2);
    expect(api.calls, ['return:900', 'return:900']);
    expect(find.text('지금 갖고 있는 좌석이 없어요.'), findsOneWidget);
  });

  testWidgets('자동 연장이 도는 중에 반납하면 연장이 바로 끝나고, 이용이 끝났다는 안내를 또 띄우지 않는다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 100, renewable: false)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await tester.tap(find.text('자동 연장만 시작'));
    await _settle(tester, ms: 300);
    await _openMySeat(tester, running: true);
    expect(find.text('동작 중'), findsOneWidget);
    await returnFromMySeat(tester, running: true);

    expect(api.calls, ['return:900']);
    expect(rig.bg.stops, 1); // 좌석이 없어졌으니 연장을 지켜보던 실행이 끝났다
    expect(find.text('좌석 이용이 끝났어요'), findsNothing); // 직접 반납한 것이니 따로 알리지 않는다
    expect(rig.notifier.shown, isEmpty);
    await tester.pageBack();
    await _settle(tester, ms: 300);
    expect(find.text('중지하기'), findsNothing);
    expect(find.text('좌석 이용이 끝났어요'), findsNothing);
  });

  testWidgets('좌석을 노리는 예약이 도는 중에 좌석을 내놓으면 예약도 멈춰서, 내놓은 좌석을 바로 다시 잡지 않는다', (tester) async {
    SharedPreferences.setMockInitialValues({'autoRenew': false});
    // 7번을 이용 중인데 더 원하는 5번을 노리는 중이다. 7번을 내놓으면 7번이 비어 보인다 (예전에는 이때 곧바로 다시 예약했다).
    final api = _FreeingLibrary(script: [_seats()], held: [mine(remaining: 100, code: '7')]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5', '7']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 100);
    await tester.tap(find.text('바꾸기'));
    await _settle(tester, ms: 200);
    expect(find.text('중지하기'), findsOneWidget); // 더 원하는 5번을 기다리며 도는 중
    expect(find.textContaining('지금 7번 좌석을 갖고 있어요'.keepWords), findsWidgets); // 계속 도는 이유가 보인다 (배너와 4단계 카드)

    await _openMySeat(tester, running: true);
    await tester.tap(find.text('반납하기'));
    await _settle(tester, ms: 200);
    expect(find.textContaining('좌석을 노리는 예약도 같이 멈춰요'.keepWords), findsOneWidget); // 확인 창에서 미리 알린다
    await tester.tap(find.widgetWithText(TextButton, '반납'));
    await _settle(tester, ms: 800);

    expect(api.calls, ['return:900']);
    expect(api.reservedIds, isEmpty); // 내놓은 7번(이제 비어 보인다)을 다시 잡지 않았다
    expect(find.textContaining('좌석을 노리던 예약도 멈췄어요'), findsOneWidget);
    expect(find.text('지금 갖고 있는 좌석이 없어요.'), findsOneWidget);
    await tester.pageBack();
    await _settle(tester, ms: 300);
    expect(find.text('중지하기'), findsNothing); // 예약도 끝났다
    expect(rig.bg.stops, 1);
  });

  testWidgets('이미 좌석이 있는데 더 원하는 좌석을 노리는 중이면 "좌석 찾기만 멈추기"로 좌석과 자동 연장은 그대로 두고 찾기만 멈춘다', (tester) async {
    SharedPreferences.setMockInitialValues({}); // 자동 연장 켜짐
    final api = FakeLibrary(script: [_seats()], held: [mine(remaining: 100, code: '7', renewable: false)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5', '7']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 100);
    await tester.tap(find.text('바꾸기'));
    await _settle(tester, ms: 300);

    expect(find.text('빈 좌석을 찾는 중이에요'), findsOneWidget);
    expect(find.text('중지하기'), findsOneWidget); // 좌석을 노리는 동안에는 예전처럼 "중지하기"
    expect(find.text('자동 연장 중지'), findsNothing);
    expect(find.textContaining('지금 7번 좌석을 갖고 있어요'.keepWords), findsWidgets); // 배너와 4단계 카드
    expect(find.text('좌석 찾기만 멈추기 (자동 연장은 계속)'), findsOneWidget);

    await tester.tap(find.text('좌석 찾기만 멈추기 (자동 연장은 계속)'));
    await _settle(tester, ms: 400);

    expect(find.text('빈 좌석을 찾는 중이에요'), findsNothing);
    expect(find.text('자동 연장을 지켜보는 중이에요'), findsOneWidget); // 연장은 그대로 돈다
    expect(find.text('좌석 찾기만 멈추기 (자동 연장은 계속)'), findsNothing);
    expect(find.text('자동 연장 중지'), findsOneWidget);
    expect(rig.bg.stops, 0); // 실행은 끝나지 않았다
    expect(api.calls, isEmpty); // 좌석은 건드리지 않았다
    expect(api.reservedIds, isEmpty);

    await tester.tap(find.text('자동 연장 중지'));
    await _settle(tester, ms: 300);
    expect(rig.bg.stops, 1);
  });

  testWidgets('좌석을 노리는 중에 내놓기가 거절되면 좌석은 그대로이고, 예약만 멈춘 상태라고 알린다', (tester) async {
    SharedPreferences.setMockInitialValues({'autoRenew': false});
    final api = FakeLibrary(script: [_seats()], held: [mine(remaining: 100, code: '7')])
      ..releaseScript.add({'success': false, 'code': 'error.x', 'message': '지금은 반납할 수 없어요'});
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5', '7']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 100);
    await tester.tap(find.text('바꾸기'));
    await _settle(tester, ms: 200);
    await _openMySeat(tester, running: true);
    await returnFromMySeat(tester, running: true);

    expect(find.textContaining('반납하지 못했어요. error.x 지금은 반납할 수 없어요'.keepWords), findsOneWidget);
    expect(find.textContaining('좌석을 노리던 예약은 멈춘 상태예요'.keepWords), findsOneWidget);
    expect(find.text('반납하기'), findsOneWidget); // 좌석은 그대로라 다시 시도할 수 있다
    expect(api.reservedIds, isEmpty);
  });

  testWidgets('화면에 보이던 상태가 오래됐어도 서버의 지금 상태에 맞게 처리한다 (이용 시작 전 → 이용 중이 됐으면 취소가 아니라 반납)', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(held: [mine(remaining: 100, inUse: false)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openMySeat(tester);
    expect(find.text('배정 취소하기'), findsOneWidget);

    api.held[0] = mine(remaining: 100); // 그사이 도서관에 들어가 이용이 시작됐다 (화면은 아직 모른다)
    await returnFromMySeat(tester, button: '배정 취소하기', confirm: '배정 취소');

    expect(api.calls, ['return:900']); // 취소(DELETE)가 아니라 반납
    expect(find.text('지금 갖고 있는 좌석이 없어요.'), findsOneWidget);
  });

  testWidgets('예약 요청이 거절됐는데 좌석이 이미 배정돼 있으면 거절만 되풀이하지 않고 배정돼 있다고 알리며 마친다', (tester) async {
    SharedPreferences.setMockInitialValues({'autoRenew': false});
    final api = _AssignedButRejectedLibrary(script: [_seats(free: {5})]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 400);

    expect(api.reserveCalls, 1); // 거절을 여러 번 채우지 않았다
    expect(find.text('좌석이 이미 배정돼 있어요'), findsWidgets);
    expect(find.text('중지하기'), findsNothing);
  });

  // ---------- 진행 기록 ----------

  testWidgets('진행 기록: 앱이 한 일(시작, 불러오기, 로그인, 자동 연장 스위치)이 남고 저장소에도 저장된다', (tester) async {
    final rig = Rig(api: FakeLibrary(script: [_seats()]), logStore: MemoryLogStore(['10-08 09:00:00  어제 기록']));
    await _pumpApp(tester, rig);
    await _login(tester);
    await _openLog(tester);

    for (final want in ['=== 앱 시작 · 버전 1.0.1 · 폰 ===', '열람실 1곳을 불러왔어요', '로그인을 시도해요', '로그인했어요', '좌석 12개를 불러왔어요', '어제 기록']) {
      expect(find.textContaining(want), findsOneWidget, reason: want);
    }
    // 새 기록이 위, 지난 기록이 아래
    expect(tester.getTopLeft(find.textContaining('로그인했어요')).dy, lessThan(tester.getTopLeft(find.textContaining('어제 기록')).dy));
    // 시각이 붙어 저장된다
    final saved = rig.logStore.lines;
    expect(saved.first, '10-08 09:00:00  어제 기록');
    expect(saved.any((l) => RegExp(r'^[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}  로그인했어요$').hasMatch(l)), isTrue);
    expect(saved.where((l) => l.contains('앱 시작')), hasLength(1)); // 한 번만
    // 비밀번호는 남기지 않는다
    expect(saved.any((l) => l.contains('pw1234')), isFalse);
  });

  testWidgets('진행 기록: 자동 연장이 내 좌석을 확인한 것도 남는다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final rig = Rig(api: FakeLibrary(held: [mine(remaining: 100)]));
    await _pumpApp(tester, rig);
    await _login(tester);
    await tester.tap(find.text('자동 연장만 시작'));
    await _settle(tester, ms: 300);
    await _openLog(tester, running: true);
    expect(find.textContaining('내 좌석 확인: 5번 · 남은 100분'), findsOneWidget); // 같은 내용은 한 번만
    expect(find.textContaining('자동 연장 켜짐: 이용 종료 30분 전까지는 내 좌석을 다시 조회하지 않고'), findsOneWidget);
    expect(find.textContaining('좌석 예약 없이 내 좌석의 연장만 지켜봐요'), findsOneWidget);
    await tester.pageBack();
    await _settle(tester, ms: 400);
    await tester.tap(find.text('자동 연장 중지'));
    await _settle(tester, ms: 300);
  });

  testWidgets('진행 기록: 복사하면 전체가 클립보드로 가고, 지우면 화면과 저장소가 비워진다', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final rig = Rig(logStore: MemoryLogStore(['10-08 09:00:00  어제 기록']));
    await _pumpApp(tester, rig);
    await _openLog(tester);

    await tester.tap(find.byTooltip('복사'));
    await _settleAnim(tester);
    expect(copied, contains('어제 기록'));
    expect(copied, contains('앱 시작'));
    expect(copied!.indexOf('어제 기록'), lessThan(copied!.indexOf('앱 시작'))); // 오래된 것부터
    expect(find.text('진행 기록을 복사했어요.'), findsOneWidget);

    await tester.tap(find.byTooltip('지우기'));
    await _settleAnim(tester);
    expect(find.text('진행 기록을 지울까요?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '지우기'));
    await _settleAnim(tester);
    expect(find.text('아직 기록이 없어요.'), findsOneWidget);
    expect(rig.logStore.lines, isEmpty);
  });

  testWidgets('진행 기록: 잡히지 않은 오류도 한 줄 남는다', (tester) async {
    final rig = Rig();
    await _pumpApp(tester, rig);
    await CrashLog.record(StateError('시험용 오류'), null);
    await _settle(tester, ms: 100);
    await _openLog(tester);
    expect(find.textContaining('오류: Bad state: 시험용 오류'), findsOneWidget);
  });

  testWidgets('진행 기록: 앱을 껐다 켜도 지난 기록이 남아 있다', (tester) async {
    final first = Rig(api: FakeLibrary(script: [_seats()]));
    await _pumpApp(tester, first);
    await _login(tester);
    await tester.pumpWidget(const SizedBox()); // 앱 종료
    final again = Rig(logStore: MemoryLogStore(first.logStore.lines)); // 같은 저장소로 다시 켠다
    await _pumpApp(tester, again);
    await _openLog(tester);
    expect(find.textContaining('로그인했어요'), findsOneWidget); // 지난번 기록
    expect(find.textContaining('=== 앱 시작'), findsNWidgets(2)); // 지난번과 이번
  });

  testWidgets('자동 연장을 끄면 예전처럼 좌석을 받는 즉시 끝난다', (tester) async {
    final api = FakeLibrary(script: [_seats(), _seats(free: {8})]);
    final rig = Rig(api: api); // autoRenew: false
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['8']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 300);
    expect(api.reservedIds, [108]);
    expect(find.text('중지하기'), findsNothing);
    expect(rig.bg.stops, 1);
    expect(api.heldCalls, 3,
        reason: '내 좌석 조회는 좌석 목록을 불러올 때(도면에 내 좌석 색을 보이려고), 예약 루프가 시작할 때, 빈 좌석을 찾았을 때뿐이다 (자동 연장 루프가 따로 조회하지 않는다)');
  });

  testWidgets('좌석을 받으면 팝업으로 알리고 자동 연장으로 이어서, 받은 좌석을 지켜본다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(script: [_seats(), _seats(free: {5})], held: [])..grantOnReserve = mine(remaining: 100);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 400);

    expect(api.reservedIds, [105]);
    expect(find.text('배정 완료!'), findsWidgets);
    expect(find.textContaining('이용 종료 30분 전에 연장해요'.keepWords), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '확인'));
    await _settleAnimRunning(tester);
    // 좌석을 받았으니 "예약 중"이 아니라 배정 완료로 보이고, 자동 연장만 이어서 지켜본다.
    expect(find.text('5번 좌석 배정 완료'), findsNWidgets(2)); // 실행 배너와, 화면 아래쪽에서도 보이는 4단계 카드
    expect(find.text('빈 좌석을 찾는 중이에요'), findsNothing);
    expect(find.text('예약 시작'), findsNothing); // 4단계 제목도 더는 "예약 시작"이 아니다
    expect(find.text('자동 연장 중'), findsOneWidget);
    // 예약은 끝났으니 빨간 "중지하기"가 아니라, 자동 연장만 멈추는 차분한 버튼이다.
    expect(find.text('중지하기'), findsNothing);
    ButtonStyleButton stopButton(String label) =>
        tester.widget<ButtonStyleButton>(find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>()));
    final errorColor = Theme.of(tester.element(find.byType(Scaffold).first)).colorScheme.error;
    expect(stopButton('자동 연장 중지').style!.backgroundColor!.resolve({}), isNot(errorColor));
    expect(find.byIcon(Icons.check_circle), findsOneWidget); // 돌아가는 진행 표시 대신 완료 표시
    // 열람실의 고정 비율 게이지와 아직 진행 중인 예약 표시를 구분한다.
    expect(find.byWidgetPredicate((w) => w is CircularProgressIndicator && w.value == null), findsNothing);
    expect(find.byWidgetPredicate((w) => w is CircularProgressIndicator && w.value != null), findsWidgets);
    expect(find.textContaining('5번 좌석'.keepWords), findsWidgets);
    expect(find.textContaining('이용 종료까지 1시간 40분'.keepWords), findsOneWidget);
    expect(rig.bg.stops, 0);

    await tester.tap(find.text('자동 연장 중지'));
    await _settle(tester, ms: 200);
    expect(rig.bg.stops, 1);
  });

  testWidgets('예약에 성공하면 도면에서 내가 예약한 좌석이 다른 색으로 보이고, 더는 "고른 좌석"(분홍)으로 보이지 않는다', (tester) async {
    SharedPreferences.setMockInitialValues({'autoRenew': false, 'sel_53': ['5']});
    final api = FakeLibrary(script: [_seats(), _seats(free: {5})], held: [])..grantOnReserve = mine(remaining: 100);
    final rig = Rig(api: api, withMap: true);
    await _pumpApp(tester, rig);
    await _login(tester);
    expect(_mineTiles(), findsNothing); // 아직 내 좌석이 없다
    expect(_pickedTiles(), findsOneWidget); // 5번을 고른 상태

    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 300);
    expect(api.reservedIds, [105]);
    await tester.tap(find.widgetWithText(TextButton, '확인')); // 배정 완료 팝업
    await _settleAnim(tester);

    expect(_mineTiles(), findsOneWidget);
    expect(find.descendant(of: _mineTiles(), matching: find.text('5')), findsOneWidget);
    expect(_pickedTiles(), findsNothing); // 이미 받은 좌석이 "고르는 중"으로 보이면 안 된다
  });

  testWidgets('이미 갖고 있는 좌석도 좌석 목록을 불러올 때 도면에 다른 색으로 보이고, 크게 열면 범례에도 나온다', (tester) async {
    final api = FakeLibrary(script: [_seats()], held: [mine(code: '7')]);
    final rig = Rig(api: api, withMap: true);
    await _pumpApp(tester, rig);
    await _login(tester);
    expect(_mineTiles(), findsOneWidget);
    expect(find.descendant(of: _mineTiles(), matching: find.text('7')), findsOneWidget);
    expect(api.calls, isEmpty); // 읽기만 했다

    await tester.tap(find.text('도면에서 좌석 고르기'));
    await _settleAnim(tester);
    expect(find.byType(SeatMapPage), findsOneWidget);
    expect(find.text('내가 예약한 좌석'), findsOneWidget);
    expect(_mineTiles(), findsWidgets);
  });

  testWidgets('좌석이 없으면 도면에 내 좌석 색도 범례도 없다', (tester) async {
    final rig = Rig(api: FakeLibrary(script: [_seats()]), withMap: true);
    await _pumpApp(tester, rig);
    await _login(tester);
    expect(_mineTiles(), findsNothing);
    await tester.tap(find.text('도면에서 좌석 고르기'));
    await _settleAnim(tester);
    expect(find.text('내가 예약한 좌석'), findsNothing);
    expect(_mineTiles(), findsNothing);
  });

  testWidgets('도면이 없는 열람실의 번호 카드에서도 내 좌석이 다른 색으로 보인다', (tester) async {
    final rig = Rig(api: FakeLibrary(script: [_seats()], held: [mine(code: '7')]));
    await _pumpApp(tester, rig);
    await _login(tester);
    expect(find.text('내가 예약한 좌석'), findsOneWidget); // 범례
    final card = find.ancestor(of: find.text('7'), matching: find.byType(Material)).first;
    expect(tester.widget<Material>(card).color, kMineBg);
    final other = find.ancestor(of: find.text('8'), matching: find.byType(Material)).first;
    expect(tester.widget<Material>(other).color, isNot(kMineBg));
  });

  // ---------- 좌석 유지 ----------

  /// 메뉴에서 "좌석 유지" 화면을 연다.
  Future<void> openKeepSeat(WidgetTester tester, {bool running = false}) async {
    await tester.tap(find.byTooltip('메뉴'));
    await (running ? _settle(tester, ms: 400) : _settleAnim(tester));
    await tester.tap(find.text('좌석 유지'));
    await (running ? _settle(tester, ms: 600) : _settleAnim(tester));
  }

  bool buttonEnabled(WidgetTester tester, String label) =>
      tester.widget<ButtonStyleButton>(find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>())).onPressed != null;

  testWidgets('좌석 조회 복구: 유지 화면에서도 빈 응답 뒤 재로그인해 저장된 좌석을 불러온다', (tester) async {
    SharedPreferences.setMockInitialValues({'keep_room': 53, 'keep_sel_53': ['5']});
    final rig = Rig(api: FakeLibrary(script: [_seats(), [], _seats()]));
    await _pumpApp(tester, rig);
    await _login(tester);
    await openKeepSeat(tester);
    expect(rig.api.logins, 2);
    expect(rig.api.seatCalls, 3);
    expect(find.text('1순위 5번'), findsOneWidget);
    expect(buttonEnabled(tester, '좌석 유지 시작'), isTrue);
  });

  testWidgets('좌석 조회 복구: 유지와 메인이 동시에 실패해도 재로그인은 한 번이다', (tester) async {
    SharedPreferences.setMockInitialValues({'keep_room': 53, 'keep_sel_53': ['5']});
    final rig = Rig();
    await _pumpApp(tester, rig);
    await _login(tester);
    final gate = Completer<void>();
    rig.api.onLogin = () => gate.future;
    rig.api.onSeats = (_) async {
      if (!gate.isCompleted) throw SessionException('만료');
      return _seats();
    };
    await tester.tap(find.byTooltip('좌석 새로고침'));
    await _settle(tester);
    await openKeepSeat(tester, running: true);
    gate.complete();
    await _settle(tester, ms: 400);
    expect(rig.api.logins, 2);
    expect(rig.api.seatCalls, 5);
    expect(find.text('1순위 5번'), findsOneWidget);
  });

  testWidgets('연장 거절 후 이용이 만료되면 유지가 다시 예약하고 연장도 계속한다', (tester) async {
    SharedPreferences.setMockInitialValues({'keep_room': 53, 'keep_sel_53': ['5']});
    final api = FakeLibrary(script: [_seats(free: {5})], held: [mine(remaining: 1)])
      ..renewResult = {'success': false, 'message': '연장 횟수 초과'}
      ..grantOnReserve = mine(remaining: 100);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await openKeepSeat(tester);
    await tester.tap(find.text('좌석 유지 시작'));
    await _settle(tester);
    expect(api.calls, contains('renew:900'));
    expect(api.reservedIds, isEmpty);
    api.held.clear();
    await _settle(tester);
    expect(api.reservedIds, [105]);
    expect(find.textContaining('연장을 시도해요.'.keepWords), findsOneWidget);
    expect(api.calls.where((c) => c.startsWith('cancel') || c.startsWith('return')), isEmpty);
    await tester.tap(find.text('좌석 유지 중지'));
    await _settle(tester, ms: 400);
  });

  testWidgets('좌석 유지: 로그인 전에는 로그인하라고 알린다', (tester) async {
    final rig = Rig(api: FakeLibrary(script: [_seats(free: {5})]));
    await _pumpApp(tester, rig);
    await _openMenu(tester);
    expect(find.text('좌석 유지'), findsOneWidget);
    expect(find.text('좌석이 풀리면 자동으로 다시 예약'), findsOneWidget);
    await tester.tap(find.text('좌석 유지'));
    await _settleAnim(tester);
    expect(find.text('로그인하면 좌석 유지를 쓸 수 있어요.'.keepWords), findsOneWidget);
    expect(find.text('좌석 유지 시작'), findsNothing);
  });

  testWidgets('좌석 유지: 열람실·좌석·끝나는 시간을 정해 시작하면 좌석을 잡고, 사라지면 다시 예약하고, 중지하면 멈춘다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeLibrary(script: [_seats(free: {5})], held: [])..grantOnReserve = mine(remaining: 100);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await openKeepSeat(tester);

    // 아직 아무것도 안 골랐으니 시작할 수 없다
    expect(find.text('자동 연장'), findsOneWidget);
    expect(buttonEnabled(tester, '좌석 유지 시작'), isFalse);

    await tester.tap(find.text('열람실에서 직접 선택'));
    await _settleAnim(tester);
    await tester.tap(find.text('숭실스퀘어ON(2F)'));
    await _settleAnim(tester);
    await tester.tap(find.text('5').first);
    await tester.pump();
    await tester.tap(find.text('완료'));
    await _settleAnim(tester);
    expect(find.text('1순위 5번'), findsOneWidget);

    await tester.tap(find.text('종료 시간'));
    await _settleAnim(tester);
    await tester.tap(find.text('2시간 뒤'));
    await _settleAnim(tester);
    expect(find.text('2시간 뒤'), findsOneWidget);
    expect(buttonEnabled(tester, '좌석 유지 시작'), isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('keep_room'), 53); // 설정은 저장된다
    expect(prefs.getStringList('keep_sel_53'), ['5']);
    expect(prefs.getString('keep_endMode'), 'after');
    expect(prefs.getInt('keep_endAfter'), 120);

    await tester.tap(find.text('좌석 유지 시작'));
    await _settle(tester, ms: 400);
    expect(api.reservedIds, [105]);
    expect(rig.bg.starts, 1);
    expect(find.text('좌석 유지 중'), findsOneWidget);
    expect(find.textContaining('5번 (이용 중)'), findsOneWidget);
    expect(find.text('좌석 유지 중지'), findsOneWidget);
    expect(find.text('좌석 유지 시작'), findsNothing);

    api.held.clear(); // 도서관이 좌석을 없앴다 (취소, 배정 풀림, 이용 시간 끝 모두 같다)
    await _settle(tester, ms: 400);
    expect(api.reservedIds, [105, 105]); // 다시 예약했다
    expect(find.textContaining('배정 2회 · 해제 1회'), findsOneWidget);
    await tester.tap(find.text('자동 연장'));
    await _settle(tester, ms: 200);
    expect(prefs.getBool('autoRenew'), isFalse);
    expect(find.text('좌석 유지 중'), findsOneWidget);
    await tester.tap(find.text('자동 연장'));
    await _settle(tester, ms: 200);
    expect(find.textContaining('연장을 시도해요.'.keepWords), findsOneWidget);
    expect(rig.bg.starts, 1);

    await tester.tap(find.text('좌석 유지 중지'));
    await _settle(tester, ms: 400);
    expect(rig.bg.stops, 1);
    expect(find.text('좌석 유지 시작'), findsOneWidget); // 설정 화면으로 돌아왔다
    expect(find.textContaining('좌석 유지를 멈췄어요 (다시 예약 2번)'.keepWords), findsOneWidget);
    expect(api.calls.where((c) => c.startsWith('cancel') || c.startsWith('return')), isEmpty); // 좌석은 건드리지 않았다
  });

  testWidgets('좌석 유지: 도는 동안 메인 화면에 표시가 뜨고, 예약은 겹쳐 시작할 수 없으며, 메뉴에 동작 중으로 보인다', (tester) async {
    SharedPreferences.setMockInitialValues({'keep_room': 53, 'keep_sel_53': ['5']});
    final api = FakeLibrary(script: [_seats(free: {5})], held: [])..grantOnReserve = mine(remaining: 100);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await openKeepSeat(tester);
    await tester.tap(find.text('좌석 유지 시작'));
    await _settle(tester, ms: 300);
    await tester.pageBack();
    await _settle(tester, ms: 600);

    expect(find.text('좌석 유지 중'), findsOneWidget); // 메인 화면의 안내 카드
    expect(find.textContaining('5번 좌석 · 이용 중'), findsOneWidget);
    expect(find.text('자동 연장만 시작'), findsNothing);
    expect(find.text('유지 상태'), findsOneWidget);
    expect(rig.bg.starts, 1);
    await tester.tap(find.byTooltip('메뉴'));
    await _settle(tester, ms: 400);
    expect(find.text('동작 중 · 5번 좌석 · 이용 중'), findsOneWidget);
    await tester.tap(find.text('좌석 유지'));
    await _settle(tester, ms: 600);
    await tester.tap(find.text('좌석 유지 중지'));
    await _settle(tester, ms: 400);
    expect(rig.bg.stops, 1);
  });

  testWidgets('좌석 유지: 도는 중에 좌석을 반납하면 좌석 유지도 멈춰서 내놓은 좌석을 다시 예약하지 않는다', (tester) async {
    SharedPreferences.setMockInitialValues({'keep_room': 53, 'keep_sel_53': ['7']});
    final api = _FreeingLibrary(script: [_seats(free: {7})], held: [])..grantOnReserve = mine(remaining: 100, code: '7');
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await openKeepSeat(tester);
    await tester.tap(find.text('좌석 유지 시작'));
    await _settle(tester, ms: 300);
    expect(api.reservedIds, [107]);
    await tester.pageBack();
    await _settle(tester, ms: 200);

    await _openMySeat(tester, running: true);
    await tester.tap(find.text('반납하기'));
    await _settle(tester, ms: 200);
    expect(find.textContaining('좌석 유지도 같이 멈춰요'.keepWords), findsOneWidget); // 확인 창에서 미리 알린다
    await tester.tap(find.widgetWithText(TextButton, '반납'));
    await _settle(tester, ms: 800);

    expect(api.calls.where((c) => c.startsWith('return')), ['return:900']);
    expect(api.reservedIds, [107]); // 내놓은 7번(이제 비어 보인다)을 다시 예약하지 않았다
    expect(find.textContaining('좌석 유지도 멈췄어요'), findsOneWidget);
    expect(rig.bg.stops, 1);
  });

  testWidgets('좌석 유지: 정한 종료 시각이 되면 마치고 알린다', (tester) async {
    // 시작하는 순간 이미 종료 시각이다 (0분 뒤)
    SharedPreferences.setMockInitialValues({'keep_room': 53, 'keep_sel_53': ['5'], 'keep_endMode': 'after', 'keep_endAfter': 0});
    final api = FakeLibrary(script: [_seats(free: {5})], held: []);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await openKeepSeat(tester);
    await tester.tap(find.text('좌석 유지 시작'));
    await _settle(tester, ms: 300);
    await _settleAnim(tester);

    expect(find.text('좌석 유지를 마쳤어요'), findsWidgets); // 팝업과 메인 화면의 결과 카드
    expect(find.textContaining('정한 종료 시각이 돼서 멈췄어요'.keepWords), findsWidgets);
    expect(api.reserveCalls, 0);
    expect(rig.bg.stops, 1);
  });

  testWidgets('연장만 실행하다 유지로 전환해도 같은 배정을 중복 연장하거나 반납하지 않는다', (tester) async {
    SharedPreferences.setMockInitialValues({'keep_room': 53, 'keep_sel_53': ['5']});
    final api = FakeLibrary(held: [mine(remaining: 20)], script: [_seats()]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await tester.tap(find.text('자동 연장만 시작'));
    await _settle(tester, ms: 300);
    await openKeepSeat(tester, running: true);
    await tester.tap(find.text('좌석 유지 시작'));
    await _settle(tester, ms: 500);
    expect(find.text('좌석 유지 중지'), findsOneWidget);
    expect(find.textContaining('연장을 시도해요.'.keepWords), findsOneWidget);
    expect(api.calls.where((c) => !c.startsWith('arrival:')), ['renew:900']);
    await tester.tap(find.text('좌석 유지 중지'));
    await _settle(tester, ms: 400);
  });

  testWidgets('좌석 유지: 예약이 도는 중에는 시작할 수 없다고 알린다', (tester) async {
    SharedPreferences.setMockInitialValues({'keep_room': 53, 'keep_sel_53': ['5'], 'autoRenew': false});
    final rig = Rig(api: FakeLibrary(script: [_seats()]));
    await _pumpApp(tester, rig);
    await _login(tester);
    await _pickList(tester, ['5']);
    await tester.tap(find.textContaining('좌석 예약 시작'));
    await _settle(tester, ms: 200);
    await openKeepSeat(tester, running: true);

    expect(find.textContaining('예약이 도는 중이라 시작할 수 없어요'.keepWords), findsOneWidget);
    expect(buttonEnabled(tester, '좌석 유지 시작'), isFalse);
    await tester.pageBack();
    await _settle(tester, ms: 200);
    await tester.tap(find.text('중지하기'));
    await _settle(tester, ms: 300);
  });

  testWidgets('좌석 유지: "내 좌석 선택"은 지금 예약한 좌석을 1순위로 고르고, 이미 고른 좌석은 뒤로 간다', (tester) async {
    SharedPreferences.setMockInitialValues({'keep_room': 53, 'keep_sel_53': ['5']});
    final api = FakeLibrary(script: [_seats()], held: [mine(code: '7', inUse: false)]);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await openKeepSeat(tester);
    expect(find.text('1순위 5번'), findsOneWidget);
    expect(find.text('예약 후보 편집'), findsOneWidget); // 옆에 "내 좌석 선택"이 나란히 있다
    expect(find.text('내 좌석 선택'), findsOneWidget);

    await tester.tap(find.text('내 좌석 선택'));
    await _settleAnim(tester);
    expect(find.text('1순위 7번'), findsOneWidget);
    expect(find.text('2순위 5번'), findsOneWidget);
    expect(find.text('숭실스퀘어ON(2F)'), findsOneWidget);
    expect((await SharedPreferences.getInstance()).getStringList('keep_sel_53'), ['7', '5']); // 저장된다
    expect(api.calls, isEmpty); // 읽기만 했다
  });

  testWidgets('좌석 유지: 내 좌석이 이미 고른 목록에 있으면 맨 앞으로 옮긴다', (tester) async {
    SharedPreferences.setMockInitialValues({'keep_room': 53, 'keep_sel_53': ['5', '7']});
    final rig = Rig(api: FakeLibrary(script: [_seats()], held: [mine(code: '7')]));
    await _pumpApp(tester, rig);
    await _login(tester);
    await openKeepSeat(tester);
    expect(find.text('1순위 5번'), findsOneWidget);
    expect(find.text('2순위 7번'), findsOneWidget);
    await tester.tap(find.text('내 좌석 선택'));
    await _settleAnim(tester);
    expect(find.text('1순위 7번'), findsOneWidget);
    expect(find.text('2순위 5번'), findsOneWidget);
  });

  testWidgets('좌석 유지: 열람실을 아직 안 골랐어도 "내 좌석 선택"으로 내 좌석의 열람실과 좌석을 한 번에 고른다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final rig = Rig(api: FakeLibrary(script: [_seats()], held: [mine(code: '7')]));
    await _pumpApp(tester, rig);
    await _login(tester);
    await openKeepSeat(tester);
    expect(buttonEnabled(tester, '좌석 유지 시작'), isFalse);
    expect(find.text('좌석 고르기'), findsNothing); // 열람실을 고르기 전에는 이 버튼이 없다
    expect(find.text('내 좌석 선택'), findsOneWidget);

    await tester.tap(find.text('내 좌석 선택'));
    await _settleAnim(tester);
    expect(find.text('1순위 7번'), findsOneWidget);
    expect(find.text('숭실스퀘어ON(2F)'), findsOneWidget);
    expect(buttonEnabled(tester, '좌석 유지 시작'), isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('keep_room'), 53);
    expect(prefs.getStringList('keep_sel_53'), ['7']);
  });

  testWidgets('좌석 유지: 내 좌석이 없거나, 고를 수 없는 열람실이거나, 읽지 못하면 알려 주고 고른 좌석은 그대로 둔다', (tester) async {
    SharedPreferences.setMockInitialValues({'keep_room': 53, 'keep_sel_53': ['5']});
    final api = FakeLibrary(script: [_seats()], held: []);
    final rig = Rig(api: api);
    await _pumpApp(tester, rig);
    await _login(tester);
    await openKeepSeat(tester);

    await tester.tap(find.text('내 좌석 선택')); // 좌석이 없다
    await _settleAnim(tester);
    expect(find.text('지금 갖고 있는 좌석이 없어요.'.keepWords), findsOneWidget);
    expect(find.text('1순위 5번'), findsOneWidget);

    api.held.add(MyCharge(id: 901, seatId: 1, seatCode: '3', roomId: 99, roomName: '다른 열람실', returnable: true)); // 목록에 없는 열람실
    await tester.tap(find.text('내 좌석 선택'));
    await _settleAnim(tester);
    expect(find.textContaining('고를 수 없는 열람실이에요'.keepWords), findsOneWidget);
    expect(find.text('1순위 5번'), findsOneWidget);

    api.held.clear();
    api.heldFailure = Exception('서버 오류'); // 읽지 못한다
    await tester.tap(find.text('내 좌석 선택'));
    await _settleAnim(tester);
    expect(find.text('내 좌석을 불러오지 못했어요. 잠시 뒤 다시 시도해 주세요.'.keepWords), findsOneWidget);
    expect(find.text('1순위 5번'), findsOneWidget);
  });

  testWidgets('새 버전이 없다고 나오면 확인한 시각을 기록해 둔다', (tester) async {
    final rig = Rig(); // 릴리스 없음
    await _pumpApp(tester, rig);
    await _settle(tester, ms: 100);
    expect((await SharedPreferences.getInstance()).getInt('updateCheckedAt'), isNotNull);
  });
}

/// 예약이 도는 동안 팝업이 닫히는 시간을 기다린다 (진행 표시가 계속 돌아 pumpAndSettle 은 쓸 수 없다).
Future<void> _settleAnimRunning(WidgetTester tester) => _settle(tester, ms: 400);
