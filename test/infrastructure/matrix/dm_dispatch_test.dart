import 'package:matrix/encryption.dart' as e;
import 'package:http/http.dart' as http;
import 'package:trace/infrastructure/matrix/dm_dispatch_client.dart';
import 'package:matrix/encryption/utils/outbound_group_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as m;
import 'package:trace/infrastructure/matrix/matrix_dart_client_adapter.dart';

class _Db implements m.DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Key implements m.DeviceKeys {
  _Key(this.userId, this.deviceId, {this.encryptToDevice = true});
  @override
  final String deviceId;
  @override
  String get curve25519Key => deviceId;
  @override
  bool get blocked => !encryptToDevice;
  @override
  final String userId;
  @override
  final bool encryptToDevice;
  @override
  bool get isValid => true;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Sender extends DmDispatchClient {
  _Sender(this.userID, this.peer, this.deviceID)
    : super('fixture', database: _Db());
  @override
  final String userID;
  final String peer;
  late final room = _Room(this);
  @override
  final String deviceID;
  @override
  bool get encryptionEnabled => true;
  @override
  late final _Crypto encryption = _Crypto(this);
  @override
  m.Room? getRoomById(String id) => room;
  final transactions = <String>[];
  final accepted = <String>{};
  int failures = 0;
  void discover(List<_Sender> clients) {
    for (final c in clients) {
      final list = userDeviceKeys.putIfAbsent(
        c.userID,
        () => m.DeviceKeysList(c.userID, this)..outdated = false,
      );
      list.deviceKeys[c.deviceID] = _Key(c.userID, c.deviceID);
    }
  }

  @override
  Future<void> submitEncrypted(String type, String tx, Envelopes data) async {
    transactions.add(tx);
    if (failures > 0) {
      failures--;
      throw http.ClientException('synthetic reset');
    }
    for (final byUser in data.values) {
      accepted.addAll(byUser.keys);
    }
  }

  Future<void> send() =>
      MatrixDartClientAdapter(this).sendText(roomId: room.id, body: 'fixture');
}

class _Crypto implements e.Encryption {
  _Crypto(_Sender client) : keyManager = _Keys(client);
  @override
  final _Keys keyManager;
  String? missing;
  int attempts = 0;
  @override
  Future<Envelopes> encryptToDeviceMessage(
    List<m.DeviceKeys> devices,
    String type,
    Map<String, dynamic> payload,
  ) async {
    attempts++;
    final data = <String, Map<String, Map<String, dynamic>>>{};
    for (final d in devices) {
      if (d.deviceId == missing) continue;
      (data[d.userId] ??= {})[d.deviceId!] = {
        'algorithm': 'm.olm.v1.curve25519-aes-sha2',
        'ciphertext': {
          d.curve25519Key: {'type': 0, 'body': 'fixture'},
        },
      };
    }
    return data;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Session implements OutboundGroupSession {
  @override
  bool get isValid => true;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Keys implements e.KeyManager {
  _Keys(this.c);
  final _Sender c;
  OutboundGroupSession? session = _Session();
  @override
  OutboundGroupSession? getOutboundGroupSession(String id) => session;
  @override
  Future<bool> clearOrUseOutboundGroupSession(
    String roomId, {
    bool wipe = false,
    bool use = true,
  }) async {
    expect(wipe, true);
    session = null;
    return true;
  }

  @override
  Future<OutboundGroupSession> createOutboundGroupSession(String roomId) async {
    session = null;
    await c.sendToDeviceEncryptedChunked(
      await c.room.getUserDeviceKeys(),
      m.EventTypes.RoomKey,
      {'room_id': roomId},
    );
    return session = _Session();
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Room extends m.Room {
  _Room(_Sender sender)
    : super(
        id: '!test:example.org',
        client: sender,
        membership: m.Membership.join,
      );
  int sent = 0;
  bool confirmed = true;

  @override
  bool get encrypted => true;
  @override
  String get directChatMatrixID => (client as _Sender).peer;
  @override
  Future<List<m.DeviceKeys>> getUserDeviceKeys() async => [
    for (final list in client.userDeviceKeys.values) ...list.deviceKeys.values,
  ];
  @override
  Future<String?> sendTextEvent(
    String message, {
    String? txid,
    m.Event? inReplyTo,
    String? editEventId,
    bool parseMarkdown = true,
    bool parseCommands = true,
    String msgtype = m.MessageTypes.Text,
    String? threadRootEventId,
    String? threadLastEventId,
    StringBuffer? commandStdout,
    bool addMentions = true,
    bool displayPendingEvent = true,
  }) async {
    sent++;
    return confirmed ? 'fixture' : null;
  }
}

void main() {
  const a = '@a:example.org', b = '@b:example.org';
  test(
    'first DM after sibling appears, both directions, partial envelope and transport retry',
    () async {
      final one = _Sender(a, b, 'one'),
          two = _Sender(b, a, 'two'),
          three = _Sender(b, a, 'three');
      one.discover([one, two]);
      await one.send();
      expect(one.accepted, {'two'});
      one.accepted.clear();
      for (final c in [one, two, three]) {
        c.discover([one, two, three]);
      }
      one.userDeviceKeys[b]!.deviceKeys['excluded'] = _Key(
        b,
        'excluded',
        encryptToDevice: false,
      );
      one.encryption.missing = 'three';
      await expectLater(one.send(), throwsException);
      expect(one.room.sent, 1);
      expect(one.accepted, isEmpty);
      one.encryption.missing = null;
      one.failures = 1;
      await one.send();
      expect(one.transactions.last, one.transactions[1]);
      expect(one.accepted, {'two', 'three'});
      await one.send();
      expect(one.transactions.length, 3);
      await two.send();
      await three.send();
      expect(two.accepted, {'one', 'three'});
      expect(three.accepted, {'one', 'two'});
    },
  );
  test(
    'failed incremental share invalidates outbound coverage before next send',
    () async {
      final one = _Sender(a, b, 'one'),
          two = _Sender(b, a, 'two'),
          three = _Sender(b, a, 'three');
      one.discover([one, two]);
      await one.send();
      one.discover([three]);
      one.failures = 2;
      await expectLater(
        one.sendToDeviceEncryptedChunked(
          [one.userDeviceKeys[b]!.deviceKeys['three']!],
          m.EventTypes.RoomKey,
          {'room_id': one.room.id},
        ),
        throwsException,
      );
      expect(one.encryption.keyManager.session, isNull);
      await one.send();
      expect(one.accepted, {'two', 'three'});
    },
  );
}
