import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:lib_seat/api.dart';
import 'package:lib_seat/reservation_runner.dart';

// Only enumerate branches actually reached. The server state and client response
// deliberately diverge when a reply is lost or contradicts a successful write.
enum Reply { ok, denied, lostBefore, lostAfter, deniedAfter }

bool applied(Reply? r) =>
    [Reply.ok, Reply.lostAfter, Reply.deniedAfter].contains(r);

class _Server implements LibraryApi {
  _Server(this.confirmed, this.release, this.target, this.restore, this.stop);
  final bool confirmed;
  final Reply? release, target, restore;
  final void Function() stop;
  int? held = 7;
  int id = 700;
  int reads = 0;
  final calls = <String>[];

  @override
  Future<List<MyCharge>> myCharges() async => [
    if (held != null)
      MyCharge(
        id: id,
        seatId: held!,
        seatCode: '$held',
        roomId: 53,
        roomName: 'A',
        returnable: confirmed,
      ),
  ];
  @override
  Future<List<Seat>> seats(int roomId) async {
    if (++reads > 1) runner.stop(); // one transaction per case
    return [Seat(id: 1, code: '1', active: true, occupied: false)];
  }

  late ReservationRunner runner;
  Map<String, dynamic> reply(Reply? r) {
    if (r == Reply.lostBefore || r == Reply.lostAfter) {
      throw TimeoutException('lost');
    }
    return {'success': r == Reply.ok, 'code': 'denied', 'message': 'rejected'};
  }

  Future<Map<String, dynamic>> drop(String kind, int charge) async {
    calls.add(kind);
    if (charge != id) throw StateError('wrong charge');
    stop();
    if (applied(release)) held = null;
    return reply(release);
  }

  @override
  Future<Map<String, dynamic>> cancelCharge(int chargeId) =>
      drop('cancel', chargeId);
  @override
  Future<Map<String, dynamic>> returnCharge(int chargeId) =>
      drop('return', chargeId);
  @override
  Future<Map<String, dynamic>> reserve(int seatId) async {
    calls.add('reserve$seatId');
    if (held != null) return {'success': false, 'message': 'already assigned'};
    final r = seatId == 1 ? target : restore;
    if (applied(r)) {
      held = seatId;
      id++;
    }
    return reply(r);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('좌석 교체의 분기별 서버 상태와 앱 결과를 대조한다', () async {
    final rows = <Map<String, dynamic>>[];
    for (final confirmed in [false, true]) {
      for (final consent in [false, true]) {
        for (final stop in consent ? [false, true] : [false]) {
          for (final Reply? release
              in consent ? Reply.values.take(4) : <Reply?>[null]) {
            for (final Reply? target
                in applied(release) ? Reply.values : <Reply?>[null]) {
              for (final Reply? restore
                  in target != null && !applied(target)
                      ? Reply.values
                      : <Reply?>[null]) {
                late _Server api;
                api = _Server(confirmed, release, target, restore, () {
                  if (stop) api.runner.stop();
                });
                api.runner = ReservationRunner(
                  roomId: 53,
                  wanted: ['1'],
                  api: api,
                  login: () async => api,
                  policy: const RunPolicy(
                    interval: Duration(milliseconds: 1),
                    maxReserveFailures: 1,
                    maxSwapAttempts: 1,
                  ),
                  replaceExisting: true,
                  confirmReplace: (_, _) async => consent,
                  onLog: (_) {},
                  onStatus: (_) {},
                );
                final out = await api.runner.run().timeout(
                  const Duration(seconds: 2),
                );
                final expectedSeat = !applied(release)
                    ? 7
                    : applied(target)
                    ? 1
                    : applied(restore)
                    ? 7
                    : null;
                final expectedCalls = [
                  if (consent) confirmed ? 'return' : 'cancel',
                  if (applied(release)) 'reserve1',
                  if (restore != null) 'reserve7',
                ];
                final result = switch (out) {
                  Reserved() => 'new',
                  ReplaceFailed(:final restored) =>
                    restored ? 'restored' : 'lost',
                  Stopped() || ReserveRejected() => 'unchanged',
                  _ => out.runtimeType.toString(),
                };
                final expectResult = !applied(release)
                    ? 'unchanged'
                    : applied(target)
                    ? 'new'
                    : applied(restore)
                    ? 'restored'
                    : 'lost';
                final expected =
                    '$expectResult / $expectedSeat / ${expectedCalls.join(",")}';
                final actual = '$result / ${api.held} / ${api.calls.join(",")}';
                rows.add({
                  'id': 'S${rows.length + 1}',
                  'confirmed': confirmed,
                  'consent': consent,
                  'stopDuringRelease': consent ? stop : null,
                  'release': release?.name,
                  'target': target?.name,
                  'restore': restore?.name,
                  'expected': expected,
                  'actual': actual,
                  'pass': actual == expected,
                });
              }
            }
          }
        }
      }
    }
    const path = String.fromEnvironment('SWAP_REPORT');
    if (path.isNotEmpty) {
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync(const JsonEncoder.withIndent('  ').convert(rows));
    }
    final failed = rows.where((r) => r['pass'] == false).toList();
    expect(rows.length, 114);
    expect(failed.length, 0, reason: '${failed.take(4).toList()}');
  });
}
