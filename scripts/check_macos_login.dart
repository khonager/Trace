import 'dart:io';

import 'package:flutter/services.dart';
import 'package:trace/core/secure_storage.dart';

import 'check_ios_login.dart' as login;

// CI-only target in a fresh sandbox. Use the real startup and rendered form
// check, then exercise native Keychain across two separate launches.
Future<void> main() async {
  await login.main();
  if (!await File('${Directory.systemTemp.path}/trace-login-ready').exists()) {
    return;
  }
  const storage = MethodChannel('de.khonager.trace/storage');
  final dir = await storage.invokeMethod<String>('prepareMatrixStorage');
  if (dir == null) return;
  await File('$dir/login-rendered').writeAsString('ok');
  const key = 'trace.ci.synthetic';
  final value = await traceSecureStorage.read(key: key);
  if (value == null) {
    await traceSecureStorage.write(key: key, value: 'synthetic');
    if (await traceSecureStorage.read(key: key) != 'synthetic') return;
    await File('$dir/trace-first').writeAsString('ok');
  } else if (value == 'synthetic') {
    await traceSecureStorage.delete(key: key);
    if (await traceSecureStorage.read(key: key) != null) return;
    await File('$dir/trace-second').writeAsString('ok');
  }
}
