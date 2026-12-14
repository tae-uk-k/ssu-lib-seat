import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lib_seat/api.dart';
import 'package:lib_seat/auto_renewer.dart';
import 'package:lib_seat/keep_seat_page.dart';
import 'package:lib_seat/my_seat_page.dart';
import 'package:lib_seat/seat_keeper.dart';
import 'package:shared_preferences/shared_preferences.dart';

Room room(int id) =>
    Room(id: id, name: '열람실$id', floor: 1, chargeable: true, message: null, total: 1, available: 1, occupied: 0);
Seat seat(int id) => Seat(id: id, code: '$id', active: true, occupied: false);
MyCharge charge(int id) => MyCharge(id: id, seatId: id, seatCode: '$id', roomId: 1, roomName: '열람실1', returnable: true);

Widget keep({
  required Future<List<Seat>> Function(int) seats,
  Future<List<MyCharge>> Function()? mine,
  void Function(KeepSettings)? save,
  bool brokenLayout = false,
  bool loggedIn = true,
  bool running = false,
}) => MaterialApp(
  home: KeepSeatPage(
    loggedIn: loggedIn,
    rooms: [room(1), room(2)],
    status: ValueNotifier<KeepStatus?>(null),
    running: running,
    initial: const KeepSettings(roomId: 1, seats: ['1']),
    loadSeats: seats,
    loadLayout: (_) async {
      if (brokenLayout) throw const FormatException();
      return null;
    },
    loadMine: mine ?? () async => [],
    onStart: (_) async {},
    onStop: () {},
    onLogin: () async {},
    onSave: save ?? (_) {},
  ),
);

Widget mine(Future<List<MyCharge>> Function() load, {RenewStatus? status, KeepStatus? keepStatus}) => MaterialApp(
  home: MySeatPage(
    loggedIn: true,
    load: load,
    keepStatus: keepStatus,
    view: RenewView(
      enabled: true,
      active: status != null,
      sessionRunning: status != null,
      threshold: const Duration(minutes: 30),
      retryAfter: const Duration(minutes: 5),
      status: status,
    ),
    onToggle: (_) {},
    onStart: () {},
    onLogin: () async {},
    onReturn: (_) async => null,
    onCheckArrival: (_) async => throw UnimplementedError(),
  ),
);

