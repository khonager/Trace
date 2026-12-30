import 'dart:async';

import 'package:trace/features/settings/application/appearance_settings.dart';
import 'package:trace/features/lock/privacy_routes.dart';
import 'package:trace/features/lock/lock_widgets.dart';
import 'package:trace/features/auth/presentation/restored_session_gate.dart';
import 'package:flutter/material.dart';
import 'package:trace/app/matrix_session_controller.dart';
import 'package:trace/app/trace_home_shell.dart';
import 'package:trace/core/matrix/matrix_client_port.dart';
import 'package:trace/features/auth/presentation/login_page.dart';
import 'package:trace/features/settings/presentation/matrix_verification_overlay.dart';

/// Starts the replaceable Flutter shell.
///
/// Product and protocol code must not depend on this layer. The visual design
/// is intentionally absent until a design direction has been selected.
void runTraceApp(MatrixSessionController controller) {
  runApp(TraceApp(controller: controller));
}

ThemeData _darkTheme() => ThemeData(
  colorScheme:
      ColorScheme.fromSeed(
        seedColor: const Color(0xFF889EAE),
        brightness: Brightness.dark,
      ).copyWith(
        primary: const Color(0xFFD1E6F8),
        onPrimary: const Color(0xFF102331),
        surface: const Color(0xFF191C20),
        onSurface: const Color(0xFFF1F3F6),
        surfaceContainer: const Color(0xFF24282D),
        surfaceContainerHigh: const Color(0xFF333A42),
        secondaryContainer: const Color(0xFF314D62),
        onSecondaryContainer: const Color(0xFFE5F3FF),
      ),
  scaffoldBackgroundColor: const Color(0xFF111417),
  useMaterial3: true,
);

void runTraceBootstrapError(Object error) {
  runApp(
    MaterialApp(
      title: 'Trace',
      darkTheme: _darkTheme(),
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline, size: 44),
                    const SizedBox(height: 16),
                    const Text(
                      'Trace could not start',
                      style: TextStyle(fontSize: 22),
                    ),
                    const SizedBox(height: 10),
                    SelectableText(
                      error.toString().replaceFirst('Exception: ', ''),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Your account has not been modified. Restart after resolving the platform or storage error.',
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class TraceApp extends StatefulWidget {
  const TraceApp({super.key, this.controller});

  /// Null keeps the interaction prototype available to isolated widget tests.
  /// Production always supplies the real Matrix session controller.
  final MatrixSessionController? controller;

  @override
  State<TraceApp> createState() => _TraceAppState();
}

class _TraceAppState extends State<TraceApp> {
  final _appearance = AppearanceSettings();
  ThemeMode _mode = ThemeMode.system;

  @override
  void initState() {
    super.initState();
    _appearance.addListener(_syncTheme);
    unawaited(_appearance.load().catchError((Object _) {}));
  }

  void _syncTheme() {
    if (_mode != _appearance.themeMode) {
      setState(() => _mode = _appearance.themeMode);
    }
  }

  @override
  void dispose() {
    _appearance.removeListener(_syncTheme);
    _appearance.dispose();
    super.dispose();
  }

  final _navigatorKey = GlobalKey<NavigatorState>();
  final _privacyRoutes = PrivacyRoutes();
  MatrixSessionController? get controller => widget.controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
      navigatorObservers: [_privacyRoutes],
      title: 'Trace',
      debugShowCheckedModeBanner: false,
      themeMode: _mode,
      darkTheme: _darkTheme(),
      theme: ThemeData(
        colorScheme: const ColorScheme.light(
          primary: Color(0xFF202124),
          onPrimary: Colors.white,
          surface: Color(0xFFF7F7F5),
          onSurface: Color(0xFF202124),
          surfaceContainer: Color(0xFFECECEA),
          surfaceContainerHigh: Color(0xFFE3E3E0),
          secondaryContainer: Color(0xFFD7D7D3),
          onSecondaryContainer: Color(0xFF202124),
          outline: Color(0xFFC9C9C5),
        ),
        dividerTheme: const DividerThemeData(
          color: Color(0xFFD7D7D3),
          thickness: 0.7,
          space: 1,
        ),
        scaffoldBackgroundColor: const Color(0xFFE9E9E6),
        useMaterial3: true,
      ),
      builder: controller == null
          ? null
          : (context, child) => RestoredSessionGate(
              controller: controller!,
              child: LockHost(
                onSpacesClosed: _privacyRoutes.closeTransientRoutes,
                child: MatrixVerificationOverlay(
                  controller: controller!,
                  child: child ?? const SizedBox.shrink(),
                ),
              ),
            ),
      home: controller == null
          ? TraceHomeShell(appearance: _appearance)
          : _SessionGate(controller: controller!, appearance: _appearance),
    );
  }
}

class _SessionGate extends StatelessWidget {
  const _SessionGate({required this.controller, required this.appearance});

  final AppearanceSettings appearance;

  final MatrixSessionController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final snapshot = controller.snapshot;
        if (snapshot.isLoggedIn) {
          return TraceHomeShell(
            key: ValueKey(controller.activeProfileId),
            appearance: appearance,
            controller: controller,
          );
        }
        if (snapshot.phase == MatrixConnectionPhase.starting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        return LoginPage(controller: controller);
      },
    );
  }
}
