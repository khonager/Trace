import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:trace/core/matrix/trusted_history.dart';

class _Job implements HistoryTransfer {
  @override
  HistoryTrust trust = HistoryTrust.waiting;
  int attempts = 0, failures = 0;
  bool cancelled = false;
  @override
  void cancel() {
    cancelled = true;
  }

  @override
  Future<void> deliver() async {
    attempts++;
    if (attempts <= failures) throw http.ClientException('synthetic reset');
  }
}

void main() {
  test('restart requires a fresh Matrix request and fresh trust', () async {
    final original = _Job();
    final before = HistoryBatch(() {});
    before.add(original);
    before.close();
    expect(original.cancelled, true);
    final after = HistoryBatch(() {});
    await after.resume();
    expect(after.count, 0);
    final renewed = _Job();
    after.add(renewed);
    expect(renewed.attempts, 0);
    renewed.trust = HistoryTrust.verified;
    await after.resume();
    expect(renewed.attempts, 1);
    expect(original.attempts, 0);
  });
  test('revoked request never delays eligible requests', () async {
    final q = HistoryBatch(() {});
    final other = _Job()..trust = HistoryTrust.revoked;
    q.add(other);
    final own = _Job()..trust = HistoryTrust.verified;
    q.add(own);
    await Future<void>.delayed(Duration.zero);
    expect(other.attempts, 0);
    expect(other.cancelled, true);
    expect(own.attempts, 1);
  });
  test(
    'mixed queue, newly verified device, bounded pause and resume',
    () async {
      final q = HistoryBatch(() {}, delay: (_) async {});
      final jobs = List.generate(17, (_) => _Job());
      for (final j in jobs) {
        q.add(j);
      }
      expect(jobs.every((j) => j.attempts == 0), isTrue);
      for (final j in jobs.take(15)) {
        j.trust = HistoryTrust.verified;
      }
      jobs.last.trust = HistoryTrust.revoked;
      jobs[4].failures = 3;
      await q.resume();
      expect(jobs[4].attempts, 3);
      expect(q.status, contains('paused'));
      expect(jobs.last.cancelled, true);
      await q.resume(retry: true);
      expect(q.count, 1);
      expect(jobs[0].attempts, 1);
      expect(jobs[15].attempts, 0);
      expect(jobs[4].attempts, 4);
      final later = _Job()..trust = HistoryTrust.verified;
      q.add(later);
      await Future<void>.delayed(Duration.zero);
      expect(later.attempts, 1);
      q.close();
      expect(jobs[15].cancelled, true);
    },
  );
  test(
    'revocation during retry cancels delivery and close stops pending work',
    () async {
      final j = _Job()..failures = 1;
      final q = HistoryBatch(
        () {},
        delay: (_) async {
          j.trust = HistoryTrust.revoked;
        },
      );
      q.add(j);
      j.trust = HistoryTrust.verified;
      await q.resume();
      expect(j.attempts, 1);
      expect(j.cancelled, true);
      q.close();
      final lateJob = _Job()..trust = HistoryTrust.verified;
      q.add(lateJob);
      expect(lateJob.attempts, 0);
    },
  );
}