void main() {
  setUp(
    () => SharedPreferences.setMockInitialValues({
      'keep_sel_2': ['2'],
    }),
  );

  test('곧 오는 종료 시각을 내일로 미루지 않는다', () {
    const settings = KeepSettings(endMode: KeepEndMode.clock, endHour: 21, endMinute: 1);
    expect(settings.endAtFrom(DateTime(2026, 12, 8, 21, 0, 55)), DateTime(2026, 12, 8, 21, 1));
    expect(settings.endAtFrom(DateTime(2026, 12, 8, 21, 1)), DateTime(2026, 12, 9, 21, 1));
  });

  testWidgets('빈 좌석 목록은 재시도할 수 있고 다시 불러오면 원래 선택을 유지한다', (t) async {
    var calls = 0;
    await t.pumpWidget(keep(seats: (_) async => ++calls == 1 ? [] : [seat(1)]));
    await t.pumpAndSettle();
    expect(find.text('다시 불러오기'), findsOneWidget);
    await t.tap(find.text('다시 불러오기'));
    await t.pumpAndSettle();
    expect(find.text('1순위 1번'), findsOneWidget);
  });

  testWidgets('도면만 깨져도 번호 목록으로 좌석을 고른다', (t) async {
    await t.pumpWidget(keep(seats: (_) async => [seat(1)], brokenLayout: true));
    await t.pumpAndSettle();
    expect(find.text('예약 후보 편집'), findsOneWidget);
    await t.tap(find.text('예약 후보 편집'));
    await t.pumpAndSettle();
    expect(find.text('완료'), findsOneWidget);
  });

  testWidgets('내 좌석을 기다리다 열람실을 직접 고르면 늦은 응답은 무시한다', (t) async {
    final delayed = Completer<List<MyCharge>>();
    await t.pumpWidget(keep(seats: (id) async => [seat(id)], mine: () => delayed.future));
    await t.pumpAndSettle();
    await t.tap(find.text('내 좌석 선택'));
    await t.pump();
    await t.tap(find.text('다른 열람실 선택'));
    await t.pumpAndSettle();
    await t.tap(find.text('열람실2'));
    await t.pumpAndSettle();
    await t.tap(find.text('완료'));
    await t.pumpAndSettle();
    delayed.complete([charge(1)]);
    await t.pumpAndSettle();
    expect(find.text('1순위 2번'), findsOneWidget);
  });

  testWidgets('방에 없는 내 좌석을 고른 경우 원래 후보를 유지한다', (t) async {
    await t.pumpWidget(keep(seats: (_) async => [seat(1)], mine: () async => [charge(7)]));
    await t.pumpAndSettle();
    await t.tap(find.text('내 좌석 선택'));
    await t.pumpAndSettle();
    expect(find.text('1순위 1번'), findsOneWidget);
  });

  testWidgets('새로고침 실패를 빈 좌석 상태로 표시하지 않는다', (t) async {
    var calls = 0;
    await t.pumpWidget(
      mine(() async {
        if (++calls > 1) throw StateError('offline');
        return [];
      }),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('새로고침'));
    await t.pumpAndSettle();
    expect(find.text('다시 시도'), findsOneWidget);
    expect(find.text('지금 갖고 있는 좌석이 없어요.'), findsNothing);
  });

  testWidgets('느린 수동 조회가 연장 루프의 새 배정 정보를 덮지 않는다', (t) async {
    final delayed = Completer<List<MyCharge>>();
    await t.pumpWidget(mine(() => delayed.future));
    await t.pumpWidget(
      mine(
        () => delayed.future,
        status: RenewStatus(held: charge(2), renewed: 0, checkedAt: DateTime.now()),
      ),
    );
    delayed.complete([charge(1)]);
    await t.pumpAndSettle();
    expect(find.text('열람실1 · 2번'), findsOneWidget);
    expect(find.text('열람실1 · 1번'), findsNothing);
  });

  testWidgets('실행 중에 설정을 열면 좌석을 다시 읽지 않고 종료 후에만 불러온다', (t) async {
    var calls = 0;
    Future<List<Seat>> read(int id) async {
      calls++;
      return [seat(id)];
    }

    await t.pumpWidget(keep(seats: read, running: true));
    await t.pump();
    expect(calls, 0);
    await t.pumpWidget(keep(seats: read));
    await t.pumpAndSettle();
    expect(calls, 1);
  });

  testWidgets('다시 로그인하면 이전 열람실 응답을 버리고 다시 읽는다', (t) async {
    var calls = 0;
    Future<List<Seat>> read(int id) async {
      calls++;
      return [seat(id)];
    }

    await t.pumpWidget(keep(seats: read));
    await t.pumpAndSettle();
    await t.pumpWidget(keep(seats: read, loggedIn: false));
    await t.pumpWidget(keep(seats: read));
    await t.pumpAndSettle();
    expect(calls, 2);
  });

  testWidgets('다른 열람실의 내 좌석 검증에 실패하면 이전 선택을 덮지 않는다', (t) async {
    final saved = <KeepSettings>[];
    final other = MyCharge(id: 2, seatId: 2, seatCode: '2', roomId: 2, roomName: '열람실2', returnable: true);
    await t.pumpWidget(keep(seats: (id) async => id == 1 ? [seat(1)] : [], mine: () async => [other], save: saved.add));
    await t.pumpAndSettle();
    await t.tap(find.text('내 좌석 선택'));
    await t.pumpAndSettle();
    expect(find.text('1순위 1번'), findsOneWidget);
    expect(saved, isEmpty);
  });

  testWidgets('연장이 꺼져도 유지 중 해제와 재배정을 반영하고 조회 오류는 무시한다', (t) async {
    Future<List<MyCharge>> load() async => [charge(1)];
    final now = DateTime.now().add(const Duration(minutes: 1));
    await t.pumpWidget(mine(load));
    await t.pumpAndSettle();
    await t.pumpWidget(
      mine(
        load,
        keepStatus: KeepStatus(phase: KeepPhase.acquiring, checkedAt: now),
      ),
    );
    expect(find.text('지금 갖고 있는 좌석이 없어요.'), findsOneWidget);
    await t.pumpWidget(
      mine(
        load,
        keepStatus: KeepStatus(
          phase: KeepPhase.holding,
          held: charge(2),
          checkedAt: now.add(const Duration(seconds: 2)),
        ),
      ),
    );
    expect(find.text('열람실1 · 2번'), findsOneWidget);
    await t.pumpWidget(
      mine(
        load,
        keepStatus: KeepStatus(phase: KeepPhase.troubled, checkedAt: now.add(const Duration(seconds: 4))),
      ),
    );
    expect(find.text('열람실1 · 2번'), findsOneWidget);
  });
}
