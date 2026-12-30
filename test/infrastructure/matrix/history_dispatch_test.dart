import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/encryption.dart' as e;
import 'package:matrix/matrix.dart' as m;
// ignore: implementation_imports
import 'package:matrix/src/utils/queued_to_device_event.dart';
import 'package:trace/core/matrix/trusted_history.dart';
import 'package:trace/infrastructure/matrix/dm_dispatch_client.dart';

const owner = '@owner:example.org';

class _Db implements m.DatabaseApi {
  final queue = <QueuedToDeviceEvent>[];
  @override
  Future<List<QueuedToDeviceEvent>> getToDeviceEventQueue() async => [...queue];
  @override
  Future<void> insertIntoToDeviceQueue(
    String type,
    String txnId,
    String content,
  ) async {
    queue.add(
      QueuedToDeviceEvent(
        id: queue.length,
        type: type,
        txnId: txnId,
        content: jsonDecode(content),
      ),
    );
  }

  @override
  Future<void> deleteFromToDeviceQueue(int id) async {
    queue.removeWhere((entry) => entry.id == id);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Device implements m.DeviceKeys {
  @override
  bool verified = true;
  @override
  bool blocked = false;
  @override
  final String userId;
  @override
  final String curve25519Key;
  @override
  String get ed25519Key => 'signing';
  @override
  bool get isValid => true;
  @override
  String get deviceId => 'tablet';
  _Device({this.userId = owner, this.curve25519Key = 'fixture'});
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Keys implements e.KeyManager {
  @override
  final incomingShareRequests = <String, e.KeyManagerKeyShareRequest>{};
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Crypto implements e.Encryption {
  @override
  final _Keys keyManager = _Keys();
  void Function()? duringEncryption;
  @override
  Future<Envelopes> encryptToDeviceMessage(
    List<m.DeviceKeys> devices,
    String type,
    Map<String, dynamic> message,
  ) async {
    expect(type, m.EventTypes.ForwardedRoomKey);
    duringEncryption?.call();
    return {
      owner: {
        'tablet': {
          'algorithm': 'm.olm.v1.curve25519-aes-sha2',
          'ciphertext': {
            'fixture': {'type': 0, 'body': 'synthetic'},
          },
        },
      },
    };
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Client extends DmDispatchClient {
  _Client(_Db db) : super('test', database: db) {
    homeserver = Uri.parse('https://example.invalid');
    accessToken = 'fixture';
    httpClient = MockClient((req) async {
      attempts.add(req.url.pathSegments.last);
      if (reset) {
        reset = false;
        throw http.ClientException('reset');
      }
      return http.Response('{}', 200);
    });
    userDeviceKeys[owner] = m.DeviceKeysList(owner, this)
      ..outdated = false
      ..deviceKeys = {'tablet': device};
  }
  final device = _Device();
  final attempts = <String>[];
  bool reset = false;
  @override
  final _Crypto encryption = _Crypto();
  @override
  String get userID => owner;
  @override
  String get deviceID => 'phone';
  @override
  bool get encryptionEnabled => true;
}

class _Request implements e.RoomKeyRequest {
  final _Client client;
  @override
  final _Device requestingDevice;
  @override
  String get sender => requestingDevice.userId;
  @override
  _Keys get keyManager => client.encryption.keyManager;
  @override
  late final room = m.Room(
    id: '!room:example.org',
    client: client,
    membership: m.Membership.join,
  );
  @override
  late final request = e.KeyManagerKeyShareRequest(
    requestId: 'request',
    devices: [requestingDevice],
    room: room,
    sessionId: 'test',
  );
  _Request(this.client, this.requestingDevice) {
    keyManager.incomingShareRequests[request.requestId] = request;
  }
  @override
  Future<void> forwardKey([int? index]) async {
    await client.sendToDeviceEncrypted(
      [requestingDevice],
      m.EventTypes.ForwardedRoomKey,
      {},
    );
    keyManager.incomingShareRequests.remove(request.requestId);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test(
    'verified own request uses one transaction across a reset without durable replay',
    () async {
      final db = _Db(), c = _Client(db)..reset = true;
      final item = VerifiedTransfer(c, _Request(c, c.device));
      c.device.verified = false;
      expect(item.trust, HistoryTrust.waiting);
      await expectLater(item.deliver(), throwsStateError);
      c.device.verified = true;
      await expectLater(item.deliver(), throwsA(isA<http.ClientException>()));
      await item.deliver();
      expect(c.attempts.length, 2);
      expect(c.attempts.toSet(), hasLength(1));
      expect(db.queue, isEmpty);
      final restarted = _Client(db);
      await restarted.processToDeviceQueue();
      expect(restarted.attempts, isEmpty);
    },
  );
  test(
    'identity replacement during encryption and foreign requests cannot dispatch',
    () async {
      final c = _Client(_Db());
      final foreign = VerifiedTransfer(
        c,
        _Request(c, _Device(userId: '@other:example.org')),
      );
      expect(foreign.trust, HistoryTrust.revoked);
      final own = VerifiedTransfer(c, _Request(c, c.device));
      c.encryption.duringEncryption = () {
        c.userDeviceKeys[owner]!.deviceKeys['tablet'] = _Device(
          curve25519Key: 'different',
        );
      };
      await expectLater(own.deliver(), throwsStateError);
      expect(c.attempts, isEmpty);
    },
  );
  test('revocation after reset prevents retry', () async {
    final c = _Client(_Db())..reset = true;
    final own = VerifiedTransfer(c, _Request(c, c.device));
    await expectLater(own.deliver(), throwsA(isA<http.ClientException>()));
    c.device.blocked = true;
    await expectLater(own.deliver(), throwsStateError);
    expect(c.attempts, hasLength(1));
  });
  // Characterization only. A positive replay count blocks release.
  test(
    'SDK 10.2.2 generic queue replays an opaque forward after revocation on restart',
    () async {
      final db = _Db(), c = _Client(db)..reset = true;
      await expectLater(
        _Request(c, c.device).forwardKey(),
        throwsA(isA<http.ClientException>()),
      );
      expect(db.queue.single.type, m.EventTypes.Encrypted);
      final restart = _Client(db);
      restart.device.blocked = true;
      await restart.processToDeviceQueue();
      expect(
        restart.attempts,
        hasLength(1),
        reason:
            'If replay stops, review SDK behavior and update the release gate.',
      );
      expect(db.queue, isEmpty);
    },
  );
}
