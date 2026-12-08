import 'dart:async';

import 'package:dio/dio.dart';

import 'api.dart';
import 'reservation_runner.dart' show LoginFn;

// 자동 연장 루프. 예약 루프와 따로 돌면서 내 좌석의 남은 시간을 지켜보다가, 종료 30분 전이 되면 연장을 요청한다.
// Flutter 에 의존하지 않는 순수 Dart 라서 가짜 서버로 시험할 수 있다.
//
// 지키는 규칙
//  - 홈페이지와 같은 순서로 연장한다: (도서관에 와 있는지 확인) → 연장 요청. 확인 방법에 GATE 가 있으면 서버에 확인하고,
//    AUTO 거나 이 앱이 못 하는 방법(GPS, 비콘, NFC)뿐이면 확인 없이 연장을 요청해서 서버가 판단하게 둔다.
//  - **이용 종료 [RenewPolicy.threshold] 전이 될 때까지는 서버에 내 좌석을 다시 묻지 않는다.** 시작할 때 한 번 남은 시간을 읽고,
//    연장할 시각까지 쉰 뒤에 다시 읽는다. 쉬는 동안에는 백그라운드 서비스가 살아 있는지만 (서버가 아니라 기기에서) 본다.
//  - 연장이 실패하면(도서관 밖, 서버 거절, 연결 오류 모두) [RenewPolicy.retryAfter] 뒤에 다시 시도한다. 남은 시간이 있는 동안 계속.
//  - 방금 연장한 좌석은 서버 값이 바뀔 때까지 [RenewPolicy.afterRenew] 동안 다시 연장하지 않는다 (연장 횟수는 제한이 있다).
//  - 학번/비밀번호가 거절되면 재시도 없이 멈춘다. 로그인이 풀린 경우에만 다시 로그인한다 (예약 루프와 같은 규칙).
//  - 갖고 있는 좌석이 없으면: 예약 루프가 아직 좌석을 노리는 중이면 기다리고, 아니면 끝낸다 ([SeatRenewer.waitForSeat]).
//  - 한 인스턴스는 한 번만 실행된다. 중지는 대기 중에도 즉시 먹는다.

/// 자동 연장 시간표.
class RenewPolicy {
  const RenewPolicy({
    this.threshold = const Duration(minutes: 30),
    this.retryAfter = const Duration(minutes: 5),
    this.maxPoll = const Duration(minutes: 15),
    this.minPoll = const Duration(seconds: 30),
    this.minuteLength = const Duration(minutes: 1),
    this.seatWait = const Duration(minutes: 15),
    this.confirmGap = const Duration(seconds: 5),
    this.afterRenew = const Duration(minutes: 10),
    this.errorBackoff = const Duration(seconds: 15),
    this.maxErrorBackoff = const Duration(minutes: 1),
    this.giveUpAfter = const Duration(hours: 2),
    this.maxQuickRelogins = 1,
    this.reloginCooldown = const Duration(minutes: 5),
  });

  /// 남은 시간이 이 이하가 되면 연장한다 (분 단위로 비교).
  final Duration threshold;

  /// 연장이 실패했을 때 다시 시도하기까지 기다리는 시간.
  final Duration retryAfter;

  /// [maxPoll]: 오래 쉬는 동안 백그라운드 서비스가 살아 있는지 기기에서 확인하는 간격 (서버에는 묻지 않는다), 그리고 좌석이 없고
  /// 예약 루프가 노리는 중일 때 다시 조회하는 간격. [minPoll]: 연장 직후 등 다시 조회하기까지의 최소 간격.
  /// 아직 때가 아니면 남은 시간으로 계산한 연장 시각까지 서버에 묻지 않고 쉰다.
  final Duration maxPoll;
  final Duration minPoll;

  /// 서버가 알려 주는 "남은 시간 1분"의 실제 길이. 실제 앱은 1분이고, 시험에서만 짧게 줄여 연장 시각까지의 대기를 빠르게 한다.
  final Duration minuteLength;

