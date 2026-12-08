import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lib_seat/api.dart';
import 'package:lib_seat/main.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'home_page_test.dart' show Rig, FakeLibrary;

const roomName = '숭실스퀘어ON(2F)';
MyCharge makeCharge(bool active) => MyCharge(
  id: 901,
  seatId: 107,
  seatCode: '7',
  roomId: 53,
  roomName: roomName,
  returnable: active,
  remainingMinutes: 100,
);

class Server extends FakeLibrary {
  Server({bool? active})
    : super(held: [if (active != null) makeCharge(active)]);
  bool closed = false;
  @override
  Future<List<Room>> rooms() async => closed
      ? [
          Room(
            id: 53,
            name: roomName,
            floor: 2,
            chargeable: false,
            message: '휴실',
            total: 2,
            available: 0,
            occupied: 0,
          ),
        ]
      : super.rooms();
  final identities = <String>[];
  @override
  Future<void> login(String uid, String pw) async {
    identities.add(uid);
    await super.login(uid, pw);
  }

  @override
  Future<List<Seat>> seats(int roomId) async => [
    for (final n in [7, 8])
      Seat(
        id: 100 + n,
        code: '$n',
        active: true,
        occupied: n == 8 || held.isNotEmpty,
        remainingTime: 50,
        chargeTime: 240,
      ),
  ];
}

extension Screen on WidgetTester {
  Future<void> tick([int frames = 15]) async {
    for (int i = 0; i < frames; i++) {
      await pump(const Duration(milliseconds: 40));
    }
  }

  Future<void> hitControl(Finder f) async {
    await Scrollable.ensureVisible(element(f), alignment: 0.5);
    await pump();
    await tap(f);
    await tick();
  }

  Future<void> button(String text) => hitControl(find.text(text).last);
  Future<void> menu(String item) async {
    await hitControl(find.byTooltip('메뉴'));
    await button(item);
  }

  Future<void> back() async {
    await pageBack();
    await tick();
  }

  Future<void> account(String id) async {
    await enterText(find.widgetWithText(TextField, '학번'), id);
    await enterText(find.widgetWithText(TextField, '비밀번호'), 'dummy$id');
  }

  Future<Rig> boot(Server s, {bool login = true, bool auto = false, bool withMap = false}) async {
    SharedPreferences.setMockInitialValues({
      'autoRenew': auto,
      'keep_room': 53,
      'keep_sel_53': ['8'],
    });
    PackageInfo.setMockInitialValues(
      appName: 'test',
      packageName: 'test',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    view.physicalSize = const Size(390, 844);
    view.devicePixelRatio = 1;
    addTearDown(view.reset);
    final r = Rig(api: s, withMap: withMap);
    await pumpWidget(App(services: r.services));
    await tick();
    await account('111');
    if (login) await hitControl(find.widgetWithText(FilledButton, '로그인'));
    return r;
  }
}

void main() {
  testWidgets('후보 선택 후 열람실 새로고침에서 휴실로 변경되면 예약을 보내지 않는다', (t) async {
    final s = Server();
    final r = await t.boot(s);
    await t.button('7');
    s.closed = true;
    await t.hitControl(find.byTooltip('새로고침').first);
    await t.hitControl(find.textContaining('좌석 예약 시작'));
    expect(s.reservedIds, isEmpty);
    expect(r.bg.starts, 0);
  });
  testWidgets('A 로그인 대기 중 B 입력 → 인증하지 않은 B를 저장하거나 표시하지 않는다', (t) async {
    final g = Completer<void>();
    final s = Server()..onLogin = (() => g.future);
    final r = await t.boot(s, login: false);
    await t.hitControl(find.widgetWithText(FilledButton, '로그인'));
    await t.account('222');
    g.complete();
    await t.tick();
    expect(s.identities, ['111']);
    expect(r.store.data['id'], isNot('222'));
    expect(find.textContaining('222 님'), findsNothing);
    await t.hitControl(find.widgetWithText(FilledButton, '로그인'));
    expect(s.identities, ['111', '222']);
    expect(r.store.data['id'], '222');
  });
  for (final auto in [false, true]) {
    for (final active in [true, false]) {
      for (final keep in [false, true]) {
        testWidgets(
          '${keep ? "유지" : "예약"} (연장 $auto) 시작 대기 중 ${active ? "반납" : "취소"} → 다시 잡지 않는다',
          (t) async {
            final s = Server(active: active);
            final r = await t.boot(s, auto: auto);
            final g = Completer<void>();
            r.bg.startGate = g;
            if (keep) {
              await t.menu('좌석 유지');
              await t.button('내 좌석 선택');
              await t.button('좌석 유지 시작');
              await t.back();
            } else {
              await t.button('7');
              await t.hitControl(find.textContaining('좌석 예약 시작'));
            }
            expect(r.bg.starts, 1);
            await t.menu('내 좌석');
            await t.button(active ? '반납하기' : '배정 취소하기');
            await t.hitControl(
              find.widgetWithText(TextButton, active ? '반납' : '배정 취소'),
            );
            expect(s.held, isEmpty);
            g.complete();
            await t.tick(35);
            expect(s.reservedIds, isEmpty, reason: s.calls.toString());
            expect(r.bg.stops, 1);
            expect(find.byType(AlertDialog), findsNothing);
          },
        );
      }
    }
  }
  for (final value in ['0', '90', 'NaN', 'Infinity', 'abc']) {
    testWidgets('간격 $value 저장 후 메뉴 재진입', (t) async {
      await t.boot(Server());
      await t.menu('확인 간격');
      await t.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        value,
      );
      await t.hitControl(find.widgetWithText(TextButton, '확인'));
      await t.hitControl(find.byTooltip('메뉴'));
      final expected = {'0': '1', '90': '60'}[value] ?? '1.5';
      expect(
        (await SharedPreferences.getInstance()).getString('interval') ?? '1.5',
        expected,
      );
      expect(find.text('$expected초'), findsOneWidget);
    });
  }
  testWidgets('유지에서 내 좌석 우선 → 연장 켜기 → 실행 → 내 좌석에서 끄기 → 반납 거절 → 유지 중단 확인', (
    t,
  ) async {
    final s = Server(active: true)
      ..releaseScript.add({'success': false, 'message': '거절'});
    final r = await t.boot(s);
    await t.menu('좌석 유지');
    await t.button('내 좌석 선택');
    await t.hitControl(find.byType(Switch).first);
    await t.button('좌석 유지 시작');
    await t.back();
    await t.menu('내 좌석');
    expect(t.widget<Switch>(find.byType(Switch)).value, isTrue);
    await t.hitControl(find.byType(Switch));
    await t.button('반납하기');
    await t.hitControl(find.widgetWithText(TextButton, '반납'));
    expect(s.held, hasLength(1));
    expect(r.bg.stops, 1);
    expect(s.reservedIds, isEmpty);
    await t.back();
    await t.menu('좌석 유지');
    expect(find.text('좌석 유지 시작'), findsOneWidget);
  });
}
