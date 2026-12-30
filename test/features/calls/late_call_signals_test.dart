import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as m;
import 'package:matrix/encryption.dart' as crypto;
import 'package:trace/infrastructure/matrix/late_call_signals.dart';

class _Db implements m.DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Client extends m.Client {
  _Client([this.me = 'bob']) : super('fixture', database: _Db());
  @override
  String get userID => '@$me:example.org';
  final String me;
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
  String get directChatMatrixID => client.userID == '@alice:example.org'
      ? '@bob:example.org'
      : '@alice:example.org';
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
          type: switch (e.eventId) {
            'text' => m.EventTypes.Message,
            'stop' => m.EventTypes.CallHangup,
            'answer' => m.EventTypes.CallAnswer,
            _ => m.EventTypes.CallInvite,
          },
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
    'two synthetic peers receive delayed invite and answer once in both directions',
    () async {
      final a = _Client('alice'), b = _Client();
      for (final pair in [(a, b), (b, a)]) {
        final caller = pair.$1, callee = pair.$2;
        final seen = <String>[];
        final bridges = <LateCallSignals>[];
        final subs = <Future<void> Function()>[];
        for (final peer in [caller, callee]) {
          final bridge = LateCallSignals(peer, (_) => true);
          bridges.add(bridge);
          peer.encryption.ready = true;
          final subscription = peer.onCallEvents.stream.listen(
            (events) => seen.addAll(
              events.whereType<m.Event>().map((e) => '${peer.me}/${e.eventId}'),
            ),
          );
          subs.add(subscription.cancel);
        }
        m.Event signal(_Client peer, String id) => m.Event(
          type: m.EventTypes.Encrypted,
          room: peer.room,
          senderId: peer.room.directChatMatrixID,
          eventId: id,
          originServerTs: DateTime.now(),
          content: {'session_id': 'fresh', 'can_request_session': true},
        );
        Future<void> deliver(_Client peer, String id) async {
          peer.onTimelineEvent.add(signal(peer, id));
          await Future<void>.delayed(Duration.zero);
          peer.room.onSessionKeyReceived.add('fresh');
          await Future<void>.delayed(const Duration(milliseconds: 230));
        }

        await deliver(callee, 'invite');
        await deliver(caller, 'answer');
        await deliver(caller, 'answer');
        await deliver(callee, 'stop');
        await deliver(callee, 'stale');
        expect(seen, [
          '${callee.me}/invite',
          '${caller.me}/answer',
          '${callee.me}/stop',
        ]);
        for (final bridge in bridges) {
          await bridge.close();
        }
        for (final cancel in subs) {
          await cancel();
        }
      }
    },
  );
  test(
    'normal sync wins over a pending retry and coalesces missing key requests',
    () async {
      final client = _Client();
      var requests = 0;
      final bridge = LateCallSignals(
        client,
        (_) => true,
        recover: (event) async {
          requests++;
        },
      );
      final seen = <String>[];
      final sub = client.onCallEvents.stream.listen(
        (events) =>
            seen.addAll(events.whereType<m.Event>().map((e) => e.eventId)),
      );
      m.Event event(String id) => m.Event(
        type: m.EventTypes.Encrypted,
        room: client.room,
        senderId: client.room.directChatMatrixID,
        eventId: id,
        originServerTs: DateTime.now(),
        content: {'session_id': 'late', 'can_request_session': true},
      );
      client.onTimelineEvent.add(event('invite'));
      client.onTimelineEvent.add(event('text'));
      await Future<void>.delayed(const Duration(milliseconds: 1050));
      expect(requests, 1);
      client.encryption.ready = true;
      client.room.onSessionKeyReceived.add('late');
      client.onCallEvents.add([
        client.encryption.decryptRoomEventSync(event('invite')),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(seen, ['invite']);
      await bridge.close();
      await sub.cancel();
    },
  );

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
