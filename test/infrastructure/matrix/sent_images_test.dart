import 'dart:io';
import 'package:matrix/matrix.dart' as m;
import 'package:trace/infrastructure/matrix/sent_images.dart';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace/infrastructure/matrix/sent_store_io.dart';

void main() {
  late Directory dir;
  SentStore open() => SentStore(root: () async => dir, limit: 7);
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('trace-test');
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  for (final mime in ['image/gif', 'image/jpeg']) {
    test('local sender replay uses SDK decrypt offline for $mime', () async {
      final client = _Sender();
      final room = m.Room(id: '!dm:example.org', client: client);
      final event = m.Event(
        room: room,
        type: m.EventTypes.Message,
        eventId: 'fixture',
        senderId: client.userID,
        originServerTs: DateTime.utc(2026),
        content: {
          'msgtype': 'm.image',
          'body': 'fixture',
          'info': {'mimetype': mime},
          'file': {
            'v': 'v2',
            'url': 'mxc://example.org/fixture',
            'key': {
              'alg': 'A256CTR',
              'key_ops': ['decrypt'],
              'k': 'fixture',
            },
            'iv': 'fixture',
            'hashes': {'sha256': 'fixture'},
          },
        },
      );
      await open().put(
        client.userID,
        room.id,
        event.eventId,
        Uint8List.fromList([7, 8]),
      );
      final images = SentImages(client.userID, store: open());
      final file = await images.load(event, true);
      expect(file.bytes, [4, 5]);
      expect(file.mimeType, mime);
      expect(client.native.calls, 1);
      images.remove(room.id, event.eventId);
      expect(await open().read(client.userID, room.id, event.eventId), isNull);
    });
  }
  test(
    'in-flight provider image renders locally and is never retained',
    () async {
      final client = _Sender();
      final images = SentImages(client.userID, store: open());
      final room = _Room(client);
      final original = m.MatrixImageFile(
        bytes: Uint8List.fromList([2, 8]),
        name: 'fixture.gif',
        mimeType: 'image/gif',
      );
      room.inspect = () async {
        final event = m.Event(
          room: room,
          type: m.EventTypes.Message,
          eventId: 'tx',
          senderId: client.userID,
          originServerTs: DateTime.utc(2026),
          content: {'msgtype': 'm.image', 'body': 'fixture'},
        );
        expect(await images.load(event, true), same(original));
      };
      expect(await images.send(room, original, 'tx', original: false), 'sent');
      expect(await open().read(client.userID, room.id, 'sent'), isNull);
      expect(dir.listSync(), isEmpty);
    },
  );
  final data = Uint8List.fromList([1, 2, 3]);
  test(
    'restart, isolation, redaction and logout affect only sent ciphertext',
    () async {
      final db = File('${dir.path}/matrix.sqlite');
      await db.writeAsString('fixture');
      await open().put('alice', 'dm', 'evt', data);
      final files = dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path != db.path);
      expect(files.single.path, isNot(contains('alice')));
      expect(await open().read('alice', 'dm', 'evt'), data);
      expect(await open().read('bob', 'dm', 'evt'), isNull);
      expect(await open().read('alice', 'group', 'evt'), isNull);
      await open().put('bob', 'dm', 'evt', data);
      await open().remove('alice', 'dm', 'evt');
      expect(await open().read('alice', 'dm', 'evt'), isNull);
      final write = open().put('alice', 'dm', 'evt', data);
      await open().purge('alice');
      await write;
      expect(await open().read('alice', 'dm', 'evt'), isNull);
      expect(await open().read('bob', 'dm', 'evt'), data);
      expect(await db.readAsString(), 'fixture');
    },
  );
  test('oversize, oldest first eviction and stale reads', () async {
    final cache = open();
    await cache.put('a', 'r', 'big', Uint8List(8));
    expect(await cache.read('a', 'r', 'big'), isNull);
    await cache.put('a', 'r', '1', data);
    await cache.put('a', 'r', '2', data);
    await cache.put('a', 'r', '3', data);
    expect(await cache.read('a', 'r', '3'), data);
    final files = dir.listSync(recursive: true).whereType<File>();
    expect(files.length, 2);
    for (final file in files) {
      await file.setLastModified(
        DateTime.now().subtract(const Duration(days: 8)),
      );
    }
    expect(await cache.read('a', 'r', '3'), isNull);
  });
}

class _Db implements m.DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Sender extends m.Client {
  _Sender() : super('test', database: _Db());
  @override
  String get userID => '@a:example.org';
  @override
  bool get encryptionEnabled => true;
  final native = _Native();
  @override
  m.NativeImplementations get nativeImplementations => native;
}

class _Native implements m.NativeImplementations {
  int calls = 0;
  @override
  Future<Uint8List?> decryptFile(
    m.EncryptedFile file, {
    bool retryInDummy = true,
  }) async {
    calls++;
    expect(file.data, [7, 8]);
    expect(file.sha256, 'fixture');
    return Uint8List.fromList([4, 5]);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Room extends m.Room {
  _Room(m.Client client) : super(id: '!dm:example.org', client: client);
  late Future<void> Function() inspect;
  @override
  bool get encrypted => true;
  @override
  Future<String?> sendFileEvent(
    m.MatrixFile file, {
    String? txid,
    m.Event? inReplyTo,
    String? editEventId,
    int? shrinkImageMaxDimension,
    m.MatrixImageFile? thumbnail,
    Map<String, dynamic>? extraContent,
    String? threadRootEventId,
    String? threadLastEventId,
    bool displayPendingEvent = true,
  }) async {
    await inspect();
    return 'sent';
  }
}
