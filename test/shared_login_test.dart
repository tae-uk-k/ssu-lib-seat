import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lib_seat/api.dart';
import 'package:lib_seat/shared_login.dart';

class _Api implements LibraryApi {
  _Api(this.n);
  final int n;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('늦게 깨어난 연장과 좌석 유지가 서로의 새 로그인을 끊지 않는다', () async {
    var n = 0;
    LibraryApi latest = _Api(0);
    final shared = SharedLogin(() async => latest = _Api(++n), reuseWithin: Duration.zero);
    final keep = shared.forLoop(() => latest);
    final renew = shared.forLoop(() => latest);
    final fresh = await keep();
    expect(await renew(), same(fresh));
    expect(n, 1);
    latest = _Api(99); // 화면에서 별도로 복구한 세션도 이어 쓴다.
    expect(await keep(), same(latest));
    expect(await renew(), same(latest));
    expect(n, 1);
  });

  test('방금 발급된 세션 자체가 실패하면 같은 세션을 다시 주지 않는다', () async {
    var n = 0;
    LibraryApi latest = _Api(0);
    final shared = SharedLogin(() async => latest = _Api(++n));
    final recover = shared.forLoop(() => latest);
    final first = await recover();
    expect(await recover(), isNot(same(first)));
    expect(n, 2);
  });

  test('두 루프가 동시에 다시 로그인하려 해도 실제 로그인은 한 번만 하고 같은 결과를 나눠 쓴다', () async {
    var logins = 0;
    final gate = Completer<void>();
    final shared = SharedLogin(() async {
      final n = ++logins;
      await gate.future;
      return _Api(n);
    });
    final a = shared();
    final b = shared(); // 첫 로그인이 아직 끝나지 않았다
    gate.complete();
    final (x, y) = (await a, await b);
    expect(logins, 1);
    expect(identical(x, y), isTrue);
  });

  test('방금 끝난 로그인은 잠깐 동안 그대로 다시 쓴다 (서로의 로그인을 끊지 않게)', () async {
    var logins = 0;
    var t = DateTime(2026, 10, 7, 12);
    final shared = SharedLogin(() async => _Api(++logins), now: () => t);
    final first = await shared();
    t = t.add(const Duration(seconds: 5));
    expect(identical(await shared(), first), isTrue);
    expect(logins, 1);
  });

  test('시간이 지나면 새로 로그인한다', () async {
    var logins = 0;
    var t = DateTime(2026, 10, 7, 12);
    final shared = SharedLogin(() async => _Api(++logins), now: () => t);
    final first = await shared();
    t = t.add(const Duration(seconds: 11));
    final second = await shared();
    expect(identical(first, second), isFalse);
    expect(logins, 2);
  });

  test('로그인이 거절되면 모두가 같은 오류를 받고, 다음에는 다시 시도할 수 있다', () async {
    var logins = 0;
    final shared = SharedLogin(() async {
      logins++;
      if (logins == 1) throw LoginException('틀림');
      return _Api(logins);
    });
    final a = shared();
    final b = shared();
    await expectLater(a, throwsA(isA<LoginException>()));
    await expectLater(b, throwsA(isA<LoginException>()));
    expect(logins, 1);
    expect(await shared(), isA<_Api>()); // 거절됐다고 영영 막히지는 않는다
    expect(logins, 2);
  });
}
