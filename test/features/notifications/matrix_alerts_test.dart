import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart' as m;
import 'package:trace/features/notifications/matrix_alerts.dart';

class _Db implements m.DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Client extends m.Client {
  _Client() : super('fixture', database: _Db());
  @override
  String get userID => '@test:example.invalid';
  @override
  String get deviceID => 'DEVICE';
  @override
  bool isLogged() => true;
  int add = 0, remove = 0;
  @override
  Future<void> postPusher(m.Pusher pusher, {bool? append}) async {
    expect(append, true);
    expect(pusher.data.format, 'event_id_only');
    add++;
  }

  @override
  Future<void> deletePusher(m.PusherId pusher) async {
    remove++;
  }
}

class _Room extends m.Room {
  _Room(m.Client c, String id, this.pushRuleState) : super(client: c, id: id);
  @override
  final m.PushRuleState pushRuleState;
}

void main() {
  const endpoint = 'https://push.example.invalid/private-topic?up=1';
  test(
    'gateway discovery never sends the topic and rejects redirects',
    () async {
      final gateway = matrixGateway(endpoint);
      expect(
        gateway.toString(),
        'https://push.example.invalid/_matrix/push/v1/notify',
      );
      expect(matrixPusher(endpoint).data.toJson(), {
        'url': gateway.toString(),
        'format': 'event_id_only',
      });
      for (final bad in [
        'http://example.invalid/a',
        'https://user@example.invalid/b',
        'https://example.invalid/',
      ]) {
        expect(() => matrixGateway(bad), throwsFormatException);
      }
      for (final code in [200, 302]) {
        final client = MockClient((r) async {
          expect(r.followRedirects, false);
          expect(r.url, gateway);
          return http.Response('{"unifiedpush":{"gateway":"matrix"}}', code);
        });
        expect(await discoverGateway(gateway, client), code == 200);
      }
    },
  );
  testWidgets(
    'manual approval, account scope, muted and locked rooms, revoke',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final client = _Client();
      client.rooms.addAll([
        _Room(client, '!yes', m.PushRuleState.notify),
        _Room(client, '!muted', m.PushRuleState.dontNotify),
        _Room(client, '!hidden', m.PushRuleState.notify),
      ]);
      final alerts = MatrixAlerts(client, gatewayCheck: (_, _) async => true)
        ..allowed = (id) => id != '!hidden';
      final calls = <String>[];
      const channel = MethodChannel('chat.trace/alerts');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call.method);
        switch (call.method) {
          case 'providers':
            return ['local.test.distributor'];
          case 'permission':
            return true;
          case 'register':
            return endpoint;
          case 'rooms':
            expect(call.arguments['rooms'], ['!yes']);
            return '!muted';
          default:
            return null;
        }
      });
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
        alerts.close();
      });
      var ready = false;
      alerts.ready = () => ready;
      final taps = <String>[];
      alerts.onTap = taps.add;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: AlertSettings(alerts: alerts)),
        ),
      );
      expect(calls, isEmpty);
      await tester.tap(find.byKey(const Key('trace-alerts')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('local.test.distributor'));
      await tester.pumpAndSettle();
      expect(client.add, 0);
      expect(find.textContaining('private-topic'), findsNothing);
      await tester.tap(find.text('Enable'));
      await tester.pumpAndSettle();
      expect(client.add, 1);
      expect(alerts.enabled, true);
      expect(calls, isNot(contains('rooms')));
      ready = true;
      await alerts.refresh();
      expect(calls, contains('rooms'));
      expect(taps, isEmpty);
      await tester.tap(find.byKey(const Key('trace-alerts')));
      await tester.pumpAndSettle();
      expect(client.remove, 1);
      expect(alerts.enabled, false);
      expect(calls.where((c) => c == 'permission'), hasLength(1));
    },
  );
}
