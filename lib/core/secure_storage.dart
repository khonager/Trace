import 'package:flutter_secure_storage/flutter_secure_storage.dart';

// Ad-hoc macOS builds have no team access group. Use the user's native
// login Keychain under a dedicated service, never a file or synced store.
// All other platforms retain their existing plugin defaults.
const traceSecureStorage = FlutterSecureStorage(
  mOptions: MacOsOptions(
    accountName: 'de.khonager.trace.macos.dev',
    usesDataProtectionKeychain: false,
  ),
);