  /// 좌석이 없고 예약 루프가 좌석을 노리는 중일 때 다시 조회하는 간격. 예약 루프가 좌석을 받으면 [SeatRenewer.nudge] 로 바로 깨우므로 길어도 된다.
  final Duration seatWait;

  /// 좌석이 없다고 나온 뒤 정말 없는지 한 번 더 확인하기까지의 간격 (방금 예약한 좌석이 목록에 늦게 뜰 수 있다).
  final Duration confirmGap;

  /// 연장에 성공한 뒤 같은 좌석을 다시 연장하지 않는 시간.
  final Duration afterRenew;

  /// 서버 조회 오류가 이어질 때 간격(2배씩 늘어 상한까지)과, 오류만 이만큼 계속되면 포기하는 시간.
  final Duration errorBackoff;
  final Duration maxErrorBackoff;
  final Duration giveUpAfter;

  /// 다시 로그인을 연달아 해 볼 수 있는 횟수. 넘으면 [reloginCooldown] 마다 한 번만 시도한다.
  final int maxQuickRelogins;
  final Duration reloginCooldown;
}

/// 자동 연장이 끝난 이유.
enum RenewEndReason {
  /// 사용자가 멈췄다.
  stopped,

  /// 학번/비밀번호가 거절됐다.
  loginRejected,

  /// 서버가 오랫동안 응답하지 않았다.
  serverUnavailable,

  /// 시작했는데 갖고 있는 좌석이 없다 (좌석을 노리는 예약 루프도 없을 때).
  noSeat,

  /// 좌석 이용이 끝났다 (반납, 시간 종료).
  seatEnded,

  /// 백그라운드 서비스가 끝났다.
  environmentLost,

  /// 예상하지 못한 오류.
  crashed,
}

class RenewOutcome {
  const RenewOutcome(
    this.reason, {
    this.message = '',
    this.renewed = 0,
    this.lastSeat,
    this.failing = false,
    this.downFor,
    this.error,
  });

  final RenewEndReason reason;

  /// 사유 설명 (로그인 거절 메시지, 마지막 서버 오류, 마지막 연장 실패 이유 등).
  final String message;

  /// 이번 실행에서 연장에 성공한 횟수.
  final int renewed;

  /// 마지막으로 본 내 좌석.
  final MyCharge? lastSeat;

  /// 끝날 때 연장이 실패하던 중이었는지 (연장하지 못한 채 좌석이 끝났을 수 있다).
  final bool failing;
  final Duration? downFor;
  final Object? error;
}

enum RenewEventKind { renewed, failed }

/// 사용자에게 알릴 만한 일. 연장에 성공했을 때, 연장에 실패했을 때(실패가 이어질 때마다 불린다).
class RenewEvent {
  const RenewEvent(this.kind, this.seat, this.message, {this.count = 0, this.failStreak = 0, this.retryIn});

  final RenewEventKind kind;
  final MyCharge seat;
  final String message;

  /// 이번 실행에서 성공한 연장 횟수.
  final int count;

  /// 연장 실패가 연속으로 몇 번째인지 (성공이면 0).
  final int failStreak;
  final Duration? retryIn;
}

/// 조회할 때마다 화면에 넘기는 상태.
class RenewStatus {
  const RenewStatus({
    required this.held,
    required this.renewed,
    required this.checkedAt,
    this.failStreak = 0,
    this.lastFailure = '',
    this.errorStreak = 0,
    this.lastError = '',
  });

  /// 지금 갖고 있는 좌석 (없으면 null).
  final MyCharge? held;
  final int renewed;
  final DateTime checkedAt;
  final int failStreak;
  final String lastFailure;

  /// 서버 조회 오류가 연속으로 몇 번째인지 (0 이면 정상).
  final int errorStreak;
  final String lastError;
}

/// 실행 모드를 바꿔도 같은 배정에 연장 요청이 중복되지 않도록 한다.
class RenewalHistory {
  int? _id;
  DateTime? _at;
}

