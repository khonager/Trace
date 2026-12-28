import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:trace/core/matrix/matrix_client_port.dart';

/// Matrix SSO appends loginToken to redirectUrl. Only the Keychain record
/// selects the server. The URL carries no server or profile identifier.
final class IosMatrixSso {
  IosMatrixSso(this._storage);

  final FlutterSecureStorage _storage;
  static const _key = 'pending_ios_matrix_sso_v1';
  bool _consuming = false;

  Future<Uri> start(Uri server, String profile) async {
    final random = Random.secure();
    final state = base64Url
        .encode(List.generate(32, (_) => random.nextInt(256)))
        .replaceAll('=', '');
    await _storage.write(
      key: _key,
      value: jsonEncode({
        'state': state,
        'server': server.toString(),
        'profile': profile,
        'created': DateTime.now().millisecondsSinceEpoch,
      }),
    );
    return Uri(
      scheme: 'trace',
      host: 'login',
      queryParameters: {'state': state},
    );
  }

  Future<void> clear() => _storage.delete(key: _key);

  Future<SsoLoginRequest?> consume(Uri uri, String profile) async {
    if (_consuming ||
        uri.scheme != 'trace' ||
        uri.authority != 'login' ||
        uri.path.isNotEmpty ||
        uri.hasFragment ||
        uri.query.length > 8192) {
      return null;
    }
    final fields = uri.queryParametersAll;
    if (fields.length != 2 ||
        fields['state']?.length != 1 ||
        fields['loginToken']?.length != 1) {
      return null;
    }
    final token = fields['loginToken']!.single;
    if (token.isEmpty || RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(token)) {
      return null;
    }
    _consuming = true;
    try {
      final raw = await _storage.read(key: _key);
      if (raw == null) return null;
      final record = jsonDecode(raw) as Map<String, dynamic>;
      final age =
          DateTime.now().millisecondsSinceEpoch - (record['created'] as int);
      if (age < 0 || age >= const Duration(minutes: 15).inMilliseconds) {
        await clear();
        return null;
      }
      if (record['profile'] != profile ||
          record['state'] != fields['state']!.single) {
        return null;
      }
      await clear();
      return SsoLoginRequest(
        homeserver: Uri.parse(record['server'] as String),
        loginToken: token,
      );
    } finally {
      _consuming = false;
    }
  }
}
