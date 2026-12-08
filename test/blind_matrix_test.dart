import 'dart:async';
import 'dart:convert';
import 'dart:io';
// Locked by flutter_test. No external packages are installed by this suite.
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lib_seat/api.dart';
import 'package:lib_seat/auto_renewer.dart';
import 'package:lib_seat/reservation_runner.dart';
import 'package:lib_seat/seat_keeper.dart';

typedef J = Map<String, dynamic>;
const bits = [false, true];
const replies = ['ok', 'deny', 'dropBefore', 'dropAfter'];
const policy = RunPolicy(
  interval: Duration(seconds: 5),
  maxSwapAttempts: 1,
  maxReserveFailures: 1,
);
Duration ms(int n) => Duration(milliseconds: n);
MyCharge charge(
  int seat, {
  int? id,
  bool active = false,
  int room = 1,
  int? minutes,
  bool? can,
  List<String> methods = const [],
}) => MyCharge(
  id: id ?? seat + 10,
  seatId: seat,
  seatCode: '$seat',
  roomId: room,
  roomName: 'room',
  returnable: active,
  remainingMinutes: minutes,
  renewable: can,
  arrivalMethods: methods,
);
bool committed(String reply) => reply == 'ok' || reply == 'dropAfter';

class Server extends Fake implements LibraryApi {
  Server(this.f);
  final FakeAsync f;
  DateTime now() => DateTime.utc(2030).add(f.elapsed);
  MyCharge? held;
  final trace = <String>[], writes = <String>[], events = <String>[];
  final repliesByOp = <String, String>{};
  bool free = true, gate = true, targetGone = false;
  void Function(String)? hook;
  void call(String op) {
    trace.add('${f.elapsed.inMilliseconds} $op');
    hook?.call(op);
  }

  @override
  Future<List<MyCharge>> myCharges() async {
    call('mine');
    return [?held];
  }

  @override
  Future<List<Seat>> seats(int roomId) async {
    call('seats');
    return [
      for (final i in [2, 1])
        Seat(
          id: i,
          code: '$i',
          active: true,
          occupied:
              !free ||
              (targetGone && i == 1) ||
              (held?.roomId == roomId && held?.seatId == i),
        ),
    ];
  }

  Future<J> write(String op, void Function() apply) async {
    writes.add(op);
    call(op);
    final r = repliesByOp[op] ?? 'ok';
    if (committed(r)) apply();
    if (r.startsWith('drop')) throw TimeoutException(r);
    return {'success': r == 'ok', 'message': r};
  }

  @override
  Future<J> reserve(int seatId) => write('book$seatId', () {
    if (held != null) throw StateError('occupied');
    held = charge(seatId, id: 100 + seatId);
  });
  @override
  Future<J> cancelCharge(int chargeId) => release('cancel', chargeId);
  @override
  Future<J> returnCharge(int chargeId) => release('return', chargeId);
  Future<J> release(String op, int id) => write('$op$id', () {
    if (held?.id != id) throw StateError('stale');
    held = null;
  });
  @override
  Future<bool> checkArrival(int roomId, String method) async {
    call('gate');
    return gate;
  }

  int renewals = 0;
  @override
  Future<J> renewCharge(int chargeId) => write('renew$chargeId', () {
    if (held?.id != chargeId) throw StateError('stale');
    renewals++;
  });
  Future<LibraryApi> signIn() async {
    call('login');
    return this;
  }

  void log(String s) => trace.add(s);
  SeatRenewer renew({bool wait = false}) => SeatRenewer(
    policy: const RenewPolicy(),
    login: signIn,
    onLog: log,
    onStatus: (_) {},
    onEvent: (e) => events.add(e.kind.name),
    now: now,
    waitForSeat: () => wait,
  );
  SeatKeeper keep(int end, bool cancel, [void Function()? wake]) => SeatKeeper(
    roomId: 1,
    wanted: ['1'],
    runPolicy: policy,
    login: signIn,
    onLog: log,
    onStatus: (_) {},
    onEvent: (e) => events.add(e.kind.name),
    now: now,
    endAt: now().add(ms(end)),
    cancelAtEnd: cancel,
    onSeatChanged: wake,
  );
}

Iterable<J> product(Map<String, List<dynamic>> axes, [J row = const {}]) sync* {
  if (axes.isEmpty) {
    yield row;
    return;
  }
  final key = axes.keys.first;
  for (final v in axes[key]!) {
    yield* product({...axes}..remove(key), {...row, key: v});
  }
}

