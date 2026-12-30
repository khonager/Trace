import 'dart:convert';
import 'dart:math';

/// Inject Trace secure storage read and write callbacks, scoped to one new
/// Rust profile. Caller serializes provisioning and checks store absence.
final class RustDeviceKeys {
  RustDeviceKeys(this.read, this.write);
  final Future<String?> Function(String name) read;
  final Future<void> Function(String name, String value) write;
  static const name = 'trace.rust.v3.keys';
  Future<void> provisionFresh() async {
    if (await read(name) != null) throw StateError('Existing keys preserved');
    final random = Random.secure();
    String generate() =>
        base64UrlEncode(List.generate(32, (_) => random.nextInt(256)));
    final record = jsonEncode([generate(), generate()]);
    await write(name, record);
    if (await read(name) != record) throw StateError('Storage unavailable');
  }

  Future<({String database, List<int> vault})> unlock() async {
    final raw = await read(name);
    if (raw == null) throw StateError('Storage locked');
    try {
      final values = (jsonDecode(raw) as List).cast<String>();
      if (values.length != 2 ||
          values.first == values.last ||
          values.any((s) => base64Url.decode(s).length != 32)) {
        throw FormatException();
      }
      return (database: values.first, vault: base64Url.decode(values.last));
    } catch (_) {
      throw StateError('Invalid storage record');
    }
  }
}
