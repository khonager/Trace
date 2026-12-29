import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:trace/app/matrix_registration.dart';
import 'package:trace/app/matrix_session_controller.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, required this.controller, this.newClient});
  final http.Client Function()? newClient;

  final MatrixSessionController controller;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _serverFocus = FocusNode();
  final _formKey = GlobalKey<FormState>();
  final _homeserverController = TextEditingController(text: 'matrix.org');
  final _userController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _create = false, _waiting = false, _working = false, _edited = false;
  Uri? _api;
  String? _message;
  bool get _busy => _working || widget.controller.busy;
  bool _obscurePassword = true;

  @override
  void initState() {
    super.initState();
    _restoreHints();
  }

  Future<void> _restoreHints() async {
    final values = await Future.wait([
      widget.controller.readLastHomeserver(),
      widget.controller.readLastUser(),
    ]);
    if (!mounted || _edited) return;
    if (values[0]?.isNotEmpty == true) {
      _homeserverController.text = values[0]!;
    }
    if (values[1]?.isNotEmpty == true) _userController.text = values[1]!;
  }

  @override
  void dispose() {
    _serverFocus.dispose();
    _homeserverController.dispose();
    _userController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _change(bool create) {
    setState(() {
      _edited = true;
      _create = create;
      _api = null;
      _passwordController.clear();
      _userController.clear();
      _message = null;
      _obscurePassword = true;
    });
  }

  Future<void> _submit({bool browser = false}) async {
    if (_busy || _waiting) return;
    _edited = true;
    final name = _userController.text.trim();
    final password = _passwordController.text;
    final client = widget.newClient?.call() ?? http.Client();
    setState(() {
      _working = true;
      _message = null;
    });
    try {
      final server = accountServer(_homeserverController.text);
      final service = MatrixRegistration(client);
      if (_create && _api == null) {
        final info = await service
            .discover(server)
            .timeout(const Duration(seconds: 15));
        if (!mounted) return;
        if (!info.hosted) {
          _api = info.api;
          return;
        }
        browser = true;
      }
      if (browser) {
        await widget.controller.beginSso(server.toString(), register: _create);
        if (mounted) _waiting = true;
        return;
      }
      if (!_formKey.currentState!.validate()) return;
      if (_create) {
        await service
            .register(_api!, name, password)
            .timeout(const Duration(seconds: 30));
        if (!mounted) return;
        _create = false;
        _api = null;
        _passwordController.clear();
        _message = 'Account created. Sign in with your new password.';
        return;
      }
      if (name.startsWith('@') &&
          (!name.contains(':') ||
              name.indexOf(':') < 2 ||
              name.substring(name.indexOf(':') + 1).toLowerCase() !=
                  server.authority)) {
        throw const FormatException(
          'Use a full Matrix ID that matches the selected homeserver.',
        );
      }
      await widget.controller.login(
        homeserver: server.toString(),
        user: name,
        password: password,
      );
    } on FormatException catch (error) {
      _message = error.message;
    } catch (_) {
      _message = widget.controller.actionError ?? matrixAuthError('');
    } finally {
      client.close();
      if (mounted) {
        setState(() {
          _working = false;
        });
      }
    }
  }

  Future<void> _cancel() async {
    try {
      await widget.controller.cancelBrowserLogin();
      if (mounted) {
        setState(() {
          _waiting = false;
          _message = 'Browser sign-in cancelled. You can try again.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _message = 'Could not cancel. Retry cancellation.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          widget.controller.addingProfile
                              ? 'Add Matrix profile'
                              : _create
                              ? 'Create a Matrix account'
                              : 'Sign in to Matrix',
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 8),
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment(value: false, label: Text('Sign in')),
                            ButtonSegment(
                              value: true,
                              label: Text('Create account'),
                            ),
                          ],
                          selected: {_create},
                          showSelectedIcon: false,
                          onSelectionChanged: _busy || _waiting
                              ? null
                              : (values) {
                                  if (values.single != _create) {
                                    _change(values.single);
                                  }
                                },
                        ),
                        const SizedBox(height: 20),
                        TextFormField(
                          key: const Key('homeserver-field'),
                          controller: _homeserverController,
                          focusNode: _serverFocus,
                          enabled: !_busy && !_waiting && _api == null,
                          onChanged: (_) {
                            _edited = true;
                            _passwordController.clear();
                          },

                          autocorrect: false,
                          keyboardType: TextInputType.url,
                          decoration: const InputDecoration(
                            labelText: 'Homeserver',
                            hintText: 'matrix.org',
                            helperText:
                                'matrix.org recommended • or enter your own',
                            helperMaxLines: 2,
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 14),
                        if (_api == null && !_busy && !_waiting)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              icon: const Icon(Icons.dns_outlined),
                              label: const Text('Choose homeserver'),
                              onPressed: () async {
                                final choice = await showModalBottomSheet<bool>(
                                  context: context,
                                  builder: (context) => SafeArea(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        ListTile(
                                          title: const Text('matrix.org'),
                                          subtitle: const Text('Recommended'),
                                          onTap: () =>
                                              Navigator.pop(context, true),
                                        ),
                                        ListTile(
                                          title: const Text(
                                            'Use another homeserver',
                                          ),
                                          onTap: () =>
                                              Navigator.pop(context, false),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                                if (choice == null || !mounted) return;
                                _change(_create);
                                _homeserverController.text = choice
                                    ? 'matrix.org'
                                    : '';
                                if (!choice) {
                                  _serverFocus.requestFocus();
                                }
                              },
                            ),
                          ),
                        if (_api != null)
                          TextButton(
                            onPressed: _busy ? null : () => _change(true),
                            child: const Text('Change homeserver'),
                          ),
                        if (_create && _api == null)
                          const Text(
                            'Continue to check registration options. Managed servers open their secure sign-up page in your browser.',
                          ),
                        if (_api != null)
                          Text(
                            'Register with ${_api!.authority} for @username:${accountServer(_homeserverController.text).authority}',
                          ),
                        if (!_create || _api != null) ...[
                          TextFormField(
                            key: const Key('matrix-user-field'),
                            controller: _userController,
                            enabled: !_busy && !_waiting,
                            onChanged: (_) => _edited = true,
                            autocorrect: false,
                            autofillHints: const [AutofillHints.username],
                            decoration: InputDecoration(
                              labelText: _create
                                  ? 'Username'
                                  : 'Matrix ID or username',
                              hintText: _create ? 'you' : '@you:matrix.org',
                              border: OutlineInputBorder(),
                            ),
                            validator: (value) => value?.trim().isEmpty == true
                                ? 'Enter your Matrix ID or username.'
                                : _create &&
                                      !RegExp(
                                        r'^[a-z0-9._=/-]+$',
                                      ).hasMatch(value!.trim())
                                ? 'Use lowercase letters, numbers or . _ = / -'
                                : null,
                          ),
                          const SizedBox(height: 14),
                          TextFormField(
                            key: const Key('matrix-password-field'),
                            controller: _passwordController,
                            enabled: !_busy && !_waiting,
                            onChanged: (_) => _edited = true,
                            obscureText: _obscurePassword,
                            autofillHints: [
                              _create
                                  ? AutofillHints.newPassword
                                  : AutofillHints.password,
                            ],
                            onFieldSubmitted: (_) => _submit(),
                            decoration: InputDecoration(
                              labelText: 'Password',
                              border: const OutlineInputBorder(),
                              suffixIcon: IconButton(
                                tooltip: _obscurePassword
                                    ? 'Show password'
                                    : 'Hide password',
                                onPressed: () => setState(
                                  () => _obscurePassword = !_obscurePassword,
                                ),
                                icon: Icon(
                                  _obscurePassword
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                              ),
                            ),
                            validator: (value) => value?.isEmpty == true
                                ? 'Enter your password.'
                                : null,
                          ),
                        ],
                        if ((_message ?? widget.controller.actionError)
                            case final error?) ...[
                          const SizedBox(height: 14),
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              error,
                              key: const Key('login-error'),
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        if (_waiting) ...[
                          const Text(
                            'Finish in your browser and return to Trace.',
                          ),
                          OutlinedButton(
                            onPressed: _busy ? null : _cancel,
                            child: const Text('Cancel browser sign-in'),
                          ),
                        ] else ...[
                          FilledButton(
                            key: const Key('matrix-login-button'),
                            onPressed: _busy ? null : () => _submit(),
                            child: _busy
                                ? const SizedBox.square(
                                    dimension: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Text(
                                    _create
                                        ? (_api == null
                                              ? 'Continue'
                                              : 'Create account')
                                        : 'Sign in',
                                  ),
                          ),
                          const SizedBox(height: 10),
                          if (!_create)
                            OutlinedButton.icon(
                              key: const Key('matrix-sso-button'),
                              onPressed: _busy
                                  ? null
                                  : () => _submit(browser: true),
                              icon: const Icon(Icons.open_in_browser),
                              label: const Text('Sign in with browser'),
                            ),
                        ],
                        if (!_waiting &&
                            !_busy &&
                            widget.controller.canCancelProfileLogin) ...[
                          const SizedBox(height: 10),
                          TextButton(
                            key: const Key('cancel-profile-login'),
                            onPressed: widget.controller.busy
                                ? null
                                : widget.controller.cancelProfileLogin,
                            child: const Text('Back to current profile'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
