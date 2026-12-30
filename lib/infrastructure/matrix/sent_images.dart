import 'dart:async';
import 'dart:typed_data';
import 'package:matrix/matrix.dart' as m;
import 'sent_store_io.dart' if (dart.library.js_interop) 'sent_store_stub.dart';

class _Original extends m.MatrixImageFile {
  _Original({
    required super.bytes,
    required super.name,
    required super.mimeType,
  });
  Uint8List? ciphertext;
  @override
  Future<m.EncryptedFile> encrypt() async {
    final encrypted = await super.encrypt();
    ciphertext = encrypted.data;
    return encrypted;
  }
}

class SentImages {
  SentImages(this.account, {SentStore? store}) : _store = store ?? SentStore();
  final String account;
  final SentStore _store;
  final _pending = <(String, String), m.MatrixFile>{};
  bool _closed = false;
  int _revision = 0;

  Future<String?> send(
    m.Room room,
    m.MatrixFile file,
    String tx, {
    required bool original,
  }) async {
    final key = (room.id, tx);
    final revision = _revision;
    final small = file is m.MatrixImageFile && file.size <= 12 * 1024 * 1024;
    final upload = original && small && room.encrypted && account.isNotEmpty
        ? _Original(bytes: file.bytes, name: file.name, mimeType: file.mimeType)
        : file;
    if (!_closed && small && _pending.length < 2) _pending[key] = file;
    try {
      final id = await room.sendFileEvent(
        upload,
        txid: tx,
        displayPendingEvent: true,
      );
      if (id != null &&
          upload is _Original &&
          !_closed &&
          revision == _revision) {
        final encrypted = upload.ciphertext;
        if (encrypted != null) {
          unawaited(_store.put(account, room.id, id, encrypted));
        }
      }
      return id;
    } finally {
      _pending.remove(key);
    }
  }

  void remove(String room, String event) {
    _revision++;
    unawaited(_store.remove(account, room, event));
  }

  void close() {
    _closed = true;
    _pending.clear();
  }

  Future<void> purge() {
    close();
    return _store.purge(account);
  }

  Future<m.MatrixFile> load(m.Event event, bool thumbnail) async {
    final room = event.room;
    bool own() =>
        !_closed &&
        account.isNotEmpty &&
        room.client.userID == account &&
        event.senderId == account &&
        !event.redacted &&
        event.type == m.EventTypes.Message &&
        event.messageType == m.MessageTypes.Image;
    if (own() && room.client.contentScannerConfig == null) {
      final pending = _pending[(room.id, event.transactionId ?? event.eventId)];
      if (pending != null) return pending;
      if (event.isAttachmentEncrypted && room.client.encryptionEnabled) {
        final bytes = await _store.read(account, room.id, event.eventId);
        if (bytes != null && own()) {
          try {
            // Keep SDK integrity checks and never retain decryption material.
            // Avoid the download URL resolver's server-version lookup offline.
            final descriptor = event.content['file'] as Map;
            final key = descriptor['key'] as Map;
            if (descriptor['v'] == 'v2' &&
                key['alg'] == 'A256CTR' &&
                (key['key_ops'] as List).contains('decrypt')) {
              final clear = await room.client.nativeImplementations.decryptFile(
                m.EncryptedFile(
                  data: bytes,
                  k: key['k'] as String,
                  iv: descriptor['iv'] as String,
                  sha256: (descriptor['hashes'] as Map)['sha256'] as String,
                ),
              );
              if (clear != null && own()) {
                return m.MatrixFile(
                  bytes: clear,
                  name: event.content['filename'] as String? ?? event.body,
                  mimeType: event.attachmentMimetype,
                );
              }
            }
            remove(room.id, event.eventId);
          } on Object {
            remove(room.id, event.eventId);
          }
        }
      }
    }
    if (_closed || event.redacted) throw StateError('Attachment unavailable.');
    return event.downloadAndDecryptAttachment(getThumbnail: thumbnail);
  }
}
