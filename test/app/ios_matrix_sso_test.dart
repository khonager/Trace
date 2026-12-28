import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trace/app/ios_matrix_sso.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = FlutterSecureStorage();
  final server = Uri.parse('https://matrix.example.org');
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test(
    'only the active profile can consume one exact callback after restart',
    () async {
      final login = IosMatrixSso(storage);
      final old = await login.start(server, 'a');
      final callback = await login.start(server, 'a');
      expect(callback.queryParameters.keys, ['state']);
      expect(callback.queryParameters['state'], hasLength(43));
      final valid = '$callback&loginToken=fixture%2Btoken';
      final restarted = IosMatrixSso(storage);
      for (final bad in [
        '$old&loginToken=invalid',
        valid.replaceFirst('trace:', 'other:'),
        valid.replaceFirst('login?', 'wrong?'),
        valid.replaceFirst('login?', 'login/path?'),
        valid.replaceFirst('login?', 'other@login?'),
        valid.replaceFirst('login?', 'login:8080?'),
        valid.replaceFirst('state=', 'state=x'),
        '$valid#fragment',
        '$valid&state=wrong',
        '$valid&traceHomeserver=https://other.invalid',
        '$valid&loginToken=second',
        '$callback&loginToken=',
        '$callback&loginToken=%0A',
        'trace://login?loginToken=fixture',
        callback.toString(),
      ]) {
        expect(await restarted.consume(Uri.parse(bad), 'a'), isNull);
      }
      final url = Uri.parse(valid);
      expect(await restarted.consume(url, 'b'), isNull);
      final results = await Future.wait([
        restarted.consume(url, 'a'),
        restarted.consume(url, 'a'),
      ]);
      final request = results.nonNulls.single;
      expect(request.homeserver, server);
      expect(request.loginToken, 'fixture+token');
      expect(await login.consume(url, 'a'), isNull);
      expect(await storage.readAll(), isEmpty);
    },
  );

  test('expired or cancelled callbacks cannot start a session', () async {
    final login = IosMatrixSso(storage);
    final url = await login.start(server, 'a');
    final record = (await storage.readAll()).entries.single;
    final data = jsonDecode(record.value) as Map<String, dynamic>;
    data['created'] = 0;
    await storage.write(key: record.key, value: jsonEncode(data));
    expect(
      await login.consume(Uri.parse('$url&loginToken=fixture'), 'a'),
      isNull,
    );
    expect(await storage.readAll(), isEmpty);
    final cancelled = await login.start(server, 'a');
    await login.clear();
    expect(
      await login.consume(Uri.parse('$cancelled&loginToken=fixture'), 'a'),
      isNull,
    );
  });
}
