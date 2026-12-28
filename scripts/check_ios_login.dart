// Debug-only simulator entry point. The archive explicitly targets lib/main.dart.
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:trace/core/secure_storage.dart';
import 'package:trace/app/matrix_session_controller.dart';
import 'package:trace/app/trace_app.dart';
import 'package:trace/core/matrix/matrix_client_port.dart';
import 'package:trace/main.dart' as trace;

Future<void> main() async {
  final mode = File('${Directory.systemTemp.path}/fixture-mode');
  if (mode.existsSync()) {
    WidgetsFlutterBinding.ensureInitialized();
    final client = _FixtureClient();
    final controller = _FixtureController(client);
    void mark(String name) => File(
      '${Directory.systemTemp.path}/fixture-$name',
    ).writeAsStringSync('ok');
    controller.addListener(() {
      if (controller.actionError != null) mark('error');
      if (!controller.busy) mark('idle');
      if (controller.busy) {
        final idle = File('${Directory.systemTemp.path}/fixture-idle');
        if (idle.existsSync()) idle.deleteSync();
      }
    });
    await controller.initialize();
    AppLinks().uriLinkStream.listen((uri) {
      mark('dart');
      if (uri.path.isEmpty &&
          uri.queryParameters.containsKey('loginToken') &&
          uri.queryParameters.containsKey('state')) {
        mark('shape');
      }
    });
    runTraceApp(controller);
    if (mode.readAsStringSync() == 'start') {
      await WidgetsBinding.instance.endOfFrame;
      void press(Element element) {
        final widget = element.widget;
        if (widget is OutlinedButton &&
            widget.key == const Key('matrix-sso-button')) {
          widget.onPressed!();
          return;
        }
        element.visitChildElements(press);
      }

      WidgetsBinding.instance.rootElement!.visitChildElements(press);
    }
    return;
  }
  await trace.main();
  final binding = WidgetsBinding.instance;
  for (var attempt = 0; attempt < 120; attempt++) {
    await binding.endOfFrame;
    final requiredFields = <Key>{
      const Key('homeserver-field'),
      const Key('matrix-user-field'),
      const Key('matrix-password-field'),
      const Key('matrix-login-button'),
    };
    void inspect(Element element) {
      if (requiredFields.contains(element.widget.key)) {
        final box = element.findRenderObject();
        if (box is RenderBox &&
            box.attached &&
            box.hasSize &&
            !box.size.isEmpty) {
          requiredFields.remove(element.widget.key);
        }
      }
      element.visitChildElements(inspect);
    }

    binding.rootElement?.visitChildElements(inspect);
    if (requiredFields.isEmpty) {
      // No screenshots, credentials, text or widget tree leave the simulator.
      await File(
        '${Directory.systemTemp.path}/trace-login-ready',
      ).writeAsString('ready', flush: true);
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

// Avoid Safari's first-run UI on unattended simulators. Only the browser is
// substituted. The host dispatches the response with simctl openurl through
// the actual app registration, SceneDelegate, Keychain and Matrix controller.
class _FixtureController extends MatrixSessionController {
  _FixtureController(super.client);
  @override
  Future<bool> openLoginBrowser(Uri url) async {
    if (url.host != '127.0.0.1' || url.port != 18748) return false;
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final request = await client.getUrl(url);
      request.followRedirects = false;
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode == 200;
    } finally {
      client.close(force: true);
    }
  }
}

class _FixtureClient implements MatrixClientPort {
  @override
  MatrixClientSnapshot get current =>
      const MatrixClientSnapshot(phase: MatrixConnectionPhase.signedOut);
  @override
  Stream<MatrixClientSnapshot> get snapshots => const Stream.empty();
  @override
  Stream<MatrixVerificationPort> get verificationRequests =>
      const Stream.empty();
  @override
  Stream<MatrixRoomKeyRequestPort> get roomKeyRequests => const Stream.empty();
  @override
  Future<void> initialize() async {}
  @override
  Future<void> setForeground(bool foreground) async {}
  @override
  Future<void> close() async {}
  @override
  Future<Uri> createSsoLoginUrl({
    required Uri homeserver,
    required Uri callback,
  }) async {
    if (await traceSecureStorage.containsKey(
      key: 'pending_ios_matrix_sso_v1',
    )) {
      File(
        '${Directory.systemTemp.path}/fixture-keychain',
      ).writeAsStringSync('ok');
    }
    return Uri.http(
      '127.0.0.1:18748',
      '/_matrix/client/v3/login/sso/redirect',
      {'redirectUrl': callback.toString()},
    );
  }

  @override
  Future<void> login(MatrixLoginRequest request) async {
    final ok =
        request is SsoLoginRequest &&
        request.homeserver == Uri.parse('https://matrix.org') &&
        request.loginToken == 'sim-fixture';
    await File('${Directory.systemTemp.path}/fixture-result').writeAsString(
      ok ? 'accepted\n' : 'invalid\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
