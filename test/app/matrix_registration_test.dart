import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:trace/app/matrix_registration.dart';
import 'package:trace/app/matrix_session_controller.dart';
import 'package:trace/core/matrix/matrix_client_port.dart';
import 'package:trace/features/auth/presentation/login_page.dart';

class _Port implements MatrixClientPort {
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

void main() {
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
