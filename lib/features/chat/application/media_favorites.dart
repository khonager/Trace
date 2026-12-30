import 'dart:convert';
import 'package:trace/core/secure_storage.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:trace/features/chat/application/media_search.dart';

abstract interface class MediaFavoriteStore {
  Future<List<MediaSearchResult>> load(MediaSearchKind kind);

  Future<void> save(MediaSearchKind kind, List<MediaSearchResult> favorites);
}

const int mediaFavoriteLimitPerKind = 100;

final class SharedPreferencesMediaFavoriteStore implements MediaFavoriteStore {
  static const _preferenceKeyPrefix = 'chat.media_favorites.v1';

  @override
  Future<List<MediaSearchResult>> load(MediaSearchKind kind) async {
    final preferences = await SharedPreferences.getInstance();
    final encoded =
        preferences.getStringList('$_preferenceKeyPrefix.${kind.name}') ??
        const [];
    final safe = encoded
        .map(_decode)
        .whereType<MediaSearchResult>()
        .where(
          (r) => !const {"GIPHY", "KLIPY"}.contains(r.source.toUpperCase()),
        )
        .take(mediaFavoriteLimitPerKind)
        .toList(growable: false);
    if (safe.length != encoded.length) {
      await save(kind, safe);
    }
    return safe;
  }

  @override
  Future<void> save(
    MediaSearchKind kind,
    List<MediaSearchResult> favorites,
  ) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setStringList(
      '$_preferenceKeyPrefix.${kind.name}',
      favorites
          .where(
            (r) => !const {"GIPHY", "KLIPY"}.contains(r.source.toUpperCase()),
          )
          .take(mediaFavoriteLimitPerKind)
          .map(_encode)
          .toList(growable: false),
    );
  }

  String _encode(MediaSearchResult result) => jsonEncode({
    'id': result.id,
    'title': result.title,
    'previewUri': result.previewUri.toString(),
    'downloadUri': result.downloadUri.toString(),
    'mimeType': result.mimeType,
    'source': result.source,
    'width': result.width,
    'height': result.height,
  });

  MediaSearchResult? _decode(String encoded) {
    try {
      final value = jsonDecode(encoded);
      if (value is! Map<String, dynamic>) return null;
      final id = value['id'];
      final title = value['title'];
      final previewUri = value['previewUri'];
      final downloadUri = value['downloadUri'];
      final mimeType = value['mimeType'];
      final source = value['source'];
      if (id is! String ||
          title is! String ||
          previewUri is! String ||
          downloadUri is! String ||
          mimeType is! String ||
          source is! String) {
        return null;
      }
      final parsedPreviewUri = Uri.tryParse(previewUri);
      final parsedDownloadUri = Uri.tryParse(downloadUri);
      if (parsedPreviewUri == null || parsedDownloadUri == null) return null;
      return MediaSearchResult(
        id: id,
        title: title,
        previewUri: parsedPreviewUri,
        downloadUri: parsedDownloadUri,
        mimeType: mimeType,
        source: source,
        width: value['width'] as int?,
        height: value['height'] as int?,
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }
}

String mediaFavoriteId(MediaSearchResult result) =>
    '${result.source}\u0000${result.id}';

/// Store references only. Resolve from currently accessible Matrix packs.
class PackFavorites {
  PackFavorites(String userId)
    : _key = 'trace.pack.favorites.v1.${base64Url.encode(utf8.encode(userId))}';
  final String _key;
  final _ids = <String>{};
  late final Future<void> ready = _read();
  bool _writing = false;
  String _id(MediaSearchResult r) =>
      jsonEncode([r.pack!.room, r.pack!.key, r.id]);
  bool contains(MediaSearchResult r) => r.pack != null && _ids.contains(_id(r));
  Future<void> _read() async {
    final json = await traceSecureStorage.read(key: _key);
    if (json != null) {
      _ids.addAll(
        (jsonDecode(json) as List).whereType<String>().take(
          mediaFavoriteLimitPerKind,
        ),
      );
    }
  }

  Future<void> toggle(MediaSearchResult item) async {
    if (item.pack == null || _writing) return;
    _writing = true;
    try {
      await ready;
      final id = _id(item);
      final next = {..._ids};
      if (!next.remove(id)) {
        if (next.length >= mediaFavoriteLimitPerKind) next.remove(next.first);
        next.add(id);
      }
      await traceSecureStorage.write(
        key: _key,
        value: jsonEncode(next.toList()),
      );
      _ids
        ..clear()
        ..addAll(next);
    } finally {
      _writing = false;
    }
  }
}