typedef Result = ({J expected, J actual});
Result compare(J expected, J actual) => (expected: expected, actual: actual);
String describeRun(RunOutcome? o) => switch (o) {
  Reserved() => 'booked',
  KeepingSeat() => 'kept',
  Stopped() => 'stop',
  ReplaceFailed(:final restored) => restored ? 'restored' : 'lost',
  ReserveRejected() => 'denied',
  _ => '$o',
};

// One exchange. A released seat must be accounted for even if a reply is lost.
// A verified empty account after a failed exchange should trigger recovery.
Result swap(Server s, J p) {
  final f = s.f;
  final active = p['active'] as bool;
  final release = '${active ? 'return' : 'cancel'}12';
  final String a = p['release'],
      b = p['target'],
      c = p['restore'],
      stop = p['stop'];
  s.held = charge(2, active: active);
  s.repliesByOp.addAll({release: a, 'book1': b, 'book2': c});
  late ReservationRunner r;
  r = ReservationRunner(
    roomId: 1,
    wanted: ['1', '2'],
    policy: policy,
    login: s.signIn,
    onLog: s.log,
    onStatus: (_) {},
    now: s.now,
    replaceExisting: true,
    confirmReplace: (_, _) async => true,
  );
  s.hook = (op) {
    if (op == stop || (op == release && stop == 'release')) r.stop();
  };
  RunOutcome? out;
  r.run().then((v) => out = v);
  f.flushMicrotasks();
  // Sample before another polling cycle. Stop only to drain pending timers.
  final status = describeRun(out);
  r.stop();
  f.flushMicrotasks();
  final released = committed(a), won = committed(b), back = committed(c);
  final expectedOps = [
    if (stop != 'seats') release,
    if (stop != 'seats' && released) 'book1',
    if (stop != 'seats' && released && !won) 'book2',
  ];
  final end = stop == 'seats'
      ? 'stop'
      : !released
      ? 'denied'
      : won
      ? 'booked'
      : back
      ? 'restored'
      : 'lost';
  return compare(
    {
      'writes': expectedOps,
      'seat': stop == 'seats' || !released
          ? 2
          : won
          ? 1
          : back
          ? 2
          : null,
      'end': end,
    },
    {
      'writes': s.writes,
      'seat': s.held?.seatId,
      'end': status == 'null' ? 'pending' : status,
    },
  );
}

Result renewal(Server s, J p) {
  final f = s.f;
  final bool active = p['active'];
  final bool? can = p['can'];
  final int? m = p['minutes'];
  final String reply = p['reply'], gate = p['gate'], stop = p['stop'];
  s.held = charge(
    1,
    active: active,
    can: can,
    minutes: m,
    methods: switch (gate) {
      'auto' => ['AUTO', 'GATE'],
      'none' => [],
      _ => ['GATE'],
    },
  );
  s.gate = gate != 'deny';
  s.repliesByOp['renew11'] = reply;
  final r = s.renew();
  s.hook = (op) {
    if (op == stop) r.stop();
  };
  RenewOutcome? out;
  r.run().then((v) => out = v);
  f.flushMicrotasks();
  r.stop();
  f.flushMicrotasks();
  final due =
      (m == null ? can == true : m <= 30) &&
      (can == true || (active && can == null));
  final check = due && stop != 'mine' && ['allow', 'deny'].contains(gate);
  final attempt =
      due && stop != 'mine' && gate != 'deny' && !(check && stop == 'gate');
  final report = attempt && stop != 'renew11';
  return compare(
    {
      'gate': check,
      'writes': [if (attempt) 'renew11'],
      'events': [
        if (report)
          reply == 'ok' ? 'renewed' : 'failed'
        else if (check && gate == 'deny' && stop != 'gate')
          'failed',
      ],
      'commits': attempt && committed(reply) ? 1 : 0,
      'end': 'stopped',
    },
    {
      'gate': s.trace.any((v) => v.endsWith(' gate')),
      'writes': s.writes,
      'events': s.events,
      'commits': s.renewals,
      'end': out?.reason.name,
    },
  );
}

