import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lib_seat/api.dart';
import 'package:lib_seat/seat_layout.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lib_seat/widgets.dart';
import 'blind_product_test.dart' show Server, Screen, makeCharge;

class MappedRoom extends Server {
  final count = SeatLayout.fromJson(
    jsonDecode(File('assets/layouts/r53.json').readAsStringSync())
        as Map<String, dynamic>,
  ).seats.length;
  @override
  Future<List<Room>> rooms() async => [
    Room(
      id: 53,
      name: '숭실스퀘어ON(2F)',
      floor: 2,
      chargeable: true,
      message: null,
      total: count,
      available: count - count ~/ 3,
      occupied: count ~/ 3,
    ),
  ];
  @override
  Future<List<Seat>> seats(int roomId) async => [
    for (var n = 1; n <= count; n++)
      Seat(id: n, code: '$n', active: true, occupied: n % 3 == 0),
  ];
}

class SlowMine extends Server {
  final first = Completer<List<MyCharge>>();
  int reads = 0;
  @override
  Future<List<MyCharge>> myCharges() async =>
      ++reads == 1 ? first.future : [makeCharge(true)];
}

class ChangingRooms extends Server {
  bool empty = false;
  bool inactive = false;
  bool offline = false;

  @override
  Future<List<Room>> rooms() async => empty ? [] : super.rooms();

  @override
  Future<List<Seat>> seats(int roomId) async {
    if (offline) throw ApiException('offline');
    if (inactive) {
      return [Seat(id: 107, code: '7', active: false, occupied: false)];
    }
    return super.seats(roomId);
  }
}

const capture = bool.fromEnvironment('UX_CAPTURE');
Future<void> snapshot(WidgetTester t, String name) async {
  if (!capture) return;
  final boundary = t.renderObject<RenderRepaintBoundary>(
    find.byType(RepaintBoundary).first,
  );
  await t.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('build/ux-$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  if (capture) {
    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final font = FontLoader('Pretendard');
      for (final weight in ['Regular', 'Medium', 'Bold']) {
        font.addFont(rootBundle.load('assets/fonts/Pretendard-$weight.otf'));
      }
      await font.load();
      await (FontLoader(
        'MaterialIcons',
      )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    });
  }
  testWidgets('모바일 실행 버튼은 스크롤해도 남고 넓은 창에서는 선택과 실행을 나란히 표시한다', (t) async {
    await t.boot(Server());
    await t.button('7');
    final start = find.textContaining('좌석 예약 시작');
    expect(start.hitTestable(), findsOneWidget);
    await t.hitControl(find.byTooltip('내 좌석 열기'));
    await t.back();
    await t.hitControl(find.byTooltip('좌석 유지 열기'));
    await t.back();
    await Scrollable.ensureVisible(t.element(find.text('변경')));
    await t.tick();
    expect(start.hitTestable(), findsOneWidget);
    await snapshot(t, 'phone');
    t.view.physicalSize = const Size(1160, 840);
    await t.tick();
    expect(
      t.getCenter(find.text('좌석 선택')).dx,
      greaterThan(t.getCenter(start).dx),
    );
    expect(t.takeException(), isNull);
    await snapshot(t, 'desktop');
  });
  testWidgets('도서관 원본 도면을 열고 돌아와도 모바일과 넓은 창에서 다시 열 수 있다', (t) async {
    await t.boot(MappedRoom(), withMap: true);
    await t.button('도면에서 좌석 고르기');
    await t.tap(find.text('7').hitTestable().first);
    await t.tick();
    expect(find.text('1순위 7번'), findsOneWidget);
    await snapshot(t, 'map');
    await t.back();
    await Scrollable.ensureVisible(t.element(find.text('변경')));
    await t.tick();
    t.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
    await t.tick();
    await snapshot(t, 'map-phone');
    t.view.physicalSize = const Size(1160, 840);
    await t.tick();
    expect(find.text('도면에서 좌석 고르기').hitTestable(), findsOneWidget);
    await snapshot(t, 'map-desktop');
  });
  testWidgets('내 좌석에서 확인한 새 배정을 이전 도면 조회가 덮어쓰지 않는다', (t) async {
    final s = SlowMine();
    await t.boot(s);
    await t.hitControl(find.byTooltip('내 좌석 열기'));
    await t.back();
    expect(t.widget<SeatGrid>(find.byType(SeatGrid)).mine, '7');
    s.first.complete([]);
    await t.tick();
    expect(t.widget<SeatGrid>(find.byType(SeatGrid)).mine, '7');
  });
  testWidgets('열람실 빈 응답과 좌석 갱신 실패를 구별하고 복구하면 이전 상태 안내가 사라진다', (t) async {
    final s = ChangingRooms();
    await t.boot(s);
    s.empty = true;
    await t.hitControl(find.byTooltip('새로고침'));
    expect(find.textContaining('이전 목록'), findsOneWidget);
    s.offline = true;
    await t.hitControl(find.byTooltip('좌석 새로고침'));
    expect(find.textContaining('이전 좌석 상태'), findsOneWidget);
    s.empty = false;
    s.offline = false;
    await t.hitControl(find.byTooltip('새로고침'));
    await t.hitControl(find.byTooltip('좌석 새로고침'));
    expect(find.textContaining('이전 목록'), findsNothing);
    expect(find.textContaining('이전 좌석 상태'), findsNothing);
  });
  testWidgets('비활성으로 바뀐 좌석은 저장 순위에서도 제외한다', (t) async {
    final s = ChangingRooms();
    await t.boot(s);
    await t.button('7');
    s.inactive = true;
    await t.hitControl(find.byTooltip('좌석 새로고침'));
    expect(find.textContaining('좌석 예약 시작'), findsNothing);
    expect(
      (await SharedPreferences.getInstance()).getStringList('sel_53'),
      isEmpty,
    );
  });
  testWidgets('작은 화면에서 글자를 키워도 좌석과 실행 버튼이 넘치지 않는다', (t) async {
    await t.boot(Server());
    t.view.physicalSize = const Size(320, 568);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.tick();
    await t.scrollUntilVisible(
      find.text('7'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await t.button('7');
    expect(find.textContaining('좌석 예약 시작').hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
