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
  _Recipient() : super('receiver', database: _Db());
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
    senderId: '@sender:example.org',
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