Result deadline(Server s, J p) {
  final f = s.f;
  final bool cancel = p['cancel'], stop = p['stop'];
  final String initial = p['initial'], change = p['change'], reply = p['reply'];
  final fresh = initial == 'fresh';
  if (!fresh) s.held = charge(1, active: initial == 'active');
  final id = fresh ? 101 : 11;
  s.repliesByOp['cancel$id'] = reply;
  final end = p['end'] as int;
  final k = s.keep(end, cancel);
  KeepOutcome? out;
  k.run().then((v) => out = v);
  f.elapse(ms(end - 1));
  switch (change) {
    case 'active':
      s.held = charge(1, id: id, active: true);
    case 'otherId':
      s.held = charge(1, id: 999);
    case 'gone':
      s.held = null;
  }
  if (stop) k.stop();
  f.elapse(ms(2));
  final should = cancel && !stop && initial != 'active' && change == 'same';
  return compare(
    {
      'writes': [if (fresh) 'book1', if (should) 'cancel$id'],
      'end': stop ? 'stopped' : 'timeUp',
      'confirmed': should && reply == 'ok',
    },
    {
      'writes': s.writes,
      'end': out?.reason.name,
      'confirmed': out?.cancelledAtEnd,
    },
  );
}

// An empty account is watched by both engines. After acquisition, check-in
// becomes visible before the keeper polls. Its callback wakes the renewer.
Result joint(Server s, J p) {
  final f = s.f;
  final bool active = p['active'],
      wake = p['wake'],
      stop = p['stop'],
      external = p['external'];
  final r = s.renew(wait: true);
  final duringPoll = p['duringPoll'] == true;
  final end = duringPoll ? 64000 : 4000;
  final k = s.keep(end, false, wake ? r.nudge : null);
  if (external) {
    var listed = false;
    s.hook = (op) {
      if (op == 'seats') listed = true;
      if (listed && op == (duringPoll ? 'seats' : 'mine')) {
        s.held = charge(1);
        s.hook = null;
      }
    };
  }
  RenewOutcome? ro;
  KeepOutcome? ko;
  r.run().then((v) => ro = v);
  k.run().then((v) => ko = v);
  f.elapse(ms(200));
  final id = external ? 11 : 101;
  s.held = charge(1, id: id, active: active, minutes: 30);
  if (stop) r.stop();
  f.elapse(ms(end + 100));
  r.stop();
  f.flushMicrotasks();
  return compare(
    {
      'writes': [
        if (!external) 'book1',
        if (wake && active && !stop) 'renew$id',
      ],
      'keep': 'timeUp',
      'renew': 'stopped',
    },
    {'writes': s.writes, 'keep': ko?.reason.name, 'renew': ro?.reason.name},
  );
}

Result entry(Server s, J p) {
  final f = s.f;
  final String held = p['held'], fault = p['fault'];
  final bool consent = p['consent'], free = p['free'];
  s.free = free;
  if (held != 'none') {
    s.held = charge(held == 'second' ? 2 : 1, room: held == 'other' ? 2 : 1);
  }
  var first = true;
  final r = ReservationRunner(
    roomId: 1,
    wanted: ['1', '2'],
    policy: policy,
    login: () async {
      if (first) {
        first = false;
        if (fault == 'badLogin') throw LoginException('bad');
        if (fault == 'expired') throw SessionException('expired');
      }
      return s.signIn();
    },
    onLog: s.log,
    onStatus: (_) {},
    now: s.now,
    replaceExisting: true,
    confirmReplace: (_, _) async => consent,
    isEnvironmentAlive: () async => fault != 'lost',
  );
  RunOutcome? out;
  r.run().then((v) => out = v);
  f.flushMicrotasks();
  r.stop();
  f.flushMicrotasks();
  final end = fault == 'lost'
      ? 'EnvironmentLost'
      : fault == 'badLogin'
      ? 'LoginRejected'
      : held == 'best'
      ? 'kept'
      : (!consent && held != 'none') || !free
      ? 'stop'
      : 'booked';
  return compare(
    {
      'end': end,
      'writes': [
        if (end == 'booked') ...[
          if (held != 'none') 'cancel${held == 'second' ? 12 : 11}',
          'book1',
        ],
      ],
    },
    {
      'end': out is EnvironmentLost || out is LoginRejected
          ? out.runtimeType.toString()
          : describeRun(out),
      'writes': s.writes,
    },
  );
}

