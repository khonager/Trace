import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as m;
import 'package:trace/infrastructure/matrix/matrix_dart_client_adapter.dart';

class _Db implements m.DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Key implements m.DeviceKeys {
  _Key(this.userId, this.encryptToDevice);
  @override
  final String userId;
  @override
  final bool encryptToDevice;
  @override
  bool get isValid => true;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Sender extends m.Client {
  _Sender(this.userID, this.peer) : super('fixture', database: _Db());
  @override
  final String userID;
  final String peer;
  late final room = _Room(this);
  int queries = 0;
  bool eligible = false;
  @override
  bool get encryptionEnabled => true;
  @override
  bool get fileEncryptionEnabled => true;
  @override
  m.Room? getRoomById(String id) => room;
  @override
  Future<void> updateUserDeviceKeys({Set<String>? additionalUsers}) async {
    expect(additionalUsers, {peer});
    queries++;
    userDeviceKeys[peer] = m.DeviceKeysList(peer, this)
      ..outdated = false
      ..deviceKeys = {'device': _Key(peer, eligible)};
  }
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
  bool member = true;
  @override
  bool get encrypted => true;
  @override
  String get directChatMatrixID => (client as _Sender).peer;
  @override
  Future<List<m.DeviceKeys>> getUserDeviceKeys() async => [
    _Key(client.userID!, true),
    if (member) ...client.userDeviceKeys[directChatMatrixID]!.deviceKeys.values,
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
  for (final iosFirst in [true, false]) {
    test(
      'encrypted DM recipient readiness, iOS sender=$iosFirst (synthetic)',
      () async {
        const ios = '@ios:example.org', android = '@android:example.org';
        final client = _Sender(
          iosFirst ? ios : android,
          iosFirst ? android : ios,
        );
        final room = client.room;
        final adapter = MatrixDartClientAdapter(client);
        client.userDeviceKeys[client.peer] = m.DeviceKeysList(
          client.peer,
          client,
        )..outdated = false;
        Future<void> send() =>
            adapter.sendText(roomId: room.id, body: 'fixture');
        final blocked = throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'reason',
            contains('No eligible device'),
          ),
        );
        await expectLater(send(), blocked);
        await expectLater(
          adapter.sendFile(
            roomId: room.id,
            name: 'test.gif',
            bytes: Uint8List(10),
            mimeType: 'image/gif',
          ),
          blocked,
        );
        expect(room.sent, 0);
        expect(client.queries, 2);
        client.eligible = true;
        // A new verified key may arrive before the sync change flag.
        room.member = false;
        await expectLater(send(), blocked);
        room.member = true;
        await send();
        await send();
        expect(client.queries, 3);
        expect(room.sent, 2);
        room.confirmed = false;
        await expectLater(
          send(),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'reason',
              contains('Delivery was not confirmed'),
            ),
          ),
        );
      },
    );
  }
}
