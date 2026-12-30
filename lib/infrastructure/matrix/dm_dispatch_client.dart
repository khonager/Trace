import 'package:trace/core/matrix/trusted_history.dart';
import 'package:matrix/encryption.dart' as crypto;
import 'dart:async';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart' as m;

typedef Envelopes = Map<String, Map<String, Map<String, dynamic>>>;
typedef _Target = (String, String, String);

class _Incomplete implements Exception {}

class DmDispatchClient extends m.Client {
  DmDispatchClient(
    super.clientName, {
    required super.database,
    super.importantStateEvents,
    super.supportedLoginTypes,
    super.verificationMethods,
    super.nativeImplementations,
  });
  final _confirmed = <String, Set<_Target>>{};
  final _dispatch = Object();

  Set<_Target> _targets(Iterable<m.DeviceKeys> devices) => {
    for (final d in devices)
      if (d.encryptToDevice &&
          d.isValid &&
          !(d.userId == userID && d.deviceId == deviceID))
        (d.userId, d.deviceId!, d.curve25519Key!),
  };

  // Never infer historical key delivery from a persisted SDK device list.
  // Rotate only the outgoing ratchet, keeping all inbound history.
  Future<void> prepareDm(m.Room room, List<m.DeviceKeys> devices) async {
    final targets = _targets(devices);
    final known = _confirmed[room.id];
    final manager = encryption!.keyManager;
    if (known != null &&
        known.length == targets.length &&
        known.containsAll(targets) &&
        manager.getOutboundGroupSession(room.id)?.isValid == true) {
      return;
    }
    _confirmed.remove(room.id);
    try {
      await manager.createOutboundGroupSession(room.id);
      if (_confirmed[room.id]?.containsAll(targets) != true) {
        throw _Incomplete();
      }
    } catch (_) {
      _confirmed.remove(room.id);
      throw Exception(
        'Could not deliver encryption keys. Your message was not sent. Try again after sync.',
      );
    }
  }

