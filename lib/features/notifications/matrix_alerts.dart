import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart' as m;
import 'package:trace/core/secure_storage.dart';

abstract interface class AlertClient {
  MatrixAlerts get alerts;
}

Uri matrixGateway(String endpoint) {
  final uri = Uri.parse(endpoint);
  if (uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.path.length < 2 ||
      utf8.encode(endpoint).length > 512) {
    throw const FormatException();
  }
  return Uri.parse(uri.origin).resolve('/_matrix/push/v1/notify');
}

m.Pusher matrixPusher(String endpoint) => m.Pusher(
  appId: MatrixAlerts.app,
  pushkey: endpoint,
  appDisplayName: 'Trace',
  deviceDisplayName: 'Android',
  data: m.PusherData(format: 'event_id_only', url: matrixGateway(endpoint)),
  kind: 'http',
  lang: 'en',
);

Future<bool> discoverGateway(Uri url, http.Client httpClient) async {
  final response = await httpClient
      .send(http.Request('GET', url)..followRedirects = false)
      .timeout(const Duration(seconds: 8));
  if (response.statusCode != 200) return false;
  final bytes = <int>[];
  await for (final chunk in response.stream.timeout(
    const Duration(seconds: 5),
  )) {
    if (bytes.length + chunk.length > 4096) return false;
    bytes.addAll(chunk);
  }
  return bytes.length <= 4096 &&
      jsonDecode(utf8.decode(bytes))['unifiedpush']?['gateway'] == 'matrix';
}

class MatrixAlerts extends ChangeNotifier {
  MatrixAlerts(this.client, {this.gatewayCheck = discoverGateway});
  final Future<bool> Function(Uri, http.Client) gatewayCheck;
  final m.Client client;
  static const app = 'chat.trace.client.unifiedpush';
  static const _channel = MethodChannel('chat.trace/alerts');
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  String? _id, _endpoint;
  bool enabled = false, busy = false;
  bool _closed = false;
  String? status;
  Future<void>? _load;
  int _generation = 0;
  String get _key =>
      'push.v1.${base64Url.encode(utf8.encode(jsonEncode([client.userID, client.deviceID, client.homeserver.toString()])))}';
  bool Function() ready = () => true;
  bool Function(String) allowed = (_) => false;
  void Function(String)? onTap;
  List<String> get rooms => client.rooms
      .where(
        (room) =>
            room.membership == m.Membership.join &&
            room.pushRuleState != m.PushRuleState.dontNotify &&
            allowed(room.id),
      )
      .map((room) => room.id)
      .toList();
  void _update() {
    if (!_closed) notifyListeners();
  }

  Future<T?> _native<T>(
    String method, [
    Map<String, dynamic> data = const {},
  ]) => _channel.invokeMethod<T>(method, {'instance': _id, ...data});
  Future<void> init() => _load ??= _restore();
  Future<void> _restore() async {
    if (!supported || client.userID == null || client.deviceID == null) return;
    try {
      final saved = await traceSecureStorage.read(key: _key);
      if (saved == null || _closed) return;
      final map = jsonDecode(saved);
      _id = map['id'];
      _endpoint = map['endpoint'];
      enabled = await _native<bool>('active') == true;
      if (!enabled) {
        status = 'Delivery changed. Reconnect your distributor.';
      }
      await check();
    } catch (_) {
      status = 'Could not check notification settings.';
    }
    _update();
  }

  Future<void> refresh() async {
    if (!enabled || _closed || !ready()) return;
    try {
      final target = await _native<String>('rooms', {'rooms': rooms});
      if (target != null && enabled && !_closed && rooms.contains(target)) {
        onTap?.call(target);
      }
    } catch (_) {
      status = 'Could not refresh notification settings.';
    }
  }

  Future<void> check() async {
    if (!enabled || _closed) return;
    try {
      if (await _native<bool>('permitted') != true ||
          await _native<bool>('active') != true) {
        await disable();
        status = 'Check Android notification settings and reconnect.';
        _update();
      } else {
        await refresh();
      }
    } catch (_) {
      status = 'Check notification permission.';
      _update();
    }
  }

