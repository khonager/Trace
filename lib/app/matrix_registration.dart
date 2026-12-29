import 'dart:convert';
import 'package:http/http.dart' as http;

String matrixAuthError(
  String code, {
  bool registering = false,
}) => switch (code) {
  'M_USER_IN_USE' => 'That username is already taken. Choose another.',
  'M_INVALID_USERNAME' ||
  'M_EXCLUSIVE' => 'That username is invalid or reserved.',
  'M_WEAK_PASSWORD' => 'Choose a stronger password.',
  'M_LIMIT_EXCEEDED' => 'Too many attempts. Wait a little and try again.',
  'M_FORBIDDEN' when !registering =>
    'Incorrect username or password, or access denied.',
  'M_FORBIDDEN' ||
  'M_UNRECOGNIZED' => 'This server does not allow open registration.',
  'M_THREEPID_IN_USE' => 'That email address is already in use.',
  'M_THREEPID_AUTH_FAILED' =>
    'Verify your email with your homeserver before continuing.',
  _ =>
    'Could not reach the Matrix service. Check the server and your connection, then retry.',
};

Uri accountServer(String value) {
  final raw = value.trim();
  final uri = Uri.tryParse(raw.contains('://') ? raw : 'https://$raw');
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.hasQuery ||
      !['', '/'].contains(uri.path) ||
      !RegExp(r'^[a-z0-9.-]+$').hasMatch(uri.host) ||
      uri.host.contains('..') ||
      uri.port > 65535 ||
      uri.port == 0) {
    throw const FormatException(
      'Enter a valid HTTPS homeserver, such as matrix.org.',
    );
  }
  return Uri.parse(uri.origin);
}

class MatrixRegistration {
  MatrixRegistration(this.client);
  final http.Client client;
  Future<({int status, Map<String, dynamic> data})> _request(
    Uri url, [
    Map<String, Object>? body,
  ]) async {
    final req = http.Request(body == null ? 'GET' : 'POST', url)
      ..followRedirects = false;
    if (body != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final response = await http.Response.fromStream(await client.send(req));
    if (response.statusCode == 429) {
      throw FormatException(matrixAuthError('M_LIMIT_EXCEEDED'));
    }
    if (response.statusCode == 404) {
      return (status: 404, data: <String, dynamic>{});
    }
    final Object? data;
    try {
      data = jsonDecode(response.body);
    } on FormatException {
      throw const FormatException('Invalid Matrix server response.');
    }
    if (data is! Map<String, dynamic>) {
      throw const FormatException('Invalid Matrix server response.');
    }
    return (status: response.statusCode, data: data);
  }

  Future<({Uri api, bool hosted})> discover(Uri server) async {
    final discovery = await _request(
      server.resolve('/.well-known/matrix/client'),
    );
    var api = server;
    if (discovery.status != 404) {
      if (discovery.status != 200) {
        throw FormatException(matrixAuthError(''));
      }
      final base = discovery.data['m.homeserver']?['base_url'];
      if (base is! String) {
        throw const FormatException('Invalid Matrix discovery response.');
      }
      api = accountServer(base);
    }
    final login = await _request(api.resolve('/_matrix/client/v3/login'));
    final flows = login.data['flows'];
    if (login.status != 200 || flows is! List) {
      throw const FormatException(
        'This server does not offer compatible Matrix sign-in.',
      );
    }
    final sso = flows.whereType<Map>().where((f) => f['type'] == 'm.login.sso');
    final password = flows.any(
      (f) => f is Map && f['type'] == 'm.login.password',
    );
    if (sso.any(
      (f) =>
          f['oauth_aware_preferred'] == true ||
          f['org.matrix.msc3824.delegated_oidc_compatibility'] == true,
    )) {
      return (api: api, hosted: true);
    }
    if (!password) {
      throw const FormatException(
        'Registration is managed by this server. Ask its administrator for an account.',
      );
    }
    return (api: api, hosted: false);
  }

  Future<void> register(Uri api, String name, String password) async {
    final endpoint = api.resolve('/_matrix/client/v3/register');
    final body = <String, Object>{
      'username': name,
      'password': password,
      'inhibit_login': true,
    };
    var response = await _request(endpoint, body);
    if (response.status == 401) {
      final session = response.data['session'];
      final flows = response.data['flows'];
      final stages = flows is List
          ? flows
                .whereType<Map>()
                .map((f) => f['stages'])
                .whereType<List>()
                .toList()
          : <List>[];
      if (session is! String ||
          session.isEmpty ||
          !stages.any((s) => s.length == 1 && s.single == 'm.login.dummy')) {
        throw FormatException(
          stages.any((s) => s.contains('m.login.email.identity'))
              ? 'Email verification required. Complete registration with your homeserver, then sign in.'
              : 'Your server requires additional verification. Complete registration with your homeserver, then sign in.',
        );
      }
      response = await _request(endpoint, {
        ...body,
        'auth': {'type': 'm.login.dummy', 'session': session},
      });
    }
    if (response.status != 200 || response.data['user_id'] is! String) {
      throw FormatException(
        matrixAuthError(
          response.status == 404
              ? 'M_UNRECOGNIZED'
              : response.data['errcode']?.toString() ?? '',
          registering: true,
        ),
      );
    }
  }
}
