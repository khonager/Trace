import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

// Screen the whole draft before choosing a suffix. Never extract a seemingly
// safe substring from a URL, account identifier or credential.
final _space = RegExp(r'\s+');
final _number = RegExp(r'\p{N}', unicode: true);
final _letter = RegExp(r'\p{L}', unicode: true);
final _unsafe = RegExp(
  r'[@#\/\\_=<>$]|[\p{L}\p{N}]\.[\p{L}\p{N}]|\p{N}{3}|'
  r'\p{L}\p{N}|\p{N}\p{L}|[\p{Cc}\p{Cf}]',
  unicode: true,
);
final _words = RegExp(
  r"[\p{L}\p{M}\p{N}]+(?:['’\-][\p{L}\p{M}]+)*",
  unicode: true,
);
final _mixedToken = RegExp(
  r'[a-z][A-Z].*[a-z][A-Z]|[A-Z][a-z]+[A-Z][a-z]+[A-Z]',
);
final _sensitive = RegExp(
  r'bearer|api key|access key|private key|login code|one time|einmalcode|password|passwort|passcode|passkey|passphrase|verification|secret|apikey|'
  r'accesscode|token|geheim|kennwort|privatekey|recovery|mnemonic|'
  r'\b(verify|auth|unlock|security|postcode|telephone|mobile|wallet|bitcoin|'
  r'passport|social|ssn|debit|creditcard|cvv|tfa|zugang|pin|login|code|otp|'
  r'address|adresse|email|mail|phone|telefon|account|konto|iban|bank|credit|'
  r'card|name|contact|kontakt|key|seed|health|diagnosis|doctor|arzt|sex|'
  r'private|privat|http|https|www)\b',
  caseSensitive: false,
);

String? suggestionQuery(String draft) {
  if (draft.isEmpty || draft.length > 4096) {
    return null;
  }
  final text = draft.replaceAll(_space, ' ');
  if (_unsafe.hasMatch(text) || _sensitive.hasMatch(text)) {
    return null;
  }
  final words = _words.allMatches(text).map((m) => m[0]!).toList();
  if (words.isEmpty ||
      words.any((word) => word.length > 32 || _mixedToken.hasMatch(word))) {
    return null;
  }
  if (words.where((word) => _number.hasMatch(word)).length > 1) {
    return null;
  }
  var query = '';
  for (final word in words.reversed) {
    final candidate = query.isEmpty ? word : '$word $query';
    if (candidate.length > 50) {
      break;
    }
    query = candidate;
  }
  if (query.length < 2 ||
      !_letter.hasMatch(query) ||
      _sensitive.hasMatch(query)) {
    return null;
  }
  return query;
}

// Admit the provider row as a whole before requesting any thumbnails.
// A partial subject match leaves room for related results in provider order.
final _terms = RegExp(r'[\p{L}\p{M}]+', unicode: true);
const _generic = {
  'an',
  'of',
  'to',
  'by',
  'it',
  'is',
  'on',
  'or',
  'in',
  'at',
  'do',
  'we',
  'my',
  'me',
  'so',
  'as',
  'am',
  'du',
  'es',
  'im',
  'zu',
  'da',
  'er',
  'um',
  'ja',
  'the',
  'and',
  'for',
  'with',
  'this',
  'that',
  'you',
  'your',
  'are',
  'was',
  'from',
  'how',
  'what',
  'can',
  'have',
  'just',
  'like',
  'but',
  'they',
  'his',
  'her',
  'its',
  'our',
  'not',
  'der',
  'die',
  'das',
  'dem',
  'den',
  'des',
  'ein',
  'eine',
  'einen',
  'einer',
  'ist',
  'sind',
  'und',
  'oder',
  'mit',
  'auf',
  'wie',
  'ich',
  'wir',
  'ihr',
  'für',
  'von',
  'auch',
  'nicht',
  'gif',
  'gifs',
  'giphy',
  'sticker',
  'stickers',
  'animated',
};

Iterable<String> _subjects(String text) => _terms
    .allMatches(text.toLowerCase().replaceAll('ß', 'ss'))
    .map((match) => match[0]!)
    .where((word) => word.length >= 2 && !_generic.contains(word));

bool relevantGifRow(String query, List<dynamic> rows) {
  final terms = _subjects(query).toSet();
  if (terms.isEmpty) return false;
  for (final row in rows.whereType<Map<String, dynamic>>()) {
    final tags = row['tags'];
    for (final field in [
      row['title'],
      row['alt_text'],
      row['slug'],
      if (tags is List) ...tags,
    ].whereType<String>()) {
      if (_overlaps(terms, field)) return true;
    }
  }
  return false;
}

bool relatedGifQueries(String displayed, String current) =>
    _overlaps(_subjects(displayed).toSet(), current);

bool _overlaps(Set<String> terms, String text) {
  for (final word in _subjects(text)) {
    if (terms.contains(word)) return true;
    if (terms.any(
      (term) =>
          term.length >= 4 &&
          word.length >= 4 &&
          (word.startsWith(term) || term.startsWith(word)),
    )) {
      return true;
    }
  }
  return false;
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
  Duration? retryAfter;

  void close() {
    if (closed) {
      return;
    }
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
    if (_reserving || !configured) {
      return false;
    }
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
      if (times.length >= 12) {
        return false;
      }
      if (times.isNotEmpty && now - times.last < 15000) {
        if (now >= times.last) {
          request.retryAfter = Duration(
            milliseconds: 15000 - (now - times.last),
          );
        }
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

  Future<List<GifChoice>> search(
    GifRequest request,
    String query, {
    bool stickers = false,
  }) async {
    try {
      if (suggestionQuery(query) != query ||
          !await _reserve(request) ||
          request.closed) {
        return const [];
      }
      final uri = Uri.https(
        'api.giphy.com',
        stickers ? '/v1/stickers/search' : '/v1/gifs/search',
        {'api_key': _key, 'q': query, 'limit': '5', 'rating': 'g'},
      );
      final data = await _read(
        request,
        uri,
        512 * 1024,
        'application/json',
      ).timeout(const Duration(seconds: 6));
      final rows = jsonDecode(utf8.decode(data))['data'] as List;
      if (rows.length > 5 || !relevantGifRow(query, rows)) return const [];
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
      // Never log a URL, query or provider error.
      return const [];
    } finally {
      request.close();
    }
  }

  Future<Uint8List?> original(GifRequest request, GifChoice choice) async {
    try {
      if (!configured) {
        return null;
      }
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
