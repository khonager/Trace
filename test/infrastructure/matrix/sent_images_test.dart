import 'dart:io';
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
