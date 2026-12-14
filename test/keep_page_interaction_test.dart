import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lib_seat/api.dart';
import 'package:lib_seat/keep_seat_page.dart';
import 'package:lib_seat/seat_keeper.dart';

Widget page({
  bool running = false,
  Future<void> Function(KeepSettings)? start,
  VoidCallback? stop,
  bool active = true,
  double scale = 1,
}) => MaterialApp(
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: KeepSeatPage(
    loggedIn: true,
    rooms: [Room(id: 1, name: '제1열람실', floor: 1, chargeable: true, message: null, total: 1, available: 1, occupied: 0)],
    status: ValueNotifier<KeepStatus?>(null),
    running: running,
    initial: const KeepSettings(roomId: 1, seats: ['1']),
    loadSeats: (_) async => [Seat(id: 1, code: '1', active: active, occupied: false)],
    loadLayout: (_) async => null,
    loadMine: () async => [],
    onStart: start ?? (_) async {},
    onStop: stop ?? () {},
    onLogin: () async {},
    onSave: (_) {},
  ),
);

void main() {
  testWidgets('시작과 중지를 연속으로 눌러도 각각 한 번만 요청한다', (t) async {
    final done = Completer<void>();
    var starts = 0;
    var stops = 0;
    await t.pumpWidget(
      page(
        start: (_) {
          starts++;
          return done.future;
        },
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('좌석 유지 시작'));
    await t.tap(find.text('좌석 유지 시작'));
    expect(starts, 1);
    await t.pumpWidget(page(running: true, stop: () => stops++));
    await t.tap(find.text('좌석 유지 중지'));
    await t.tap(find.text('좌석 유지 중지'));
    expect(stops, 1);
    await t.pumpWidget(page());
    done.complete();
    await t.pumpAndSettle();
    expect(find.text('좌석 유지 시작'), findsOneWidget);
  });

  testWidgets('저장한 좌석이 비활성화되면 시작할 수 없다', (t) async {
    await t.pumpWidget(page(active: false));
    await t.pumpAndSettle();
    expect(t.widget<FilledButton>(find.bySubtype<FilledButton>()).onPressed, isNull);
  });

  testWidgets('좁은 화면에서 큰 글자로 설정하고 키보드를 열어 시간을 입력할 수 있다', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 600);
    addTearDown(t.view.reset);
    await t.pumpWidget(page(scale: 1.4));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('종료 시간'), 120, scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    await t.tap(find.text('종료 시간'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('시각 정하기'), 100, scrollable: find.byType(Scrollable).last);
    await t.pumpAndSettle();
    await t.tap(find.text('시각 정하기'));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.keyboard_outlined));
    await t.pumpAndSettle();
    t.view.viewInsets = const FakeViewPadding(bottom: 260);
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, '09');
    expect(t.takeException(), isNull);
  });
}