class SeatRenewer {
  SeatRenewer({
    required this.policy,
    required this.login,
    required this.onLog,
    required this.onStatus,
    required this.onEvent,
    this.api,
    this.isEnvironmentAlive,
    this.waitForSeat,
    DateTime Function()? now,
    RenewalHistory? history,
  }) : _now = now ?? DateTime.now,
       _history = history ?? RenewalHistory();

  final RenewPolicy policy;

  /// 새로 로그인한 API 를 돌려준다. 로그인 거절은 [LoginException], 서버 문제는 그 밖의 예외.
  final LoginFn login;
  final void Function(String) onLog;
  final void Function(RenewStatus) onStatus;
  final void Function(RenewEvent) onEvent;

  /// 이미 로그인된 API (없으면 시작할 때 [login] 을 부른다).
  final LibraryApi? api;

  /// 백그라운드 서비스 같은 실행 환경이 살아 있는지. false 면 [RenewEndReason.environmentLost] 로 끝낸다.
  final Future<bool> Function()? isEnvironmentAlive;

  /// 갖고 있는 좌석이 없을 때 끝내지 않고 기다려야 하는지 (예약 루프가 좌석을 노리는 중이면 true). 없으면 기다리지 않는다.
  final bool Function()? waitForSeat;
  final DateTime Function() _now;

  bool _started = false;
  bool _stopped = false;
  bool _nudged = false;
  void Function()? _wake;
  bool _everHeld = false;
  int _emptyPolls = 0;
  int _renewed = 0;
  int _failStreak = 0;
  DateTime? _retryAt;
  String _lastFailure = '';
  MyCharge? _last;
  final RenewalHistory _history;
  String _lastLogged = '';
  String _lastCheck = '';
  int _repeat = 0;

  bool get isStopped => _stopped;

  /// 멈추라고 요청한다. 대기 중이면 바로 깨운다. 여러 번 불러도 된다.
  void stop() {
    _stopped = true;
    _wake?.call();
  }

  /// 기다리는 중이면 바로 깨워서 내 좌석을 다시 조회하게 한다 (예약 루프가 좌석을 받았을 때). 조회 도중에 불러도 놓치지 않는다.
  void nudge() {
    _nudged = true;
    _wake?.call();
  }

  /// 루프를 돌린다. 끝날 때까지 기다리면 끝난 이유가 나온다. 한 인스턴스에 한 번만 부를 수 있다.
  Future<RenewOutcome> run() async {
    if (_started) throw StateError('SeatRenewer 는 한 번만 실행할 수 있어요.');
    _started = true;
    try {
      return await _loop();
    } on LoginException catch (e) {
      return _end(RenewEndReason.loginRejected, message: e.message);
    } catch (e) {
      return _end(RenewEndReason.crashed, message: '$e', error: e);
    }
  }

  RenewOutcome _end(RenewEndReason reason, {String message = '', Duration? downFor, Object? error}) => RenewOutcome(
        reason,
        message: message.isNotEmpty ? message : _lastFailure,
        renewed: _renewed,
        lastSeat: _last,
        failing: _failStreak > 0,
        downFor: downFor,
        error: error,
      );

