import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lib_seat/api.dart';
import 'package:lib_seat/seat_map.dart';
import 'package:lib_seat/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'blind_product_test.dart' show Server, Screen, makeCharge;
import 'home_ux_test.dart' show MappedRoom;

class _Server extends Server {
  _Server({super.active});
  final free = <int>{7, 9};
  bool reject = false;
  bool loseReply = false;
  int offset = 100;

  @override
  Future<List<Seat>> seats(int roomId) async => [
    for (final n in [10, 11, 7, 8, 9])
      Seat(
        id: offset + n,
        code: '$n',
        active: true,
        occupied: !free.contains(n),
        remainingTime: free.contains(n) ? 0 : 50,
        chargeTime: 240,
      ),
  ];

  @override
  Future<Map<String, dynamic>> reserve(int seatId) async {
    final result = await super.reserve(seatId);
    if (loseReply) throw TimeoutException('reply lost');
    return reject
        ? {'success': false, 'code': 'error.x', 'message': '예약 거절'}
        : result;
  }
}

Finder _seat(int n, bool map) => find.descendant(
  of: find.byType(map ? SeatCanvas : SeatGrid),
  matching: find.text('$n'),
);

Future<List<String>> _saved() async =>
    (await SharedPreferences.getInstance()).getStringList('sel_53') ?? [];

extension on WidgetTester {
  Future<void> openSeats(bool map) async {
    if (map) {
      await button('도면에서 좌석 고르기');
      await tap(find.byTooltip('전체 보기'));
      await tick();
    } else {
      await ensureVisible(_seat(8, false));
      await pump();
    }
  }

  Future<void> pair(
    int first,
    int second, {
    bool map = false,
    bool mouse = false,
  }) async {
    final kind = mouse ? PointerDeviceKind.mouse : PointerDeviceKind.touch;
    final a = getCenter(_seat(first, map));
    final b = getCenter(_seat(second, map));
    await tapAt(a, kind: kind);
    await pump(const Duration(milliseconds: 90));
    await tapAt(b, kind: kind);
    await tick();
  }
}

void main() {
  testWidgets('홈 미리보기에서도 두 번 누르면 확대하지 않고 바로 예약한다', (t) async {
    final s = MappedRoom();
    await t.boot(s, withMap: true);
    final target = _seat(7, true);
    await t.ensureVisible(target);
    await t.pump();
    await t.pair(7, 7, map: true);
    expect(s.reservedIds, [7]);
    expect(find.byType(SeatMapPage), findsNothing);
  });
  testWidgets('홈 미리보기를 한 번 누르면 확대만 한다', (t) async {
    final s = MappedRoom();
    await t.boot(s, withMap: true);
    await t.hitControl(_seat(7, true));
    await t.tick();
    expect(find.byType(SeatMapPage), findsOneWidget);
    expect(s.reservedIds, isEmpty);
  });
  testWidgets('교체 승인 전에 선점되면 원래 좌석을 반납하지 않는다', (t) async {
    final s = _Server(active: true)..free.remove(7);
    await t.boot(s);
    await t.openSeats(false);
    await t.pair(9, 9);
    s.free.remove(9);
    await t.button('바꾸기');
    await t.tick(60);
    expect(s.calls, isEmpty);
    expect(s.held.single.seatId, 107);
  });
  for (final map in [false, true]) {
    final where = map ? '확대 도면' : '번호 목록';
    testWidgets('$where 빈자리 더블클릭은 기존 빈 후보를 건너뛰고 한 번만 예약한다', (t) async {
      final s = _Server();
      await t.boot(s, withMap: map);
      await t.openSeats(map);
      await t.tap(_seat(9, map));
      await t.tick();
      await t.pair(7, 7, map: map, mouse: true);
      await t.tick(100);
      expect(s.reservedIds, [107]);
      expect(await _saved(), ['9']);
    });
    testWidgets('$where 다른 좌석을 빠르게 누르면 두 자리 모두 순서대로 선택한다', (t) async {
      final s = _Server();
      final r = await t.boot(s, withMap: map);
      await t.openSeats(map);
      await t.pair(9, 7, map: map);
      expect(await _saved(), ['9', '7']);
      expect(r.bg.starts, 0);
      expect(s.calls, isEmpty);
    });
    testWidgets('$where 사용 중인 좌석 더블탭은 기존 우선순위로 예약한다', (t) async {
      final s = _Server();
      await t.boot(s, withMap: map);
      await t.openSeats(map);
      await t.pair(9, 7, map: map);
      await t.pair(8, 8, map: map);
      await t.tick(40);
      expect(s.reservedIds, [109]);
      expect(await _saved(), ['9', '7']);
    });
    testWidgets('$where 선택 없이 사용 중인 좌석을 두 번 누르면 그 자리만 기다린다', (t) async {
      final s = _Server();
      final r = await t.boot(s, withMap: map);
      await t.openSeats(map);
      await t.pair(8, 8, map: map, mouse: true);
      expect(r.bg.starts, 1);
      expect(s.calls, isEmpty);
      s.free.add(8);
      await t.tick(100);
      expect(s.reservedIds, [108]);
    });
  }

  testWidgets('선택 직후 다른 사용 중 좌석을 빠르게 두 번 눌러도 직전 선택이 우선한다', (t) async {
    final s = _Server();
    await t.boot(s);
    await t.openSeats(false);
    await t.tap(_seat(9, false));
    await t.pump(const Duration(milliseconds: 70));
    await t.pair(8, 8);
    expect(s.reservedIds, [109]);
    expect(await _saved(), ['9']);
  });

  testWidgets('번호가 같아도 서버 좌석 ID가 바뀌면 바로 예약하지 않는다', (t) async {
    final s = _Server();
    await t.boot(s);
    await t.openSeats(false);
    s.offset = 200;
    await t.pair(7, 7);
    expect(s.reservedIds, isEmpty);
    expect(find.textContaining('예약을 마치지 못했어요'), findsWidgets);
  });

  testWidgets('바로 예약 응답이 유실되면 실제 배정을 확인하고 중복 요청하지 않는다', (t) async {
    final s = _Server()
      ..loseReply = true
      ..grantOnReserve = makeCharge(false);
    await t.boot(s);
    await t.openSeats(false);
    await t.pair(7, 7);
    await t.tick(60);
    expect(s.reservedIds, [107]);
    expect(find.text('배정 완료!'), findsWidgets);
  });

  for (final taken in [true, false]) {
    testWidgets('빈자리 더블탭 후 ${taken ? "선점" : "거절"}되면 다른 후보나 같은 자리를 재시도하지 않는다', (
      t,
    ) async {
      final s = _Server();
      await t.boot(s);
      await t.openSeats(false);
      await t.tap(_seat(9, false));
      await t.tick();
      if (taken) {
        s.free.remove(7);
      } else {
        s.reject = true;
      }
      await t.pair(7, 7);
      await t.tick(60);
      s.free.add(7);
      s.reject = false;
      await t.tick(120);
      expect(s.reservedIds, taken ? <int>[] : [107]);
      expect(await _saved(), ['9']);
      expect(find.textContaining('좌석 예약 시작'), findsOneWidget);
    });
  }
  testWidgets('교체를 거절하면 기존 좌석을 반납하거나 새 예약을 보내지 않는다', (t) async {
    final s = _Server(active: true)..free.remove(7);
    await t.boot(s);
    await t.openSeats(false);
    await t.pair(9, 9);
    expect(s.calls, isEmpty);
    await t.button('아니요');
    await t.tick(80);
    expect(s.calls, isEmpty);
    expect(s.held.single.seatId, 107);
  });
}
