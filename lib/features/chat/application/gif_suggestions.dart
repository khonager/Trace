import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// Never accept identifiers, numbers, URLs, mixed-case secrets or a whole
// multi-word message. This conservative heuristic cannot recognize every private word.
final _phrase = RegExp(r'^[a-zA-ZäöüÄÖÜß]+(?: [a-zA-ZäöüÄÖÜß]+){0,15}$');
final _keyword = RegExp(r'^[a-zA-ZäöüÄÖÜß][a-zäöüß]{2,17}$');
final _sensitive = RegExp(
  r'password|passwort|passcode|passkey|passphrase|verification|secret|apikey|'
  r'accesscode|token|geheim|kennwort|privatekey|recovery|mnemonic|'
  r'\b(verify|auth|unlock|security|postcode|telephone|mobile|wallet|bitcoin|'
  r'passport|social|ssn|debit|creditcard|cvv|tfa|zugang|pin|login|code|otp|'
  r'address|adresse|email|mail|phone|telefon|account|konto|iban|bank|credit|'
  r'card|name|contact|kontakt|key|seed|health|diagnosis|doctor|arzt|sex|'
  r'private|privat|http|https|www)\b',
  caseSensitive: false,
);

String? suggestionWord(String draft) {
  if (draft.length > 120 ||
      !_phrase.hasMatch(draft) ||
      _sensitive.hasMatch(draft)) {
    return null;
  }
  final word = draft.split(' ').last;
  if (word != draft && word != word.toLowerCase()) return null;
  return _keyword.hasMatch(word) ? word : null;
}

typedef GifChoice = ({
  Uri original,
  Uint8List still,
  String title,
  String creator,
});

/// A one-use connection for one visible result set. Closing it aborts any
/// pending requests without touching manual search or the Matrix client.
class GifRequest {
  GifRequest(this.httpClient);
  final http.Client httpClient;
  bool closed = false;

  void close() {
    if (closed) return;
    closed = true;
    httpClient.close();
  }
}

class GifSuggestions {
  GifSuggestions({
    required String key,
    required String manualKey,
    String sdkKey = '',
    http.Client Function()? client,
    DateTime Function()? clock,
  }) : _key = key.trim() == manualKey.trim() || key.trim() == sdkKey.trim()
           ? ''
           : key.trim(),
       _client = client ?? http.Client.new,
       _clock = clock ?? DateTime.now;

  static final device = GifSuggestions(
    key: kIsWeb
        ? ''
        : switch (defaultTargetPlatform) {
            TargetPlatform.android => const String.fromEnvironment(
              'TRACE_GIPHY_SUGGESTIONS_ANDROID_KEY',
            ),
            TargetPlatform.iOS => const String.fromEnvironment(
              'TRACE_GIPHY_SUGGESTIONS_IOS_KEY',
            ),
            _ => '',
          },
    manualKey: const String.fromEnvironment('TRACE_GIPHY_API_KEY'),
    sdkKey: defaultTargetPlatform == TargetPlatform.iOS
        ? const String.fromEnvironment('TRACE_GIPHY_SDK_IOS_KEY')
        : const String.fromEnvironment('TRACE_GIPHY_SDK_ANDROID_KEY'),
  );

  final String _key;
  final http.Client Function() _client;
  final DateTime Function() _clock;
  bool get configured => _key.isNotEmpty;
  GifRequest request() => GifRequest(_client());

  static const _budget = 'chat.gifSuggestions.requestTimes';
  static const _blocked = 'chat.gifSuggestions.retryAfter';
  bool _reserving = false;
  int _blockedUntil = 0;

  // Only times are persisted. A shared per-device allowance spans all rooms,
  // account switches and restarts. The provider limit is shared across installs.
  Future<bool> _reserve(GifRequest request) async {
    if (_reserving || !configured) return false;
    _reserving = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = _clock().millisecondsSinceEpoch;
      if (request.closed ||
          now < _blockedUntil ||
          now < (prefs.getInt(_blocked) ?? 0)) {
        return false;
      }
      final times = (prefs.getStringList(_budget) ?? [])
          .map(int.parse)
          .where((time) => now - time < 3600000)
          .toList();
      if (times.length >= 12 || times.any((time) => now - time < 15000)) {
        return false;
      }
      return await prefs.setStringList(_budget, [
        ...times.map((time) => '$time'),
        '$now',
      ]);
    } finally {
      _reserving = false;
    }
  }

  Future<Uint8List> _read(
    GifRequest request,
    Uri uri,
    int limit,
    String type,
  ) async {
    if (request.closed) throw const FormatException();
    final message = http.Request('GET', uri)..followRedirects = false;
    final response = await request.httpClient.send(message);
    if (response.statusCode == 429) {
      request.close();
      final seconds =
          int.tryParse(response.headers['retry-after'] ?? '') ?? 3600;
      _blockedUntil =
          _clock().millisecondsSinceEpoch +
          (seconds < 3600 ? 3600 : seconds) * 1000;
      await (await SharedPreferences.getInstance()).setInt(
        _blocked,
        _blockedUntil,
      );
    }
    if (response.statusCode != 200 ||
        (response.contentLength ?? 0) > limit ||
        response.headers['content-type']
                ?.split(';')
                .first
                .trim()
                .toLowerCase() !=
            type) {
      throw const FormatException();
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (request.closed || bytes.length + chunk.length > limit) {
        throw const FormatException();
      }
      bytes.add(chunk);
    }
    if (bytes.isEmpty) throw const FormatException();
    return bytes.takeBytes();
  }

  Uri _media(String url) {
    final uri = Uri.parse(url);
    if (uri.scheme != 'https' ||
        !RegExp(r'^media[0-9]*\.giphy\.com$').hasMatch(uri.host) ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443 ||
        uri.toString() != url) {
      throw const FormatException();
    }
    return uri;
  }

  Future<List<GifChoice>> search(GifRequest request, String word) async {
    try {
      if (!_keyword.hasMatch(word) ||
          _sensitive.hasMatch(word) ||
          !await _reserve(request) ||
          request.closed) {
        return const [];
      }
      final uri = Uri.https('api.giphy.com', '/v1/gifs/search', {
        'api_key': _key,
        'q': word,
        'limit': '5',
        'rating': 'g',
      });
      final data = await _read(
        request,
        uri,
        512 * 1024,
        'application/json',
      ).timeout(const Duration(seconds: 6));
      final rows = jsonDecode(utf8.decode(data))['data'] as List;
      if (rows.length > 5) return const [];
      // Keep provider ordering intact. Fall back as a whole on invalid data.
      return await Future.wait(
        rows.map((item) async {
          final images = item['images'];
          final original = _media(images['original']['url'] as String);
          final preview = _media(
            images['fixed_width_small_still']['url'] as String,
          );
          final still = await _read(request, preview, 512 * 1024, 'image/gif');
          return (
            original: original,
            still: still,
            title: item['title'] as String? ?? 'GIF',
            creator: item['username'] as String? ?? '',
          );
        }),
        eagerError: true,
      ).timeout(const Duration(seconds: 6));
    } catch (_) {
      // Never log a URL, query or provider error. Local suggestions stay usable.
      return const [];
    } finally {
      request.close();
    }
  }

  Future<Uint8List?> original(GifRequest request, GifChoice choice) async {
    try {
      if (!configured) return null;
      return await _read(
        request,
        _media(choice.original.toString()),
        25 * 1024 * 1024,
        'image/gif',
      ).timeout(const Duration(seconds: 15));
    } catch (_) {
      return null;
    } finally {
      request.close();
    }
  }
}
