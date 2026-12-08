import 'dart:async';
import 'dart:convert';
import 'dart:io';
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lib_seat/api.dart';
import 'package:lib_seat/seat_keeper.dart';
import 'package:lib_seat/reservation_runner.dart';
import 'blind_matrix_test.dart' show Server, bits, charge;

class _Library extends Server {
  _Library(
    super.f,
    this.scenario,
    this.taken,
    this.disconnect,
    this.lost,
    this.confirm,
  );
  final String scenario;
  final bool taken, disconnect, lost, confirm;
  int sessions = 0, queries = 0, bookings = 0;
  final actions = <String>[];
  void mark(String what) => actions.add('${f.elapsed.inSeconds}s $what');
  @override
  Future<LibraryApi> signIn() async {
    sessions++;
    mark('login');
    return this;
  }

  @override
  Future<List<Seat>> seats(int roomId) async {
    if (queries++ == 0 && disconnect) throw SessionException('expired');
    targetGone = taken;
    return super.seats(roomId);
  }

  @override
  Future<Map<String, dynamic>> renewCharge(int chargeId) async {
    mark('renew $chargeId');
    final ok = scenario == 'insideOK';
    if (ok) held = charge(1, active: true, minutes: 240);
    return {'success': ok};
  }

  void assign(int seat, int id, bool active, int minutes) {
    final ttl = Duration(minutes: minutes);
    held = MyCharge(
      id: id,
      seatId: seat,
      seatCode: '$seat',
      roomId: 1,
      roomName: 'R',
      returnable: active,
      remainingMinutes: active ? minutes : null,
      checkinExpiry: active ? null : now().add(ttl),
    );
    if (!active) {
      Timer(ttl, () {
        if (held?.id == id) {
          mark('expired $id');
          held = null;
        }
      });
    }
  }

  @override
  Future<Map<String, dynamic>> reserve(int seatId) async {
    mark('reserve $seatId');
    if (held != null || taken && seatId == 1) {
      throw StateError('duplicate or busy');
    }
    bookings++;
    assign(seatId, 100 + bookings, confirm, confirm ? 240 : 30);
    if (lost) throw TimeoutException('reply lost');
    return {'success': true};
  }

  @override
  Future<Map<String, dynamic>> cancelCharge(int id) async {
    mark('cancel $id');
    return super.cancelCharge(id);
  }
}

void main() {
  test('관내 만료·외출·미확정에서 재배정과 종료까지 모든 설정 조합', () {
    final rows = <Map<String, dynamic>>[];
    for (final scene in ['insideOK', 'insideDenied', 'outside', 'pending']) {
      for (final renew in bits) {
        for (final taken in bits) {
          for (final disconnect in bits) {
            for (final lost in bits) {
              for (final confirm in bits) {
                for (final ending in ['manual', 'keep', 'cancel']) {
                  fakeAsync((f) {
                    final s = _Library(
                      f,
                      scene,
                      taken,
                      disconnect,
                      lost,
                      confirm,
                    );
                    final inside = scene.startsWith('inside');
                    final retained = scene == 'insideOK' && renew;
                    final expiry = Duration(
                      minutes: inside
                          ? 1
                          : scene == 'outside'
                          ? 60
                          : 30,
                    );
                    s.assign(
                      1,
                      11,
                      scene != 'pending',
                      inside
                          ? 1
                          : scene == 'outside'
                          ? 180
                          : 30,
                    );
                    if (scene != 'pending') {
                      Timer(expiry, () {
                        if (s.held?.remainingMinutes != 240) {
                          s.mark('expired 11');
                          s.held = null;
                        }
                      });
                    }
                    final r = s.renew(wait: true);
                    final finish = expiry + const Duration(minutes: 33);
                    final k = SeatKeeper(
                      roomId: 1,
                      wanted: ['1', '2'],
                      api: s,
                      login: s.signIn,
                      runPolicy: const RunPolicy(
                        interval: Duration(seconds: 2),
                      ),
                      now: s.now,
                      endAt: ending == 'manual' ? null : s.now().add(finish),
                      cancelAtEnd: ending == 'cancel',
                      onSeatChanged: renew ? r.nudge : null,
                      onLog: (_) {},
                      onStatus: (_) {},
                      onEvent: (_) {},
                    );
                    KeepOutcome? outcome;
                    if (renew) r.run();
                    k.run().then((v) => outcome = v);
                    f.elapse(finish);
                    k.stop();
                    r.stop();
                    f.flushMicrotasks();
                    final count = retained
                        ? 0
                        : confirm
                        ? 1
                        : 2;
                    final cancel = !retained && !confirm && ending == 'cancel';
                    final dest = taken ? 2 : 1;
                    final expected = {
                      'renew': inside && renew ? 1 : 0,
                      'book': count,
                      'login':
                          (renew ? 1 : 0) + (!retained && disconnect ? 1 : 0),
                      'seat': cancel
                          ? null
                          : retained
                          ? 1
                          : dest,
                      'cancel': cancel,
                      'end': ending == 'manual' ? 'stopped' : 'timeUp',
                    };
                    final actual = {
                      'renew': s.actions
                          .where((a) => a.contains(' renew '))
                          .length,
                      'book': s.bookings,
                      'login': s.sessions,
                      'seat': s.held?.seatId,
                      'cancel': outcome?.cancelledAtEnd,
                      'end': outcome?.reason.name,
                    };
                    final pass = jsonEncode(expected) == jsonEncode(actual);
                    rows.add({
                      'id': 'life-${rows.length + 1}',
                      'suite': 'life',
                      'input': {
                        'scene': scene,
                        'renew': renew,
                        'taken': taken,
                        'disconnect': disconnect,
                        'lost': lost,
                        'confirm': confirm,
                        'ending': ending,
                      },
                      'expected': expected,
                      'actual': actual,
                      'trace': s.actions,
                      'status': pass ? 'pass' : 'fail',
                    });
                  });
                }
              }
            }
          }
        }
      }
    }
    const path = String.fromEnvironment('LIFE_REPORT');
    if (path.isNotEmpty) {
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(rows));
    }
    expect(rows, hasLength(384));
    final failed = rows.where((r) => r['status'] == 'fail');
    expect(failed.length, 0, reason: failed.take(2).toString());
  });
}
