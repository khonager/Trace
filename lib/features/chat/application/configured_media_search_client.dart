import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:trace/features/chat/application/media_search.dart';
import 'package:trace/features/chat/application/relay_media_search_client.dart';

/// Select exactly one search service. Never fan a query out to a relay.
///
/// Brave credentials remain on the relay. GIPHY requires client-side API
/// calls, so its integration key is supplied as a compile-time app setting.
final class ConfiguredMediaSearchClient implements MediaSearchPort {
  ConfiguredMediaSearchClient({
    RelayMediaSearchClient? relay,
    GiphyMediaSearchClient? giphy,
  }) : _providers = [
         giphy ?? GiphyMediaSearchClient(),
         relay ?? RelayMediaSearchClient(),
       ];

  final List<MediaSearchPort> _providers;

  Iterable<MediaSearchPort> get _configured =>
      _providers.where((provider) => provider.isConfigured);

  @override
  bool get isConfigured => _configured.isNotEmpty;

  @override
  Future<List<MediaSearchResult>> search({
    required String query,
    required MediaSearchKind kind,
    required MediaSearchSafety safety,
  }) async {
    final providers = _configured.toList(growable: false);
    if (providers.isEmpty) {
      throw const MediaSearchException('Media search is not configured.');
    }
    return providers.first.search(query: query, kind: kind, safety: safety);
  }

  bool get usesGiphy => _configured.firstOrNull is GiphyMediaSearchClient;

  @override
  Future<DownloadedMedia> download(MediaSearchResult result) {
    final provider = result.source.toUpperCase() == 'GIPHY'
        ? _providers.whereType<GiphyMediaSearchClient>().firstOrNull
        : _providers.whereType<RelayMediaSearchClient>().firstOrNull;
    if (provider == null || !provider.isConfigured) {
      throw const MediaSearchException(
        'The provider for this result is unavailable.',
      );
    }
    return provider.download(result);
  }
}

final class GiphyMediaSearchClient implements MediaSearchPort {
  GiphyMediaSearchClient({String? apiKey, http.Client? httpClient})
    : _apiKey = apiKey ?? const String.fromEnvironment('TRACE_GIPHY_API_KEY'),
      _httpClient = httpClient ?? http.Client();

  static const _maximumDownloadBytes = 25 * 1024 * 1024;

  final String _apiKey;
  final http.Client _httpClient;

  @override
  bool get isConfigured => _apiKey.trim().isNotEmpty;