  Future<RenewOutcome> _loop() async {
    if (_stopped) return _end(RenewEndReason.stopped);
    var session = api; // null 이면 아래 루프 안에서 로그인한다 (일시적인 네트워크 오류도 재시도할 수 있게)

    var errorStreak = 0, reloginStreak = 0;
    var refreshSession = false;
    DateTime? firstErrorAt, lastReloginAt;
    var lastError = '';

    while (!_stopped) {
      if (!await _alive()) return _end(RenewEndReason.environmentLost);

      if (_stopped) break;
      var wait = policy.seatWait;
      String? failure;
      try {
        if (session == null || refreshSession) {
          refreshSession = false;
          session = await login();
          if (_stopped) break;
        }
        final mine = await session.myCharges();
        if (_stopped) break;
        if (mine.isEmpty) {
          final end = _noSeat();
          if (end != null) return end;
          wait = _emptyPolls > 0 ? policy.confirmGap : policy.seatWait;
        } else {
          _emptyPolls = 0;
          wait = await _tend(session, mine.first);
        }
        if (errorStreak > 0) onLog('서버 연결이 돌아왔어요 (자동 연장, $errorStreak번 실패 후)');
        errorStreak = 0;
        firstErrorAt = null;
        lastError = '';
        reloginStreak = 0; // 조회부터 연장까지 한 바퀴가 로그인 문제 없이 끝났을 때만 (연장이 거부되면 연달아 다시 로그인하지 않게)
      } on SessionException catch (e) {
        final canRelogin = reloginStreak < policy.maxQuickRelogins ||
            lastReloginAt == null ||
            _now().difference(lastReloginAt) >= policy.reloginCooldown;
        if (canRelogin) {
          reloginStreak++;
          lastReloginAt = _now();
          onLog('로그인이 풀린 것 같아 다시 로그인합니다 (자동 연장: ${e.message})');
          refreshSession = true;
        }
        failure = e.message;
      } on LoginException {
        rethrow;
      } catch (e) {
        if (!_isTransient(e)) rethrow;
        failure = _describe(e);
      }

      if (failure != null) {
        errorStreak++;
        firstErrorAt ??= _now();
        lastError = failure;
        final downFor = _now().difference(firstErrorAt);
        if (downFor >= policy.giveUpAfter) {
          return _end(RenewEndReason.serverUnavailable, message: lastError, downFor: downFor);
        }
        if (errorStreak == 1 || errorStreak % 10 == 0) {
          onLog('서버 응답 오류 (자동 연장, $errorStreak번째): $failure. 잠시 뒤 다시 시도해요');
        }
        onStatus(_status(_last, errorStreak: errorStreak, lastError: lastError));
        if (refreshSession) continue;
        wait = _backoff(errorStreak);
      }
      if (!await _sleepLong(wait)) return _end(RenewEndReason.environmentLost);
    }
    return _end(RenewEndReason.stopped);
  }

  /// 갖고 있는 좌석이 없을 때. 예약 루프가 아직 좌석을 노리는 중이면 기다리고, 아니면 (한 번 더 확인한 뒤) 끝낸다.
  RenewOutcome? _noSeat() {
    onStatus(_status(null));
    if (waitForSeat?.call() ?? false) {
      _emptyPolls = 0;
      _logRepeated('연장할 좌석이 아직 없어요. 좌석이 생기면 자동으로 지켜봐요');
      return null;
    }
    if (++_emptyPolls < 2) return null; // 방금 예약한 좌석이 목록에 늦게 뜰 수 있어서 한 번 더 본다
    return _end(_everHeld ? RenewEndReason.seatEnded : RenewEndReason.noSeat);
  }

