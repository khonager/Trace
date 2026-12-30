import 'package:app_links/app_links.dart';
import 'package:url_launcher/url_launcher.dart';
import 'dart:io';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:trace/core/secure_storage.dart';
import 'package:trace/core/matrix/matrix_client_port.dart';
import 'bridge.dart';
import 'vault.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    MaterialApp(
      theme: ThemeData(colorSchemeSeed: Colors.teal),
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.teal,
        brightness: Brightness.dark,
      ),
      home: const Home(),
    ),
  );
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _Home();
}

class _Home extends State<Home> with WidgetsBindingObserver {
  final server = TextEditingController(text: 'matrix.org'),
      user = TextEditingController(),
      password = TextEditingController(),
      secret = TextEditingController(),
      draft = TextEditingController();
  final keys = RustDeviceKeys(
    (k) => traceSecureStorage.read(key: k),
    (k, v) => traceSecureStorage.write(key: k, value: v),
  );
  late RustSandbox sdk;
  List rooms = [];
  List<MatrixMessage> rows = [];
  String page = 'startup', error = '', title = '';
  bool busy = false, active = true, polling = false;
  Timer? timer;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    run(start);
  }

  Future<void> start() async {
    final root = (await getApplicationSupportDirectory()).path;
    sdk = RustSandbox('libtrace_sandbox.so', keys.unlock, root);
    if (await File('$root/trace-rust-v3/auth.v1').exists()) {
      await sdk.initialize();
      await list();
    } else {
      page = 'login';
    }
  }

  Future<void> run(Future<void> Function() task) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      await task();
    } catch (_) {
      error = page == 'login'
          ? 'Sign-in incomplete. Retry using your trusted server.'
          : 'Could not finish. Check your connection and device verification.';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  bool hosted = true;
  Completer<Uri>? pending;
  Future<void> browser() async {
    if (await keys.read(RustDeviceKeys.name) == null) {
      await keys.provisionFresh();
    }
    final url = await sdk.begin();
    final response = Completer<Uri>();
    pending = response;
    final sub = AppLinks().uriLinkStream.listen((uri) {
      if (uri.scheme == 'trace' &&
          uri.host == 'login' &&
          !response.isCompleted) {
        response.complete(uri);
      }
    });
    try {
      if (mounted) setState(() {});
      if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
        throw StateError('browser');
      }
      final redirect = await response.future.timeout(
        const Duration(minutes: 5),
      );
      await sdk.finish(redirect);
      page = 'rooms';
      await list();
    } finally {
      pending = null;
      await sub.cancel();
      await sdk.cancel();
    }
  }

  Future<void> login() async {
    final host = server.text.trim();
    final uri = Uri.parse(
      host == 'matrix.org'
          ? 'https://matrix-client.matrix.org'
          : host.contains('://')
          ? host
          : 'https://$host',
    );
    if (uri.scheme != 'https' ||
        uri.host.isEmpty ||
        user.text.trim().isEmpty ||
        password.text.isEmpty) {
      throw FormatException();
    }
    if (await keys.read(RustDeviceKeys.name) == null) {
      await keys.provisionFresh();
    }
    final pw = password.text;
    password.clear();
    await sdk.login(
      PasswordLoginRequest(
        homeserver: uri,
        user: user.text.trim(),
        password: pw,
      ),
      '',
    );
    page = 'rooms';
    await list();
  }

  Future<void> list() async {
    rooms = await sdk.rooms();
    page = 'rooms';
  }

  Future<void> enter(dynamic room) async {
    await sdk.select(room['id']);
    title = room['name'];
    page = 'verify';
    try {
      await chat();
    } catch (_) {
      error = 'Check your connection or verify this device.';
    }
  }

  Future<void> chat() async {
    rows = await sdk.timeline();
    page = 'chat';
    schedule();
  }

  void schedule() {
    timer?.cancel();
    if (active && mounted && page == 'chat') {
      timer = Timer(Duration(seconds: error.isEmpty ? 2 : 10), poll);
    }
  }

  Future<void> poll() async {
    if (!active || !mounted || page != 'chat' || polling) return;
    if (busy) {
      schedule();
      return;
    }
    polling = true;
    final room = sdk.selected;
    try {
      final next = await sdk.timeline();
      if (mounted && page == 'chat' && room == sdk.selected) {
        setState(() {
          rows = next;
          if (error == 'Sync interrupted') error = '';
        });
      }
    } catch (_) {
      if (mounted && page == 'chat' && error.isEmpty) {
        setState(() => error = 'Sync interrupted');
      }
    } finally {
      polling = false;
      schedule();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    active = state == AppLifecycleState.resumed;
    schedule();
  }

  Future<void> send() async {
    final body = draft.text;
    if (body.trim().isEmpty) return;
    try {
      await sdk.send(body);
    } catch (_) {
      error = 'Send unconfirmed. Check chat before retrying.';
      return;
    }
    if (!mounted) return;
    if (draft.text == body) draft.clear();
    await chat();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    for (final c in [user, server, password, secret, draft]) {
      c.dispose();
    }
    super.dispose();
  }

  Widget field(String label, TextEditingController c, {bool hide = false}) =>
      TextField(
        controller: c,
        enabled: !busy,
        autocorrect: false,
        enableSuggestions: false,
        obscureText: hide,
        decoration: InputDecoration(labelText: label),
      );
  Widget action(String text, Future<void> Function() f) =>
      FilledButton(onPressed: busy ? null : () => run(f), child: Text(text));
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(page == 'chat' ? title : 'Trace • Rust beta'),
      leading: ['chat', 'verify'].contains(page)
          ? BackButton(
              onPressed: () {
                if (busy) return;
                timer?.cancel();
                setState(() {
                  page = 'rooms';
                  rows = [];
                  secret.clear();
                  draft.clear();
                  error = '';
                });
              },
            )
          : null,
    ),
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            if (busy) const LinearProgressIndicator(),
            if (error.isNotEmpty) Text(error),
            if (page == 'chat') ...[
              Expanded(
                child: ListView(
                  reverse: true,
                  children: [
                    for (final m in rows.reversed)
                      ListTile(
                        title: Text(m.body),
                        subtitle: Text(m.sentByMe ? 'You' : m.senderId),
                      ),
                  ],
                ),
              ),
              Row(
                children: [
                  Expanded(child: field('Message', draft)),
                  action('Send', send),
                ],
              ),
            ] else
              Expanded(
                child: ListView(
                  children: [
                    if (page == 'startup' && !busy)
                      action('Retry unlock', start),
                    if (page == 'login') ...[
                      const Text(
                        'Use the Matrix.org browser or a trusted password server. This creates a separate device. Encrypted chat requires verified recovery and backup.',
                      ),
                      SwitchListTile(
                        title: const Text('Matrix.org • browser sign-in'),
                        value: hosted,
                        onChanged: busy
                            ? null
                            : (v) => setState(() {
                                hosted = v;
                                password.clear();
                                server.clear();
                              }),
                      ),
                      if (hosted) action('Continue to Matrix.org', browser),
                      if (pending != null)
                        TextButton(
                          onPressed: () {
                            if (pending?.isCompleted == false) {
                              pending!.complete(Uri());
                            }
                          },
                          child: const Text('Cancel sign-in'),
                        ),
                      if (!hosted) ...[
                        field('Matrix server', server),
                        field('Username', user),
                        field('Password', password, hide: true),
                        action('Sign in', login),
                      ],
                    ],
                    if (page == 'rooms') ...[
                      Text(sdk.me),
                      action('Refresh encrypted chats', list),
                      for (final r in rooms)
                        ListTile(
                          leading: const Icon(Icons.lock_outline),
                          title: Text(r['name']),
                          subtitle: Text(r['id']),
                          onTap: () => run(() => enter(r)),
                        ),
                    ],
                    if (page == 'verify') ...[
                      action('Retry', chat),
                      field('Existing Matrix recovery key', secret, hide: true),
                      action('Verify device', () async {
                        final value = secret.text;
                        secret.clear();
                        await sdk.verify(value);
                        await chat();
                      }),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
