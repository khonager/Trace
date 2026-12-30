import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as m;
import 'package:matrix/encryption.dart' as crypto;
import 'package:trace/infrastructure/matrix/late_call_signals.dart';

class _Db implements m.DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Client extends m.Client {
  _Client() : super('fixture', database: _Db());
  @override
  String get userID => '@bob:example.org';
  @override
  String get prevBatch => 'live';
  @override
  bool get encryptionEnabled => true;
  @override
  final _Crypto encryption = _Crypto();
  @override
  List<String> get ignoredUsers => [];
  late final room = _Room(this);
  @override
  m.Room? getRoomById(String id) => room.id == id ? room : null;
}

class _Room extends m.Room {
  _Room(m.Client c)
    : super(
        client: c,
        id: '!dm:example.org',
        summary: m.RoomSummary.fromJson({'m.joined_member_count': 2}),
      );
  @override
  bool get encrypted => true;
  @override
  String get directChatMatrixID => '@alice:example.org';
}

class _Keys implements crypto.KeyManager {
  @override
  dynamic noSuchMethod(Invocation i) =>
      i.memberName == #getInboundGroupSession ? null : super.noSuchMethod(i);
}

class _Crypto implements crypto.Encryption {
  @override
  final crypto.KeyManager keyManager = _Keys();
  bool ready = false;
  @override
  m.Event decryptRoomEventSync(m.Event e) => !ready
      ? e
      : m.Event(
          type: e.eventId == 'text'
              ? m.EventTypes.Message
              : m.EventTypes.CallInvite,
          room: e.room,
          senderId: e.senderId,
          eventId: e.eventId,
          originServerTs: e.originServerTs,
          content: {
            'offer': {'type': 'offer', 'sdp': 'fixture'},
            'call_id': 'call',
            'lifetime': e.eventId == 'expired' ? 1 : 30000,
          },
        );
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test(
    'only live eligible delayed invites reach the SDK call stream, once',
    () async {
      final client = _Client();
      final room = client.room;
      var allowed = true;
      final bridge = LateCallSignals(client, (_) => allowed);
      final seen = <String>[];
      final sub = client.onCallEvents.stream.listen(
        (batch) =>
            seen.addAll(batch.whereType<m.Event>().map((e) => e.eventId)),
      );
      addTearDown(() async {
        await bridge.close();
        await sub.cancel();
      });
      void emit(String id) => client.onTimelineEvent.add(
        m.Event(
          type: m.EventTypes.Encrypted,
          room: room,
          senderId: room.directChatMatrixID,
          eventId: id,
          originServerTs: DateTime.now().subtract(const Duration(seconds: 1)),
          content: {'session_id': 'fixture', 'can_request_session': true},
        ),
      );
      for (final id in ['text', 'invite', 'expired']) {
        emit(id);
      }
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(seen, isEmpty);
      client.encryption.ready = true;
      room.onSessionKeyReceived.add('unrelated');
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(seen, isEmpty);
      room.onSessionKeyReceived.add('fixture');
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(seen, ['invite']);
      emit('invite');
      emit('cancelled');
      await Future<void>.delayed(const Duration(milliseconds: 220));
      allowed = false;
      bridge.prune();
      allowed = true;
      room.onSessionKeyReceived.add('fixture');
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(seen, ['invite']);
    },
  );
}