  @override
  Future<List<MediaSearchResult>> search({
    required String query,
    required MediaSearchKind kind,
    required MediaSearchSafety safety,
  }) async {
    if (!isConfigured) {
      throw const MediaSearchException('GIPHY search is not configured.');
    }
    final uri = Uri.https(
      'api.giphy.com',
      '/v1/${kind == MediaSearchKind.gif ? 'gifs' : 'stickers'}/search',
      {
        'api_key': _apiKey,
        'q': query.trim(),
        'limit': '24',
        if (safety == MediaSearchSafety.strict) 'rating': 'g',
      },
    );
    final response = await _httpClient
        .get(uri)
        .timeout(
          const Duration(seconds: 15),
          onTimeout: () => throw const MediaSearchException(
            'GIPHY search took too long. Try again.',
          ),
        );
    checkMediaRateLimit(response);
    if (response.statusCode != 200) {
      throw MediaSearchException(
        'GIPHY search failed (${response.statusCode}).',
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map || decoded['data'] is! List) {
      throw const MediaSearchException('GIPHY returned an invalid response.');
    }
    return (decoded['data'] as List)
        .whereType<Map>()
        .map((item) => _decodeResult(Map<String, dynamic>.from(item)))
        .whereType<MediaSearchResult>()
        .toList(growable: false);
  }

  Future<void> _track(Uri url) async {
    try {
      final reply = await _httpClient
          .send(http.Request('GET', url)..followRedirects = false)
          .timeout(const Duration(seconds: 5));
      await reply.stream.drain<void>();
    } catch (_) {
      /* Analytics must never interrupt a send. */
    }
  }

  MediaSearchResult? _decodeResult(Map<String, dynamic> json) {
    final images = json['images'];
    if (images is! Map) return null;
    final preview = images['fixed_width_small'] ?? images['fixed_width'];
    final original = images['original'];
    if (preview is! Map || original is! Map) return null;
    final previewUri = Uri.tryParse(preview['url']?.toString() ?? '');
    final downloadUri = Uri.tryParse(original['url']?.toString() ?? '');
    bool allowed(Uri? uri) =>
        uri != null &&
        uri.scheme == 'https' &&
        uri.userInfo.isEmpty &&
        uri.host.endsWith('.giphy.com');
    if (previewUri == null ||
        downloadUri == null ||
        !allowed(previewUri) ||
        !allowed(downloadUri)) {
      return null;
    }
    return MediaSearchResult(
      id: json['id']?.toString() ?? downloadUri.toString(),
      title: json['title']?.toString().trim().isNotEmpty == true
          ? json['title'].toString().trim()
          : 'GIPHY media',
      previewUri: previewUri,
      downloadUri: downloadUri,
      mimeType: 'image/gif',
      source: 'GIPHY',
      event: (type) {
        final analytics = json['analytics'];
        if (analytics is! Map) return;
        final entry = analytics[type];
        if (entry is! Map) return;
        final url = Uri.tryParse(entry['url']?.toString() ?? '');
        if (url == null ||
            url.scheme != 'https' ||
            url.host != 'giphy-analytics.giphy.com' ||
            url.userInfo.isNotEmpty) {
          return;
        }
        unawaited(_track(url));
      },
      width: int.tryParse(original['width']?.toString() ?? ''),
      height: int.tryParse(original['height']?.toString() ?? ''),
    );
  }

  @override
  Future<DownloadedMedia> download(MediaSearchResult result) async {
    final response = await _httpClient
        .get(result.downloadUri)
        .timeout(
          const Duration(seconds: 30),
          onTimeout: () => throw const MediaSearchException(
            'The selected GIPHY media took too long to download.',
          ),
        );
    if (response.statusCode != 200) {
      throw MediaSearchException(
        'GIPHY media download failed (${response.statusCode}).',
      );
    }
    if (response.bodyBytes.isEmpty) {
      throw const MediaSearchException('The selected media is empty.');
    }
    if (response.bodyBytes.length > _maximumDownloadBytes) {
      throw const MediaSearchException(
        'The selected media is larger than the 25 MB limit.',
      );
    }
    final contentType = response.headers['content-type']
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    if (contentType != 'image/gif') {
      throw MediaSearchException(
        'GIPHY returned an unsupported media type: ${contentType ?? 'unknown'}.',
      );
    }
    return DownloadedMedia(
      bytes: Uint8List.fromList(response.bodyBytes),
      mimeType: contentType!,
    );
  }
}

void checkMediaRateLimit(http.Response response) {
  if (response.statusCode != 429) return;
  final seconds = int.tryParse(response.headers['retry-after'] ?? '') ?? 60;
  throw MediaSearchException(
    'Search limit reached.',
    retryAfter: Duration(seconds: seconds < 1 ? 1 : seconds),
  );
}

class KlipySearch implements MediaSearchPort {
  KlipySearch(this.key, {http.Client? client})
    : _http = client ?? http.Client();
  final String key;
  final http.Client _http;
  @override
  bool get isConfigured => RegExp(r'^[A-Za-z0-9_-]{6,160}$').hasMatch(key);
  @override
  Future<List<MediaSearchResult>> search({
    required String query,
    required MediaSearchKind kind,
    required MediaSearchSafety safety,
  }) async {
    if (!isConfigured) {
      throw const MediaSearchException('Add your KLIPY app key.');
    }
    final type = kind == MediaSearchKind.gif ? 'gifs' : 'stickers';
    try {
      final url = Uri.https('api.klipy.com', '/api/v1/$key/$type/search', {
        'q': query,
        'per_page': '24',
        'page': '1',
        'format_filter': 'gif',
        if (safety == MediaSearchSafety.strict) 'content_filter': 'high',
      });
      final response = await http.Response.fromStream(
        await _http
            .send(http.Request('GET', url)..followRedirects = false)
            .timeout(const Duration(seconds: 12)),
      ).timeout(const Duration(seconds: 12));
      checkMediaRateLimit(response);
      if (response.statusCode != 200) {
        throw const MediaSearchException(
          'Check your KLIPY key and connection.',
        );
      }
      final items = jsonDecode(response.body)['data']['data'] as List;
      final results = <MediaSearchResult>[];
      for (final item in items) {
        if (item is! Map ||
            item['type'] == 'ad' ||
            item['advertisement'] != null) {
          throw const MediaSearchException(
            'This KLIPY feed requires advertisement support. Use a non-ad integration.',
          );
        }
        final file = item['file'];
        if (file is! Map) continue;
        Uri? image(String size) {
          final value = file[size]?['gif']?['url'];
          if (value is! String) return null;
          final uri = Uri.tryParse(value);
          if (uri == null ||
              uri.scheme != 'https' ||
              uri.userInfo.isNotEmpty ||
              !(uri.host.endsWith('.klipy.com') ||
                  uri.host.endsWith('.klipy.co'))) {
            return null;
          }
          return uri;
        }

        final original = image('hd') ?? image('md') ?? image('sm');
        if (original == null) continue;
        final slug = item['slug']?.toString() ?? '';
        results.add(
          MediaSearchResult(
            id: item['id'].toString(),
            source: 'KLIPY',
            title: item['title']?.toString() ?? 'KLIPY',
            mimeType: 'image/gif',
            previewUri: image('xs') ?? image('sm') ?? original,
            downloadUri: original,
            event: (event) {
              if (event == 'onsent' &&
                  RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(slug)) {
                unawaited(_share(type, slug, query));
              }
            },
          ),
        );
      }
      if (items.isNotEmpty && results.isEmpty) {
        throw const MediaSearchException(
          'No supported KLIPY images in the response.',
        );
      }
      return results;
    } on MediaSearchException {
      rethrow;
    } catch (_) {
      throw const MediaSearchException(
        'KLIPY unavailable. Check your connection.',
      );
    }
  }

  Future<void> _share(String type, String slug, String query) async {
    try {
      final request =
          http.Request(
              'POST',
              Uri.https('api.klipy.com', '/api/v1/$key/$type/share/$slug'),
            )
            ..followRedirects = false
            ..headers['Content-Type'] = 'application/json'
            ..body = jsonEncode({'q': query});
      final reply = await _http
          .send(request)
          .timeout(const Duration(seconds: 5));
      await reply.stream.drain<void>();
    } catch (_) {
      /* Best effort only. */
    }
  }

  @override
  Future<DownloadedMedia> download(MediaSearchResult result) async {
    try {
      final reply = await _http
          .get(result.downloadUri)
          .timeout(const Duration(seconds: 25));
      if (reply.statusCode == 200 &&
          reply.bodyBytes.length <= 25 * 1024 * 1024 &&
          reply.bodyBytes.length >= 6 &&
          ascii.decode(reply.bodyBytes.take(3).toList(), allowInvalid: true) ==
              'GIF') {
        return DownloadedMedia(bytes: reply.bodyBytes, mimeType: 'image/gif');
      }
    } catch (_) {
      /* Never return a request URL. */
    }
    throw const MediaSearchException('KLIPY download failed.');
  }
}
