import 'dart:typed_data';
import 'media_search.dart';

const roomPack = 'm.room.image_pack';
const globalPacks = 'm.image_pack.rooms';
const oldRoomPack = 'im.ponies.room_emotes';
const oldGlobalPacks = 'im.ponies.emote_rooms';

abstract interface class MatrixPacks {
  List<MediaSearchResult> stickers(String roomId);
  bool canPublishPack(String roomId);
  Future<void> publishSticker(
    String roomId,
    String code,
    String mime,
    Uint8List bytes,
  );
  Future<void> enablePack(String room, String key);
  Future<void> sendPackSticker(
    String room,
    MediaSearchResult result,
    DownloadedMedia media,
  );
}

Iterable<MediaSearchResult> readPack(
  String room,
  String stateKey,
  Map content, {
  String? label,
}) sync* {
  final pack = content['pack'];
  final images = content['images'];
  if (images is! Map) return;
  final meta = pack is Map ? pack : const {};
  final name = meta['display_name'] ?? label ?? 'Matrix';
  final credit = meta['attribution'];
  for (final MapEntry(:key, :value) in images.entries) {
    if (value is! Map || key is! String || value['url'] is! String) continue;
    final usage = value['usage'] ?? meta['usage'];
    if (usage is List && usage.isNotEmpty && !usage.contains('sticker')) {
      continue;
    }
    final url = Uri.tryParse(value['url'] as String);
    if (url == null ||
        url.scheme != 'mxc' ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment ||
        url.pathSegments.length != 1 ||
        !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(url.pathSegments.single)) {
      continue;
    }
    final info = value['info'];
    final mime = info is Map ? info['mimetype'] : null;
    if (mime != null &&
        ![
          'image/png',
          'image/webp',
          'image/jpeg',
          'image/gif',
        ].contains(mime)) {
      continue;
    }
    yield MediaSearchResult(
      id: key,
      title: value['body']?.toString() ?? key,
      previewUri: url,
      downloadUri: url,
      mimeType: mime?.toString() ?? 'image/png',
      source: credit == null ? '$name' : '$name · $credit',
      pack: (room: room, key: stateKey),
    );
  }
}
