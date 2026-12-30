import 'dart:typed_data';
import 'matrix_client_port.dart';

/// Only the explicit system photo/file picker may opt in to disk retention.
abstract interface class OriginalAttachmentSender {
  Future<void> sendOriginal({
    required String roomId,
    required String name,
    required Uint8List bytes,
    required String mimeType,
  });
}

extension PickedFile on MatrixClientPort {
  Future<void> sendPickedFile({
    required String roomId,
    required String name,
    required Uint8List bytes,
    required String mimeType,
  }) {
    final client = this;
    if (client is OriginalAttachmentSender && mimeType.startsWith('image/')) {
      return (client as OriginalAttachmentSender).sendOriginal(
        roomId: roomId,
        name: name,
        bytes: bytes,
        mimeType: mimeType,
      );
    }
    return sendFile(
      roomId: roomId,
      name: name,
      bytes: bytes,
      mimeType: mimeType,
    );
  }
}