  /// 내 좌석을 보고 연장할지 정한다. 다음 조회까지 기다릴 시간을 돌려준다.
  Future<Duration> _tend(LibraryApi session, MyCharge held) async {
    _everHeld = true;
    if (_last?.id != held.id || _last?.returnable != held.returnable) {
      _retryAt = null;
      _failStreak = 0;
      _lastFailure = '';
    }
    _last = held;
    onStatus(_status(held));
    final rem = held.remainingMinutes;
    final limit = policy.threshold.inMinutes;
    _noteCheck(held, rem);

    // 방금 연장했는데 서버 값이 아직 안 바뀌어 여전히 연장할 때처럼 보이면 바뀔 때까지 기다린다 (연장 횟수는 제한이 있다).
    // 남은 시간이 이미 늘어나 있으면 이 기다림은 필요 없다 (아래에서 연장 시각까지 쉰다).
    final renewedAt = _history._id == held.id ? _history._at : null;
    if (renewedAt != null && (rem == null || rem <= limit)) {
      final since = _now().difference(renewedAt);
      if (since < policy.afterRenew) return _clamp(policy.afterRenew - since);
    }

    // 아직 이용이 시작되지 않은 좌석(배정만 되고 확정 전)은 연장할 수 없다. 서버가 연장 가능이라고 하지 않는 한 기다린다.
    // 연장할 시각이 한참 남았으면 그때까지 묻지 않고, 연장할 시각이 됐는데 아직 확정 전이면 확정되는 때를 보려고 [RenewPolicy.retryAfter] 마다 본다.
    if (!held.returnable && held.renewable != true) {
      _logRepeated('${held.seatCode}번 좌석은 아직 이용을 시작하기 전이라 연장하지 않아요');
      if (rem != null && rem > limit) return _untilDue(rem - limit);
      return rem == null ? policy.maxPoll : policy.retryAfter;
    }

    // 남은 시간을 알면 그걸로, 모르면 서버가 "연장 가능"이라고 한 때를 때로 본다.
    final due = rem != null ? rem <= limit : held.renewable == true;
    if (!due) {
      if (rem == null) return policy.maxPoll;
      return _untilDue(rem - limit); // 연장할 시각까지는 서버에 묻지 않는다
    }
    if (held.renewable == false) {
      _logRepeated('${held.seatCode}번 좌석이 ${rem ?? '?'}분 남았지만 서버가 아직 연장할 수 없다고 해요. ${_fmt(policy.retryAfter)} 뒤 다시 확인해요');
      return policy.retryAfter;
    }

    // 유지 루프가 같은 배정을 발견해 깨워도 방금 거절된 연장을 중복 요청하지 않는다.
    final retryIn = _retryAt?.difference(_now());
    if (retryIn != null && retryIn > Duration.zero) return retryIn;
    _retryAt = null;

    onLog('${held.seatCode}번 좌석 이용이 ${rem ?? '?'}분 남아 연장을 시도해요');
    String? why;
    try {
      why = await _renew(session, held);
    } on SessionException {
      rethrow; // 로그인이 풀렸으면 다시 로그인해서 이어간다
    } catch (e) {
      if (!_isTransient(e)) rethrow;
      why = '연결이 불안정해요 (${_describe(e)})'; // 도서관 밖에서 와이파이가 끊긴 경우도 여기로 온다
    }

    if (why == null) {
      _history._id = held.id;
      _history._at = _now();
    }
    if (_stopped) return Duration.zero;
    if (why == null) {
      _renewed++;
      _failStreak = 0;
      _lastFailure = '';
      onLog('${held.seatCode}번 좌석을 연장했어요 (이번 실행 $_renewed번째)');
      onEvent(RenewEvent(RenewEventKind.renewed, held, '${held.seatCode}번 좌석을 연장했어요.', count: _renewed));
      onStatus(_status(held));
      return policy.minPoll; // 곧 다시 조회해서 늘어난 시간을 보여 준다
    }
    _failStreak++;
    _retryAt = _now().add(policy.retryAfter);
    _lastFailure = why;
    onLog('연장 실패: $why. ${_fmt(policy.retryAfter)} 뒤에 다시 시도해요 (연속 $_failStreak번째)');
    onEvent(RenewEvent(RenewEventKind.failed, held, why, count: _renewed, failStreak: _failStreak, retryIn: policy.retryAfter));
    onStatus(_status(held));
    return policy.retryAfter;
  }

  /// 내 좌석을 확인할 때마다 한 줄 남긴다 (연장이 지금 돌고 있는지 진행 기록에서 보이게). 직전과 같은 내용이면 건너뛴다.
  void _noteCheck(MyCharge held, int? rem) {
    final line = '내 좌석 확인: ${held.seatCode}번 · ${rem == null ? '남은 시간을 몰라요' : '남은 $rem분'}${held.returnable ? '' : ' (이용 시작 전)'}';
    if (line == _lastCheck) return;
    _lastCheck = line;
    onLog(line);
  }

  /// 연장 요청. 성공하면 null, 실패하면 이유.
  Future<String?> _renew(LibraryApi session, MyCharge held) async {
    final roomId = held.roomId;
    final methods = held.arrivalMethods;
    if (roomId != null && !methods.contains('AUTO') && methods.contains('GATE')) {
      if (!await session.checkArrival(roomId, 'GATE')) return '도서관 안에 있는 것이 확인되지 않아요';
    }
    if (_stopped) return '자동 연장을 중지했어요';
    final res = await session.renewCharge(held.id);
    if (res['success'] == true) return null;
    final msg = '${res['code'] ?? ''} ${res['message'] ?? ''}'.trim();
    return msg.isEmpty ? '서버가 연장을 거절했어요' : msg;
  }

