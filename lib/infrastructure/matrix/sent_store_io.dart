import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:path_provider/path_provider.dart';

/// Purgeable Matrix ciphertext only. No filenames, URLs, keys or plaintext.
/// A single queue serializes commits with redactions and account removal.
class SentStore {
  SentStore({
    this.root = getApplicationCacheDirectory,
    this.limit = 48 * 1024 * 1024,
  });
  final Future<Directory> Function() root;
  final int limit;
  static Future<void> _tail = Future.value();
  static const lifetime = Duration(days: 7);
  static const maxFile = 12 * 1024 * 1024;
  static final _entry = RegExp(r'^[a-f0-9]{64}-[a-f0-9]{64}$');

  Future<String> _digest(String id) async => (await Sha256().hash(
    utf8.encode(id),
  )).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  Future<T?> _run<T>(
    String account,
    Future<T?> Function(Directory, String) work,
  ) {
    final next = _tail.then<T?>((_) async {
      try {
        if (account.isEmpty) return null;
        final dir = Directory('${(await root()).path}/trace-sent-v1');
        return await work(dir, await _digest(account));
      } on Exception {
        return null;
      }
    });
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<File> _file(
    Directory dir,
    String owner,
    String room,
    String event,
  ) async =>
      File('${dir.path}/$owner-${await _digest(jsonEncode([room, event]))}');
  Future<void> put(
    String account,
    String room,
    String event,
    Uint8List ciphertext,
  ) async {
    if (ciphertext.isEmpty ||
        ciphertext.length > maxFile ||
        ciphertext.length > limit) {
      return;
    }
    await _run<void>(account, (dir, owner) async {
      await dir.create(recursive: true);
      final f = await _file(dir, owner, room, event);
      final entries = <(File, FileStat)>[];
      await for (final file in dir.list(followLinks: false)) {
        if (file is File &&
            _entry.hasMatch(file.uri.pathSegments.last) &&
            file.path != f.path) {
          entries.add((file, await file.stat()));
        }
      }
      entries.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
      var used = ciphertext.length;
      var count = 1;
      for (final (file, info) in entries) {
        if (DateTime.now().difference(info.modified) >= lifetime ||
            used + info.size > limit ||
            count >= 64) {
          await file.delete();
        } else {
          used += info.size;
          count++;
        }
      }
      await f.writeAsBytes(ciphertext);
    });
  }

  Future<Uint8List?> read(String account, String room, String event) =>
      _run<Uint8List>(account, (dir, owner) async {
        final f = await _file(dir, owner, room, event);
        final stat = await f.stat();
        if (stat.type != FileSystemEntityType.file) return null;
        if (stat.size <= 0 ||
            stat.size > maxFile ||
            DateTime.now().difference(stat.modified) >= lifetime) {
          await f.delete();
          return null;
        }
        return f.readAsBytes();
      });
  Future<void> remove(String account, String room, String event) async {
    await _run<void>(account, (dir, owner) async {
      final f = await _file(dir, owner, room, event);
      if (await f.exists()) await f.delete();
    });
  }

  Future<void> purge(String account) async {
    await _run<void>(account, (dir, owner) async {
      await for (final f in dir.list(followLinks: false)) {
        final name = f.uri.pathSegments.last;
        if (f is File && name.startsWith('$owner-') && _entry.hasMatch(name)) {
          await f.delete();
        }
      }
    });
  }
}