  Future<void> disable() async {
    _generation++;
    enabled = false;
    _update();
    final id = _id, endpoint = _endpoint;
    if (id == null) return;
    final key = _key;
    try {
      await _native<void>('disable', {'instance': id});
      if (endpoint != null) {
        await client
            .deletePusher(m.PusherId(appId: app, pushkey: endpoint))
            .timeout(const Duration(seconds: 8));
      }
      await traceSecureStorage.delete(key: key);
      _id = null;
      _endpoint = null;
      status = null;
    } catch (_) {
      status = 'Removal incomplete. Retry when online.';
    }
    _update();
  }

  Future<void> toggle(BuildContext context, bool value) async {
    if (busy || _closed || !supported) return;
    busy = true;
    _update();
    try {
      await init();
      if (_id != null) await disable();
      if (!value || _id != null || _closed) return;
      final generation = ++_generation;
      bool valid() =>
          !_closed &&
          generation == _generation &&
          client.isLogged() &&
          context.mounted;
      final providers =
          await _channel.invokeListMethod<String>('providers') ?? [];
      if (providers.isEmpty) {
        status =
            'No UnifiedPush distributor found. Use an existing Matrix-compatible distributor.';
        return;
      }
      if (!context.mounted || !valid()) return;
      final selected = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('Choose a trusted distributor'),
          children: [
            for (final name in providers)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, name),
                child: Text(name),
              ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
          ],
        ),
      );
      if (selected == null || !valid()) return;
      if (await _native<bool>('permission') != true) {
        status = 'Allow notifications in Android settings first.';
        return;
      }
      if (!valid()) return;
      final random = Random.secure();
      final id = base64Url.encode(
        List.generate(24, (_) => random.nextInt(256)),
      );
      _id = id;
      final endpoint = await _native<String>('register', {
        'provider': selected,
      });
      if (!valid() || endpoint == null) {
        throw StateError('Registration unavailable');
      }
      final gateway = matrixGateway(endpoint);
      if (!context.mounted) return;
      final approved = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Use ${gateway.authority}?'),
          content: const Text(
            'Your homeserver sends room and event IDs, routing data and counts to this gateway. No message text. Alerts say “New activity”. Only use a server you trust.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Enable'),
            ),
          ],
        ),
      );
      if (approved != true || !valid()) return;
      final httpClient = http.Client();
      try {
        if (!await gatewayCheck(gateway, httpClient)) {
          throw StateError('Unsupported gateway');
        }
      } finally {
        httpClient.close();
      }
      if (!valid()) return;
      _endpoint = endpoint;
      await traceSecureStorage.write(
        key: _key,
        value: jsonEncode({'id': id, 'endpoint': endpoint}),
      );
      if (!valid()) return;
      await client
          .postPusher(matrixPusher(endpoint), append: true)
          .timeout(const Duration(seconds: 12));
      if (!valid()) return;
      await _native<void>('activate', {'endpoint': endpoint});
      if (!valid()) return;
      enabled = true;
      status = null;
      await refresh();
    } catch (_) {
      status = 'Could not register. Check your Matrix gateway and connection.';
    } finally {
      if (value && !enabled && _id != null) {
        final failure = status;
        await disable();
        status ??= failure;
      }
      busy = false;
      _update();
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _generation++;
    onTap = null;
    ready = () => false;
    allowed = (_) => false;
    dispose();
  }
}

class AlertSettings extends StatelessWidget {
  const AlertSettings({super.key, required this.alerts});
  final MatrixAlerts alerts;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: alerts,
    builder: (context, _) => Card(
      child: Column(
        children: [
          SwitchListTile(
            key: const Key('trace-alerts'),
            title: const Text('Background notifications'),
            subtitle: const Text(
              'Android · UnifiedPush. Requires a trusted distributor and Matrix gateway. Excludes muted and protected chats. Switching accounts turns alerts off.',
            ),
            value: alerts.enabled,
            onChanged: alerts.busy
                ? null
                : (value) => alerts.toggle(context, value),
          ),
          if (alerts.busy)
            const ListTile(title: Text('Updating notification settings…')),
          if (alerts.status != null)
            ListTile(
              title: Text(alerts.status!),
              trailing: alerts._id != null && !alerts.enabled
                  ? TextButton(
                      onPressed: alerts.busy
                          ? null
                          : () => alerts.toggle(context, false),
                      child: const Text('Retry removal'),
                    )
                  : null,
            ),
        ],
      ),
    ),
  );
}