  RenewStatus _status(MyCharge? held, {int errorStreak = 0, String lastError = ''}) => RenewStatus(
        held: held,
        renewed: _renewed,
        checkedAt: _now(),
        failStreak: _failStreak,
        lastFailure: _lastFailure,
        errorStreak: errorStreak,
        lastError: lastError,
      );

  Duration _clamp(Duration d) => d < policy.minPoll ? policy.minPoll : (d > policy.maxPoll ? policy.maxPoll : d);

  /// 남은 시간이 문턱보다 [minutes] 분 많을 때, 연장할 시각까지의 대기 시간 (그사이에는 서버에 묻지 않는다).
  Duration _untilDue(int minutes) {
    final d = policy.minuteLength * minutes;
    return d < policy.minPoll ? policy.minPoll : d;
  }

  Duration _backoff(int streak) {
    var d = policy.errorBackoff;
    for (var i = 1; i < streak && d < policy.maxErrorBackoff; i++) {
      d *= 2;
    }
    return d > policy.maxErrorBackoff ? policy.maxErrorBackoff : d;
  }

  static String _fmt(Duration d) => d.inMinutes >= 1 ? '${d.inMinutes}분' : '${d.inSeconds}초';

  /// 기다리면 나아질 수 있는 문제 (예약 루프와 같은 기준).
  bool _isTransient(Object e) => e is DioException || e is ApiException || e is TimeoutException;

  String _describe(Object e) {
    if (e is DioException) return e.message ?? e.type.name;
    return '$e';
  }

  Future<bool> _alive() async {
    final check = isEnvironmentAlive;
    if (check == null) return true;
    try {
      return await check();
    } catch (_) {
      return true; // 확인이 실패했다고 연장을 멈추지는 않는다
    }
  }

  /// 같은 문구가 계속 반복되면 기록이 한 가지 줄로 가득 차므로, 바뀔 때와 40번에 한 번만 남긴다.
  void _logRepeated(String msg) {
    if (msg != _lastLogged) {
      _lastLogged = msg;
      _repeat = 1;
      onLog(msg);
      return;
    }
    _repeat++;
    if (_repeat % 40 == 0) onLog('$msg (연속 $_repeat번)');
  }

  /// 쉰다. 시간이 다 돼서 깨면 false, 멈추라고 하거나 [nudge] 로 깨우면 true.
  Future<bool> _sleep(Duration d) {
    if (_stopped || _nudged) {
      _nudged = false;
      return Future.value(true);
    }
    final done = Completer<bool>();
    final timer = Timer(d, () {
      if (!done.isCompleted) done.complete(false);
    });
    _wake = () {
      timer.cancel();
      if (!done.isCompleted) done.complete(true);
    };
    return done.future.then((woke) {
      _wake = null;
      // 타이머가 끝난 직후 들어온 깨우기 요청도 다음 대기로 넘기지 않는다.
      final interrupted = woke || _nudged || _stopped;
      _nudged = false;
      return interrupted;
    });
  }

  /// 오래 쉰다. 쉬는 동안 서버에는 묻지 않고, 백그라운드 서비스가 살아 있는지만 [RenewPolicy.maxPoll] 마다 본다.
  /// 멈추라고 하거나 깨우면 바로 돌아온다. 서비스가 끝났으면 false.
  Future<bool> _sleepLong(Duration total) async {
    final retryIn = _retryAt?.difference(_now());
    var left = total;
    while (left > Duration.zero) {
      final step = left > policy.maxPoll ? policy.maxPoll : left;
      if (await _sleep(step)) return true;
      left -= step;
      if (left > Duration.zero && !await _alive()) return false;
    }
    // 타이머가 대기 시간을 채웠다면 기기 시계가 뒤로 가도 다시 기다리지 않는다.
    if (retryIn != null && total >= retryIn) _retryAt = null;
    return true;
  }
}