// Default retry limits. The target disappears after the first exchange.
// The original seat remains available for a compensating request.
Result recovery(Server s, J p) {
  final f = s.f;
  final bool stop = p['stop'], active = p['active'];
  final String fault = p['fault'];
  final op = active ? 'return12' : 'cancel12';
  s.held = charge(2, active: active);
  if (fault == 'releaseLost') s.repliesByOp[op] = 'dropAfter';
  s.repliesByOp['book1'] = fault == 'targetLost' ? 'dropBefore' : 'deny';
  if (fault == 'restoreLost') s.repliesByOp['book2'] = 'dropAfter';
  final r = ReservationRunner(
    roomId: 1,
    wanted: ['1'],
    policy: const RunPolicy(interval: Duration(seconds: 5)),
    login: s.signIn,
    onLog: s.log,
    onStatus: (_) {},
    now: s.now,
    replaceExisting: true,
    confirmReplace: (_, _) async => true,
  );
  s.hook = (v) {
    if (v == op) {
      s.targetGone = true;
      if (stop) r.stop();
    }
  };
  RunOutcome? out;
  r.run().then((v) => out = v);
  f.elapse(const Duration(minutes: 2));
  r.stop();
  f.flushMicrotasks();
  final incorrect =
      out is ReplaceFailed &&
      !(out as ReplaceFailed).restored &&
      s.held?.seatId == 2;
  return compare(
    {'seat': 2, 'falseLoss': false},
    {'seat': s.held?.seatId, 'falseLoss': incorrect},
  );
}

void main() {
  test('independent finite matrices', () {
    final rows = <J>[];
    void suite(
      String name,
      Map<String, List<dynamic>> axes,
      Result Function(Server, J) run, {
      String? Function(J)? exclude,
    }) {
      for (final p in product(axes)) {
        final row = <String, dynamic>{
          'id': '$name-${rows.length + 1}',
          'suite': name,
          'input': p,
        };
        rows.add(row);
        final why = exclude?.call(p);
        if (why != null) {
          row.addAll({'status': 'impossible', 'reason': why});
          continue;
        }
        try {
          fakeAsync((f) {
            final s = Server(f);
            final result = run(s, p);
            row.addAll({
              'expected': result.expected,
              'actual': result.actual,
              'trace': s.trace,
              'events': s.events,
              'status': jsonEncode(result.expected) == jsonEncode(result.actual)
                  ? 'pass'
                  : 'fail',
            });
            if (f.pendingTimers.isNotEmpty) {
              throw StateError('undrained timers');
            }
          });
        } catch (e, st) {
          row.addAll({'status': 'unexecuted', 'reason': '$e\n$st'});
        }
      }
    }

    suite('entry', {
      'held': ['none', 'best', 'second', 'other'],
      'fault': ['ok', 'badLogin', 'expired', 'lost'],
      'consent': bits,
      'free': bits,
    }, entry);
    suite('swap', {
      'active': bits,
      'release': replies,
      'target': replies,
      'restore': replies,
      'stop': ['none', 'seats', 'release'],
    }, swap);
    suite('renew', {
      'active': bits,
      'can': [null, false, true],
      'minutes': [null, 0, 29, 30, 31],
      'gate': ['none', 'auto', 'allow', 'deny'],
      'reply': replies,
      'stop': ['none', 'mine', 'gate', 'renew11'],
    }, renewal);
    suite(
      'deadline',
      {
        'initial': ['fresh', 'pending', 'active'],
        'change': ['same', 'active', 'otherId', 'gone'],
        'end': [1000, 3000],
        'cancel': bits,
        'stop': bits,
        'reply': replies,
      },
      deadline,
      exclude: (p) => p['initial'] == 'active' && p['change'] == 'active'
          ? 'A transition from pending to active requires pending at start.'
          : null,
    );
    suite('joint', {
      'active': bits,
      'wake': bits,
      'stop': bits,
      'external': bits,
    }, joint);
    suite('recovery', {
      'active': bits,
      'stop': bits,
      'fault': ['deny', 'releaseLost', 'targetLost', 'restoreLost'],
    }, recovery);
    suite('periodic', {
      'active': bits,
      'wake': bits,
      'stop': bits,
      'external': [true],
      'duringPoll': [true],
    }, joint);
    final counts = <String, int>{};
    for (final row in rows) {
      counts.update(
        '${row['suite']}/${row['status']}',
        (n) => n + 1,
        ifAbsent: () => 1,
      );
    }
    if (const bool.fromEnvironment('MATRIX_REPORT')) {
      final dir = Directory('qa/matrix')..createSync(recursive: true);
      final file = File(
        '${dir.path}/run-${DateTime.now().toUtc().microsecondsSinceEpoch}.json',
      );
      file.createSync(exclusive: true);
      file.writeAsStringSync(
        jsonEncode({'counts': counts, 'rows': rows}),
        encoding: utf8,
      );
      // ignore: avoid_print
      print('${file.path} $counts');
    }
    final errors = rows
        .where((r) => ['fail', 'unexecuted'].contains(r['status']))
        .toList();
    expect(
      errors.length,
      0,
      reason: '$counts. First mismatches: ${errors.take(2).toList()}',
    );
  });
}
