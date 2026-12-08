import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:lib_seat/api.dart';
import 'package:lib_seat/reservation_runner.dart';

const ok = <String, dynamic>{'success': true};
final old = MyCharge(
  id: 70,
  seatId: 7,
  seatCode: '7',
  roomId: 1,
  roomName: 'R',
  returnable: true,
);
Seat target([bool busy = false]) =>
    Seat(id: 8, code: '8', active: true, occupied: busy);

class Fake implements LibraryApi {
  List<MyCharge> mine = [old];
  Seat next = target();
  final writes = <String>[];
  Future<void> Function()? releasing;
  Future<Map<String, dynamic>> Function(int)? booking;
  int checks = 0;
  void Function()? reading;
  @override
  Future<List<MyCharge>> myCharges() async {
    reading?.call();
    return mine;
  }

  @override
  Future<List<Seat>> seats(int roomId) async {
    checks++;
    return [next];
  }

  @override
  Future<Map<String, dynamic>> returnCharge(int chargeId) async {
    writes.add('return $chargeId');
    await releasing?.call();
    mine = [];
    return ok;
  }

  @override
  Future<Map<String, dynamic>> reserve(int seatId) async {
    writes.add('reserve $seatId');
    return await booking?.call(seatId) ?? ok;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ReservationRunner runner(
  Fake f, {
  Future<bool> Function(MyCharge, int)? ask,
  int limit = 3,
  Future<bool> Function()? alive,
}) => ReservationRunner(
  roomId: 1,
  isEnvironmentAlive: alive,
  wanted: ['8'],
  api: f,
  login: () async => f,
  replaceExisting: true,
  confirmReplace: ask ?? (_, _) async => true,
  policy: RunPolicy(
    interval: Duration.zero,
    maxSwapAttempts: 1,
    maxReserveFailures: limit,
  ),
  onLog: (_) {},
  onStatus: (_) {},
);
void main() {
  test('F1 unknown occupancy cannot produce a vacant seat', () {
    expect(
      () => Seat.fromJson({'id': 8, 'code': '8', 'isActive': true}),
      throwsA(isA<TypeError>()),
    );
  });
  test(
    'F2 stop twice while return pending still starts a new reservation',
    () async {
      final f = Fake(), entered = Completer<void>(), resume = Completer<void>();
      f.releasing = () {
        entered.complete();
        return resume.future;
      };
      final r = runner(f);
      final result = r.run();
      await entered.future;
      r.stop();
      r.stop();
      resume.complete();
      expect(await result, isA<Reserved>());
      expect(f.writes, ['return 70', 'reserve 8']);
    },
  );
  for (final change in ['busy', 'charge', 'unchanged']) {
    test('F3 recheck candidate and charge after consent ($change)', () async {
      final f = Fake()..mine = [];
      f.reading = () {
        if (f.checks == 1 && f.mine.isEmpty) f.mine = [old];
      };
      final entered = Completer<void>(), resume = Completer<bool>();
      var rounds = 0;
      final result = runner(
        f,
        alive: () async => rounds++ == 0,
        ask: (_, _) {
          entered.complete();
          return resume.future;
        },
      ).run();
      await entered.future;
      if (change == 'busy') f.next = target(true);
      if (change == 'charge') {
        f.mine = [
          MyCharge(
            id: 71,
            seatId: 7,
            seatCode: '7',
            roomId: 1,
            roomName: 'R',
            returnable: true,
          ),
        ];
      }
      resume.complete(true);
      if (change == 'unchanged') {
        expect(await result, isA<Reserved>());
        expect(f.writes, ['return 70', 'reserve 8']);
      } else {
        expect(await result, isA<EnvironmentLost>());
        expect(f.writes, isEmpty);
      }
    });
  }
  test('F4 timeout after release triggers restoration', () async {
    final f = Fake();
    f.booking = (id) async {
      if (id == 8) throw TimeoutException('lost');
      return {'success': false};
    };
    expect(await runner(f, limit: 1).run(), isA<ReplaceFailed>());
    expect(f.writes, ['return 70', 'reserve 8', 'reserve 7']);
  });
  test('F5 expired session after release keeps restoration path', () async {
    final f = Fake();
    f.booking = (_) async => f.writes.length == 2
        ? {'code': 'error.authentication.needLogin'}
        : {'success': false};
    expect(await runner(f, limit: 1).run(), isA<ReplaceFailed>());
    expect(f.writes, ['return 70', 'reserve 8', 'reserve 8', 'reserve 7']);
  });
  test(
    'F6 recognize restored seat when only acknowledgement times out',
    () async {
      final f = Fake();
      f.booking = (id) async {
        if (id == 8) return {'success': false};
        f.mine = [
          MyCharge(
            id: 71,
            seatId: 7,
            seatCode: '7',
            roomId: 1,
            roomName: 'R',
            returnable: false,
          ),
        ];
        throw TimeoutException('ack lost');
      };
      final result = await runner(f).run() as ReplaceFailed;
      expect(result.restored, isTrue);
      expect(f.mine.single.seatCode, '7');
    },
  );
  test('F7 no further write until charge reads recover', () async {
    final f = Fake()..mine = [];
    var failures = 0;
    f.reading = () {
      if (f.writes.isNotEmpty && failures++ < 4) {
        throw ApiException('broken charge list');
      }
    };
    f.booking = (_) async {
      if (f.writes.length == 1) throw TimeoutException('ack lost');
      expect(failures, greaterThan(4));
      return ok;
    };
    expect(await runner(f).run(), isA<Reserved>());
    expect(f.writes, ['reserve 8', 'reserve 8']);
  });
}