  @override
  Future<void> sendToDeviceEncryptedChunked(
    List<m.DeviceKeys> deviceKeys,
    String eventType,
    Map<String, dynamic> message,
  ) async {
    final id = message['room_id'];
    final room = id is String ? getRoomById(id) : null;
    if (eventType != m.EventTypes.RoomKey ||
        room == null ||
        room.directChatMatrixID == null) {
      return super.sendToDeviceEncryptedChunked(deviceKeys, eventType, message);
    }
    final manager = encryption!.keyManager;
    final existing = manager.getOutboundGroupSession(room.id);
    try {
      final targets = _targets(deviceKeys);
      if (targets.isEmpty) throw _Incomplete();
      final pending = deviceKeys
          .where(
            (d) => targets.contains((d.userId, d.deviceId, d.curve25519Key)),
          )
          .toList();
      for (var i = 0; i < pending.length; i += 20) {
        final batch = pending.skip(i).take(20).toList();
        final wanted = _targets(batch);
        for (var attempt = 0; ; attempt++) {
          final tx = generateUniqueTransactionId();
          final check = _Check(tx, wanted, room);
          try {
            await runZoned(
              () => super.sendToDeviceEncrypted(
                [...batch],
                eventType,
                message,
                messageId: tx,
              ),
              zoneValues: {_dispatch: check},
            );
            if (!check.sent) throw _Incomplete();
            break;
          } on _Incomplete {
            if (attempt != 0) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 350));
          }
        }
      }
      if (existing == null) {
        _confirmed[room.id] = targets;
      } else {
        _confirmed[room.id]?.addAll(targets);
      }
    } catch (_) {
      _confirmed.remove(room.id);
      // The SDK catches incremental share failures. Invalidate that outbound
      // session before the SDK can encrypt the next event against it.
      if (existing != null &&
          identical(manager.getOutboundGroupSession(room.id), existing)) {
        await manager.clearOrUseOutboundGroupSession(room.id, wipe: true);
      }
      throw _Incomplete();
    }
  }

  @override
  Future<void> sendToDeviceEncrypted(
    List<m.DeviceKeys> deviceKeys,
    String eventType,
    Map<String, dynamic> message, {
    String? messageId,
    bool onlyVerified = false,
  }) async {
    final history = Zone.current[_history];
    if (history is VerifiedTransfer &&
        eventType == m.EventTypes.ForwardedRoomKey) {
      if (deviceKeys.length != 1 ||
          !identical(deviceKeys.single, history.request.requestingDevice) ||
          history.trust != HistoryTrust.verified ||
          history.expected != null) {
        throw _Incomplete();
      }
      messageId = generateUniqueTransactionId();
      history.expected = messageId;
    }
    return super.sendToDeviceEncrypted(
      deviceKeys,
      eventType,
      message,
      messageId: messageId,
      onlyVerified: onlyVerified,
    );
  }

  @override
  Future<void> sendToDevice(
    String eventType,
    String txnId,
    Envelopes messages,
  ) async {
    final history = Zone.current[_history];
    if (history is VerifiedTransfer &&
        eventType == m.EventTypes.Encrypted &&
        history.expected == txnId) {
      return history.submit(txnId, messages);
    }
    final check = Zone.current[_dispatch];
    if (check is! _Check || check.tx != txnId) {
      return super.sendToDevice(eventType, txnId, messages);
    }
    for (var attempt = 0; ; attempt++) {
      if (eventType != m.EventTypes.Encrypted ||
          !encryptionEnabled ||
          check.room.membership != m.Membership.join) {
        throw _Incomplete();
      }
      for (final (user, id, curve) in check.targets) {
        final current = userDeviceKeys[user]?.deviceKeys[id];
        final envelope = messages[user]?[id];
        final encrypted = envelope?['ciphertext'];
        final entry = encrypted is Map ? encrypted[curve] : null;
        if (current == null ||
            !current.isValid ||
            !current.encryptToDevice ||
            current.curve25519Key != curve ||
            envelope?['algorithm'] != 'm.olm.v1.curve25519-aes-sha2' ||
            entry is! Map ||
            entry['body'] is! String ||
            (entry['body'] as String).isEmpty) {
          throw _Incomplete();
        }
      }
      try {
        await submitEncrypted(eventType, txnId, messages);
        check.sent = true;
        return;
      } catch (e) {
        if (attempt != 0 ||
            (e is! http.ClientException && e is! TimeoutException)) {
          rethrow;
        }
        // Same ciphertext and txn ID, including when the SDK queued a retry.
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
  }

  Future<void> submitEncrypted(String type, String tx, Envelopes data) =>
      super.sendToDevice(type, tx, data);
}

class _Check {
  _Check(this.tx, this.targets, this.room);
  final String tx;
  final Set<_Target> targets;
  final m.Room room;
  bool sent = false;
}

final _history = Object();

class VerifiedTransfer implements HistoryTransfer {
  VerifiedTransfer(this.client, this.request)
    : source = client.deviceID,
      account = client.userID,
      device = request.requestingDevice.deviceId,
      curve = request.requestingDevice.curve25519Key,
      signing = request.requestingDevice.ed25519Key;
  final DmDispatchClient client;
  final crypto.RoomKeyRequest request;
  final String? source, account, device, curve, signing;
  String? expected;
  String? _transaction;
  Envelopes? _sealed;
  bool _sent = false;
  @override
  HistoryTrust get trust {
    final r = request.request;
    if (account == null ||
        source == null ||
        device == null ||
        curve == null ||
        signing == null ||
        source == device ||
        r.canceled ||
        !identical(request.keyManager.incomingShareRequests[r.requestId], r) ||
        client.userID != account ||
        client.deviceID != source ||
        request.requestingDevice.userId != account ||
        request.sender != account ||
        !client.encryptionEnabled ||
        request.room.membership != m.Membership.join) {
      return HistoryTrust.revoked;
    }
    final list = client.userDeviceKeys[account];
    final current = list?.deviceKeys[device];
    if (current == null ||
        current.userId != account ||
        current.blocked ||
        !current.isValid ||
        current.curve25519Key != curve ||
        current.ed25519Key != signing) {
      return HistoryTrust.revoked;
    }
    if (list!.outdated || !current.verified) return HistoryTrust.waiting;
    return HistoryTrust.verified;
  }

  @override
  void cancel() {
    _sealed = null;
    final r = request.request;
    r.canceled = true;
    if (identical(request.keyManager.incomingShareRequests[r.requestId], r)) {
      request.keyManager.incomingShareRequests.remove(r.requestId);
    }
  }

  @override
  Future<void> deliver() async {
    if (trust != HistoryTrust.verified) throw StateError('Device unavailable');
    if (_sealed != null) {
      await submit(_transaction!, _sealed!);
      request.keyManager.incomingShareRequests.remove(
        request.request.requestId,
      );
    } else {
      await runZoned(() => request.forwardKey(), zoneValues: {_history: this});
    }
    if (!_sent) throw StateError('History transfer incomplete');
    _sealed = null;
  }

  Future<void> submit(String tx, Envelopes messages) async {
    final data = messages[account]?[device];
    final ciphertext = data?['ciphertext'];
    if (trust != HistoryTrust.verified ||
        messages.length != 1 ||
        messages[account]?.length != 1 ||
        data?['algorithm'] != 'm.olm.v1.curve25519-aes-sha2' ||
        ciphertext is! Map ||
        ciphertext.length != 1 ||
        ciphertext[curve] is! Map ||
        _sent) {
      throw StateError('History transfer unavailable');
    }
    _transaction = tx;
    _sealed = messages;
    // The Client queue replays unconditionally. Use the same SDK transport
    // without that queue so each retry checks current trust and cancellation.
    await m.MatrixApi(
      homeserver: client.homeserver,
      accessToken: client.accessToken,
      httpClient: client.httpClient,
    ).sendToDevice(m.EventTypes.Encrypted, tx, messages);
    _sent = true;
  }
}
