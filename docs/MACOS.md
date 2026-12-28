# Trace for macOS Development

The native Apple Silicon preview targets macOS 13 or newer. It has its own
sandbox and Keychain service, `de.khonager.trace.macos.dev`. It uses the macOS
login Keychain with syncing disabled. Ad-hoc builds lack a team Keychain access
group. A changed build can require renewed Keychain access. Keep a verified
device and recovery method before testing. Use only disposable accounts.

The Apple-platform SQLite adapter stores Matrix data under Application Support
inside the app sandbox, excluded from backup. Startup requires native vodozemac.
The existing consent and manual media controls are unchanged. The mobile-only
GIPHY SDK and automated provider searches have no macOS credentials in this
preview. No mobile API key is copied. Local stickers remain available.

On an Apple Silicon Mac with Xcode, CocoaPods, rustup and Flutter 3.41.9, run
`bash scripts/prepare-macos.sh` from the repository root, then
`flutter run -d macos --release`. The preparation step generates icon sizes
from Trace's artwork, installs Rust compilation targets and verifies the lockfile.

The macOS Development workflow uses a fresh runner to test the rendered login
form, database and synthetic Keychain persistence across launches. It then
rebuilds from lib/main.dart, extracts the ZIP and checks app startup, architecture,
sandbox entitlement, identity and version. The macos-v prerelease includes
the ZIP, SHA-256 sidecar and JSON metadata. This is an unsigned preview with
only local ad-hoc signatures. Gatekeeper can block downloads. Do not bypass
Gatekeeper. Distribution needs an authorized Developer ID Application identity,
hardened runtime, notarization and stapling before general use.
