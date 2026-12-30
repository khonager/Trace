import 'dart:async';
import 'package:http/http.dart' as http;

enum HistoryTrust { waiting, verified, revoked }

abstract interface class HistoryTransfer {
  HistoryTrust get trust;
  Future<void> deliver();
  void cancel();
}

class HistoryBatch {
  HistoryBatch(this.changed, {this.delay = Future<void>.delayed});
  final void Function() changed;
  final Future<void> Function(Duration) delay;
  final _pending = <HistoryTransfer>{};
  bool _busy = false, _closed = false, _paused = false;
  int get count => _pending.length;
  String? get status => _pending.isEmpty
      ? null
      : _paused
      ? 'History sync paused. Retry when connected.'
      : _busy
      ? 'Syncing your chat history…'
      : 'Verify your other device in Settings to sync history.';
  void add(HistoryTransfer item) {
    if (_closed || item.trust == HistoryTrust.revoked) {
      item.cancel();
      return;
    }
    _pending.add(item);
    if (!_busy && !_paused) unawaited(resume());
  }

  Future<void> resume({bool retry = false}) async {
    if (_closed || _busy) return;
    _pending.removeWhere((item) {
      if (item.trust != HistoryTrust.revoked) return false;
      item.cancel();
      return true;
    });
    if (_paused && !retry) {
      changed();
      return;
    }
    _paused = false;
    _busy = true;
    changed();
    try {
      while (!_closed) {
        final item = _pending
            .where((i) => i.trust == HistoryTrust.verified)
            .firstOrNull;
        if (item == null) break;
        for (int attempt = 0; attempt < 3; attempt++) {
          if (_closed) return;
          if (item.trust != HistoryTrust.verified) {
            item.cancel();
            break;
          }
          try {
            await item.deliver();
            break;
          } catch (e) {
            if (_closed) return;
            if (item.trust != HistoryTrust.verified) {
              item.cancel();
              break;
            }
            if (attempt == 2 ||
                (e is! http.ClientException && e is! TimeoutException)) {
              _paused = true;
              return;
            }
            await delay(Duration(seconds: 1 << attempt));
          }
        }
        _pending.remove(item);
      }
    } finally {
      _busy = false;
      if (!_closed) changed();
    }
  }

  void close() {
    _closed = true;
    for (final item in _pending) {
      item.cancel();
    }
    _pending.clear();
  }
}

abstract interface class HistoryClient {
  HistoryBatch get history;
}
