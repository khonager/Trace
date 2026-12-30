import 'dart:async';
import 'package:matrix/matrix.dart' as m;

/// Only observe fresh live sync events. Never infer a call from ciphertext,
/// reprocess paginated history or pass a key/request through this class.
class LateCallSignals {
  LateCallSignals(this.client, this.allowed, {this.recover}) {
    _live = client.onTimelineEvent.stream.listen(_remember);
    _calls = client.onCallEvents.stream.listen((batch) {
      for (final e in batch.whereType<m.Event>()) {
        final id = e.content['call_id'];
        if (id is! String) continue;
        _pending.remove(e.eventId);
        _handled.add(e.eventId);
        if (_handled.length > 256) _handled.remove(_handled.first);
        if (e.type == m.EventTypes.CallHangup ||
            e.type == m.EventTypes.CallReject) {
          _ended.add((e.room.id, id));
          if (_ended.length > 128) _ended.remove(_ended.first);
        }
      }
    });
  }
  final Future<void> Function(m.Event)? recover;
  final Map<(String, String), DateTime> _attempts = {};
  final m.Client client;
  final bool Function(String room) allowed;
  late final StreamSubscription<m.Event> _live;
  late final StreamSubscription<List<m.BasicEventWithSender>> _calls;
  final _pending = <String, m.Event>{};
  final _handled = <String>{};
  final _ended = <(String, String)>{};
  final _keys = <String, StreamSubscription<String>>{};
  Timer? _expiry;
  bool _closed = false;
  bool _eligible(m.Event e) {
    final r = e.room;
    final age = DateTime.now().difference(e.originServerTs);
    return !_closed &&
        client.prevBatch != null &&
        client.encryptionEnabled &&
        allowed(r.id) &&
        identical(r, client.getRoomById(r.id)) &&
        r.encrypted &&
        r.membership == m.Membership.join &&
        r.summary.mJoinedMemberCount == 2 &&
        r.directChatMatrixID == e.senderId &&
        e.senderId != client.userID &&
        !client.ignoredUsers.contains(e.senderId) &&
        !e.redacted &&
        !age.isNegative &&
        age < const Duration(seconds: 45);
  }

  void _remember(m.Event e) {
    if (e.type != m.EventTypes.Encrypted ||
        e.content['can_request_session'] != true ||
        e.content['session_id'] is! String ||
        !_eligible(e) ||
        _pending.containsKey(e.eventId)) {
      return;
    }
    if (_pending.length >= 64) _pending.remove(_pending.keys.first);
    _pending[e.eventId] = e;
    _keys.putIfAbsent(
      e.room.id,
      () => e.room.onSessionKeyReceived.stream.listen(
        (session) => _schedule(e.room.id, session),
      ),
    );
    _expiry ??= Timer.periodic(const Duration(seconds: 5), (_) => prune());
    if (client.encryption?.keyManager.getInboundGroupSession(
          e.room.id,
          e.content['session_id'] as String,
        ) !=
        null) {
      _schedule(e.room.id, e.content['session_id'] as String);
    } else if (recover != null) {
      final key = (e.room.id, e.content['session_id'] as String);
      final now = DateTime.now();
      _attempts.removeWhere(
        (_, at) => now.difference(at) >= const Duration(minutes: 1),
      );
      if (key.$2.isEmpty ||
          _attempts.length >= 12 ||
          _attempts.containsKey(key)) {
        return;
      }
      _attempts[key] = now;
      Timer(const Duration(seconds: 1), () async {
        if (_closed || !identical(_pending[e.eventId], e) || !_eligible(e)) {
          return;
        }
        try {
          await recover!(e);
          if (!_closed) _schedule(key.$1, key.$2);
        } catch (_) {
          // Allow later SDK key arrival or ordinary timeline recovery.
        }
      });
    }
  }

  final _scheduled = <(String, String)>{};
  void _schedule(String room, String session) {
    final key = (room, session);
    if (_closed ||
        !_pending.values.any(
          (e) => e.room.id == room && e.content['session_id'] == session,
        ) ||
        !_scheduled.add(key)) {
      return;
    }
    // Give the SDK's normal decrypted sync batch priority.
    Timer(const Duration(milliseconds: 180), () {
      _scheduled.remove(key);
      if (!_closed) _retry(room, session);
    });
  }

  void _retry(String room, String session) {
    final crypto = client.encryption;
    if (_closed || crypto == null) return;
    final batch = <m.Event>[];
    for (final encrypted in _pending.values.toList()) {
      if (encrypted.room.id != room ||
          encrypted.content['session_id'] != session ||
          !_eligible(encrypted)) {
        continue;
      }
      try {
        final e = crypto.decryptRoomEventSync(encrypted);
        if (e.type == m.EventTypes.Encrypted) continue;
        _pending.remove(encrypted.eventId);
        if (e.eventId != encrypted.eventId ||
            e.senderId != encrypted.senderId ||
            !identical(e.room, encrypted.room) ||
            !_eligible(e) ||
            _handled.contains(e.eventId)) {
          continue;
        }
        final id = e.content['call_id'];
        if (id is! String || id.isEmpty || _ended.contains((room, id))) {
          continue;
        }
        if (!const {
          m.EventTypes.CallInvite,
          m.EventTypes.CallCandidates,
          m.EventTypes.CallAnswer,
          m.EventTypes.CallHangup,
          m.EventTypes.CallReject,
          m.EventTypes.CallSelectAnswer,
          m.EventTypes.CallNegotiate,
        }.contains(e.type)) {
          continue;
        }
        if (e.type == m.EventTypes.CallInvite) {
          final ttl = e.content['lifetime'];
          final age = DateTime.now()
              .difference(encrypted.originServerTs)
              .inMilliseconds;
          final reportedAge = e.unsigned?['age'];
          if (ttl is! int ||
              ttl <= age ||
              (reportedAge is int && reportedAge >= ttl) ||
              e.content['offer'] is! Map) {
            continue;
          }
        }
        if (e.type == m.EventTypes.CallHangup ||
            e.type == m.EventTypes.CallReject) {
          _ended.add((room, id));
          batch.removeWhere((item) => item.content['call_id'] == id);
        }
        _handled.add(e.eventId);
        batch.add(e);
      } catch (_) {
        // Leave unresolved messages to the SDK timeline and ordinary recovery.
      }
    }
    if (batch.isNotEmpty) client.onCallEvents.add(batch);
    prune();
  }

  void prune() {
    _pending.removeWhere((_, e) => !_eligible(e));
    for (final room in _keys.keys.toList()) {
      if (!_pending.values.any((e) => e.room.id == room)) {
        unawaited(_keys.remove(room)?.cancel());
      }
    }
    if (_pending.isEmpty) {
      _expiry?.cancel();
      _expiry = null;
    }
  }

  Future<void> close() async {
    _closed = true;
    prune();
    await _live.cancel();
    await _calls.cancel();
  }
}
