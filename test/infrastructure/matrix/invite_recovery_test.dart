import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption.dart' as crypto;
import 'package:matrix/matrix.dart' as m;
// The SDK timeline constructor needs its internal chunk type in this fixture.
// ignore: implementation_imports
import 'package:matrix/src/models/timeline_chunk.dart';
import 'package:trace/infrastructure/matrix/matrix_dart_client_adapter.dart';

class _Db implements m.DatabaseApi {
  @override
  Future<m.User?> getUser(String id, m.Room room) async =>
      m.User(id, room: room, membership: "join", displayName: "Fixture");
  @override
  Future<void> transaction(Future<void> Function() action) => action();
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Recipient extends m.Client {
  _Recipient() : super('receiver', database: _Db()) {
    userDeviceKeys[userID] = m.DeviceKeysList(userID, this)
      ..outdated = false
      ..deviceKeys = {deviceID: _Own()};
  }
  @override
  String get userID => '@receiver:example.org';
  @override
  String get deviceID => 'TEST';
  @override
  final _Crypto encryption = _Crypto();
  @override
  bool get encryptionEnabled => true;
  @override
  bool isUnknownSession = false;
  late final room = _Room(this);
  @override
  m.Room? getRoomById(String id) => id == room.id ? room : null;
  @override
  Future<void> dispose({bool closeDatabase = true}) async {}
}

class _Own implements m.DeviceKeys {
  @override
  bool blocked = false;
  @override
  bool get isValid => true;
  @override
  dynamic noSuchMethod(Invocation i) =>
      i.memberName == #hasValidSignatureChain ? true : super.noSuchMethod(i);
}

class _Room extends m.Room {
  _Room(m.Client c)
    : super(
        id: '!invite:example.org',
        client: c,
        membership: m.Membership.invite,
      );
  late final events = [message('first'), message('second')];
  m.Event message(String id, {bool clear = false}) => m.Event(
    room: this,
    type: clear ? m.EventTypes.Message : m.EventTypes.Encrypted,
    eventId: id,
    senderId: id == 'first' ? client.userID! : '@sender:example.org',
    originServerTs: DateTime.utc(2026),
    content: clear
        ? {'msgtype': 'm.text', 'body': 'fixture'}
        : {
            'msgtype': m.MessageTypes.BadEncrypted,
            'session_id': 'fixture-session',
            'can_request_session': true,
          },
  );
  late m.Timeline timeline;
  @override
  Future<m.Timeline> getTimeline({
    void Function(int)? onChange,
    void Function(int)? onRemove,
    void Function(int)? onInsert,
    void Function()? onNewEvent,
    void Function()? onUpdate,
    String? eventContextId,
    int? limit = m.Room.defaultHistoryCount,
  }) async => timeline = m.Timeline(
    room: this,
    onUpdate: onUpdate,
    chunk: TimelineChunk(events: events),
  );
}

class _Crypto implements crypto.Encryption {
  @override
  final _Keys keyManager = _Keys();
  @override
  Future<m.Event> decryptRoomEvent(
    m.Event event, {
    bool store = false,
    m.EventUpdateType updateType = m.EventUpdateType.timeline,
  }) async => keyManager.available
      ? (event.room as _Room).message(event.eventId, clear: true)
      : event;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Keys implements crypto.KeyManager {
  final calls = <String>[];
  @override
  Future<bool> isCached() async => backup;
  bool available = false, backup = false;
  @override
  Future<void> request(
    m.Room room,
    String sessionId,
    String? senderKey, {
    bool tryOnlineBackup = true,
    bool onlineKeyBackupOnly = false,
  }) async {
    calls.add(onlineKeyBackupOnly ? 'backup' : 'peer');
    if (backup && tryOnlineBackup) available = true;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('closing before a delayed key and reopening retries recovery', () async {
    final receiver = _Recipient();
    final room = receiver.room..membership = m.Membership.join;
    final keys = receiver.encryption.keyManager;
    final adapter = MatrixDartClientAdapter(receiver);
    addTearDown(adapter.close);
    final first = await adapter.openTimeline(room.id);
    await Future<void>.delayed(Duration.zero);
    expect(keys.calls, ['backup', 'peer']);
    await first.close();
    keys.available = true;
    room.onSessionKeyReceived.add('fixture-session');
    await Future<void>.delayed(Duration.zero);
    final reopened = await adapter.openTimeline(room.id);
    await Future<void>.delayed(Duration.zero);
    expect(reopened.current.map((e) => e.body), ['fixture', 'fixture']);
    expect(keys.calls.where((call) => call == 'peer'), hasLength(1));
  });
  test(
    'new login waits for approval then a delayed backup without a room event',
    () async {
      final c = _Recipient()..isUnknownSession = true;
      final room = c.room..membership = m.Membership.join;
      final adapter = MatrixDartClientAdapter(c);
      addTearDown(adapter.close);
      final view = await adapter.openTimeline(room.id);
      final keys = c.encryption.keyManager;
      Future<void> sync() async {
        c.onSyncStatus.add(const m.SyncStatusUpdate(m.SyncStatus.finished));
        await Future<void>.delayed(Duration.zero);
      }

      await sync();
      expect(keys.calls, isEmpty);
      c.isUnknownSession = false;
      await sync();
      expect(keys.calls, ['backup', 'peer']);
      final device = c.userDeviceKeys[c.userID]!.deviceKeys[c.deviceID]!;
      device.blocked = true;
      keys.backup = true;
      await sync();
      expect(keys.calls, ['backup', 'peer']);
      device.blocked = false;
      await sync();
      await sync();
      expect(keys.calls, ['backup', 'peer', 'backup']);
      expect(view.current.map((m) => m.body), ['fixture', 'fixture']);
      expect(view.current.map((m) => m.sentByMe).toSet(), {true, false});
    },
  );
  test('cached backup recovers more than one four-session batch', () async {
    final c = _Recipient();
    final room = c.room..membership = m.Membership.join;
    room.events.clear();
    for (var i = 0; i < 6; i++) {
      final e = room.message('old$i');
      e.content['session_id'] = 'session$i';
      room.events.add(e);
    }
    final keys = c.encryption.keyManager..backup = true;
    final adapter = MatrixDartClientAdapter(c);
    addTearDown(adapter.close);
    final view = await adapter.openTimeline(room.id);
    await Future<void>.delayed(Duration.zero);
    expect(keys.calls, List.filled(6, 'backup'));
    expect(view.current.where((m) => m.isUndecryptable), isEmpty);
  });
  for (final backup in [false, true]) {
    test(
      'invite then join, backup=$backup, key arrival refreshes both events once',
      () async {
        final receiver = _Recipient();
        final room = receiver.room;
        final keys = receiver.encryption.keyManager;
        keys.backup = backup;
        final adapter = MatrixDartClientAdapter(receiver);
        addTearDown(adapter.close);
        final view = await adapter.openTimeline(room.id);
        await Future<void>.delayed(Duration.zero);
        expect(keys.calls, isEmpty);
        expect(view.current.every((e) => e.isUndecryptable), isTrue);
        room.membership = m.Membership.join;
        receiver.isUnknownSession = true;
        room.timeline.onUpdate!();
        await Future<void>.delayed(Duration.zero);
        expect(keys.calls, isEmpty);
        receiver.isUnknownSession = false;
        room.timeline.onUpdate!();
        room.timeline.onUpdate!();
        await Future<void>.delayed(Duration.zero);
        expect(keys.calls, backup ? ['backup'] : ['backup', 'peer']);
        if (!backup) {
          expect(view.current.first.isUndecryptable, isTrue);
          keys.available = true;
          room.onSessionKeyReceived.add('fixture-session');
          await Future<void>.delayed(Duration.zero);
        }
        expect(view.current.map((e) => e.body), ['fixture', 'fixture']);
      },
    );
  }
}
