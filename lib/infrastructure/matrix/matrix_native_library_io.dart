import 'dart:io';

String get matrixCryptoLibraryPath {
  if (Platform.isLinux) {
    final executableDirectory = File(Platform.resolvedExecutable).parent.path;
    return '$executableDirectory${Platform.pathSeparator}lib${Platform.pathSeparator}';
  }
  if (Platform.isWindows) {
    final executableDirectory = File(Platform.resolvedExecutable).parent.path;
    // FRB resolves this as a URI; drive-letter paths are not URI paths.
    return Directory(executableDirectory).uri.toString();
  }
  return './';
}

String get matrixCryptoLibraryStem => Platform.isIOS || Platform.isMacOS
    ? 'flutter_vodozemac'
    : 'vodozemac_bindings_dart';
