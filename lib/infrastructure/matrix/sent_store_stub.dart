import 'dart:typed_data';

class SentStore {
  Future<void> put(
    String account,
    String room,
    String event,
    Uint8List ciphertext,
  ) async {}
  Future<Uint8List?> read(String account, String room, String event) async =>
      null;
  Future<void> remove(String account, String room, String event) async {}
  Future<void> purge(String account) async {}
}
