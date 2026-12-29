import 'dart:convert';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:trace/app/ios_matrix_sso.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trace/app/matrix_registration.dart';
import 'package:trace/app/matrix_session_controller.dart';
import 'package:trace/core/matrix/matrix_client_port.dart';
import 'package:trace/features/auth/presentation/login_page.dart';

class _Port implements MatrixClientPort {
  @override
  MatrixClientSnapshot get current =>
      const MatrixClientSnapshot(phase: MatrixConnectionPhase.signedOut);
  @override
  Future<Uri> createSsoLoginUrl({
    required Uri homeserver,
    required Uri callback,
  }) async {
    expect(homeserver, Uri.parse('https://matrix.org'));
    return Uri.https('api.invalid', '/_matrix/client/v3/login/sso/redirect', {
      'redirectUrl': callback.toString(),
    });
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session extends MatrixSessionController {
  _Session() : super(_Port());
  String? hosted;
  bool cancelled = false;
  @override
  Future<String?> readLastHomeserver() async => null;
  @override
  Future<String?> readLastUser() async => null;
  @override
  Future<void> beginSso(String homeserver, {bool register = false}) async {
    if (register) hosted = homeserver;
  }

  @override
  Future<void> cancelBrowserLogin() async {
    cancelled = true;
  }
}

class _Browser extends MatrixSessionController {
  _Browser() : super(_Port(), secureStorage: const FlutterSecureStorage());
  late Uri url;
  @override
  Future<bool> openLoginBrowser(Uri target) async {
    url = target;
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.macOS,
  ]) {
    test('hosted SSO register intent, cancel and retry on $platform', () async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      FlutterSecureStorage.setMockInitialValues({});
      final session = _Browser();
      await session.beginSso('matrix.org', register: true);
      final params = session.url.queryParameters;
      expect(params['action'], 'register');
      expect(session.url.host, 'api.invalid');
      final callback = Uri.parse(params['redirectUrl']!);
      expect(callback.queryParameters.keys, ['state']);
      await session.cancelBrowserLogin();
      final token = Uri.parse('$callback&loginToken=fixture');
      expect(
        await IosMatrixSso(
          const FlutterSecureStorage(),
        ).consume(token, 'default'),
        isNull,
      );
      await session.beginSso('matrix.org');
      expect(session.url.queryParameters.containsKey('action'), isFalse);
      expect(
        session.url.queryParameters['redirectUrl'],
        isNot(callback.toString()),
      );
      await session.cancelBrowserLogin();
    });
  }
  testWidgets('custom homeserver registration and username conflict', (
    tester,
  ) async {
    var posts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: LoginPage(
          controller: _Session(),
          newClient: () => MockClient((req) async {
            expect(req.url.host, 'chat.invalid');
            if (req.method == 'POST') {
              posts++;
              return http.Response('{"errcode":"M_USER_IN_USE"}', 400);
            }
            if (req.url.path.startsWith('/.well-known')) {
              return http.Response('', 404);
            }
            return http.Response(
              '{"flows":[{"type":"m.login.password"}]}',
              200,
            );
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.text('Create account'));
    await tap(find.text('Choose homeserver'));
    await tap(find.text('Use another homeserver'));
    await tester.enterText(
      find.byKey(const Key('homeserver-field')),
      'chat.invalid',
    );
    await tap(find.text('Continue'));
    await tester.enterText(
      find.byKey(const Key('matrix-user-field')),
      'runner',
    );
    await tester.enterText(
      find.byKey(const Key('matrix-password-field')),
      'synthetic',
    );
    expect(posts, 0);
    await tap(find.byKey(const Key('matrix-login-button')));
    expect(posts, 1);
    expect(find.textContaining('already taken'), findsOneWidget);
  });

  testWidgets(
    'offline discovery is retryable without exposing transport details',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: LoginPage(
            controller: _Session(),
            newClient: () => MockClient((req) async {
              calls++;
              throw http.ClientException('private detail');
            }),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final label in ['Create account', 'Continue', 'Continue']) {
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      expect(calls, 2);
      expect(find.textContaining('connection'), findsOneWidget);
      expect(find.textContaining('private detail'), findsNothing);
    },
  );
  test(
    'wrong credentials, invalid names and registration disabled are distinct',
    () {
      expect(matrixAuthError('M_FORBIDDEN'), contains('Incorrect'));
      expect(matrixAuthError('M_INVALID_USERNAME'), contains('invalid'));
      expect(
        matrixAuthError('M_FORBIDDEN', registering: true),
        contains('open registration'),
      );
    },
  );
  test('reject malformed, insecure and credential-bearing servers', () {
    for (final input in [
      'http://test.invalid',
      'https://user@test.invalid',
      'test.invalid/path',
      'bad host',
      '',
    ]) {
      expect(() => accountServer(input), throwsFormatException);
    }
  });
  test('legacy registration follows only the offered dummy session', () async {
    var count = 0;
    final service = MatrixRegistration(
      MockClient((req) async {
        expect(req.followRedirects, isFalse);
        final body = jsonDecode(req.body);
        expect(body['inhibit_login'], isTrue);
        if (count++ == 0) {
          return http.Response(
            '{"session":"fixture","flows":[{"stages":["m.login.dummy"]}]}',
            401,
          );
        }
        expect(body['auth'], {'type': 'm.login.dummy', 'session': 'fixture'});
        return http.Response('{"user_id":"@demo:test.invalid"}', 200);
      }),
    );
    await service.register(accountServer('test.invalid'), 'demo', 'synthetic');
    expect(count, 2);
  });
  for (final (status, body, message) in [
    (400, '{"errcode":"M_USER_IN_USE"}', 'already taken'),
    (429, '{}', 'Too many'),
    (403, '{"errcode":"M_FORBIDDEN"}', 'open registration'),
    (
      401,
      '{"flows":[{"stages":["m.login.email.identity"]}]}',
      'Email verification',
    ),
  ]) {
    test('registration stops on $message', () async {
      var calls = 0;
      final service = MatrixRegistration(
        MockClient((req) async {
          calls++;
          return http.Response(body, status);
        }),
      );
      await expectLater(
        service.register(accountServer('test.invalid'), 'demo', 'synthetic'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains(message),
          ),
        ),
      );
      expect(calls, 1);
    });
  }
  testWidgets('hosted creation keeps MXID domain, cancel returns to form', (
    tester,
  ) async {
    final controller = _Session();
    await tester.pumpWidget(
      MaterialApp(
        home: LoginPage(
          controller: controller,
          newClient: () => MockClient((req) async {
            expect(req.method, 'GET');
            if (req.url.host == 'matrix.org') {
              return http.Response(
                '{"m.homeserver":{"base_url":"https://api.invalid"}}',
                200,
              );
            }
            expect(req.url.host, 'api.invalid');
            return http.Response(
              '{"flows":[{"type":"m.login.sso","oauth_aware_preferred":true}]}',
              200,
            );
          }),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final label in [
      'Create account',
      'Continue',
      'Cancel browser sign-in',
    ]) {
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(controller.hosted, 'https://matrix.org');
    expect(controller.cancelled, isTrue);
    expect(find.text('Continue'), findsOneWidget);
  });
}
