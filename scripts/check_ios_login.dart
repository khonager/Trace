// Debug-only simulator entry point. The archive explicitly targets lib/main.dart.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:trace/main.dart' as trace;

Future<void> main() async {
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
