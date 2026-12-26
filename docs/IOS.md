# Trace internal TestFlight

Use the existing Apple team. Search App Store Connect for the exact iOS bundle
ID `de.khonager.trace` and check TestFlight for an active internal build before
creating anything. Only if absent, register the explicit ID in Certificates,
Identifiers & Profiles and create the iOS app record with that ID. Do not
change any app that uses another bundle ID.

In Trace → Settings → Secrets and variables → Actions, set repository secrets
from the team's private signing store. Never commit signing material.

- `IOS_DISTRIBUTION_P12_BASE64` and `IOS_CERTIFICATE_PASSWORD` hold the
  base64 Apple Distribution identity and its export password.
- `IOS_PROFILE_BASE64` is the base64 App Store Connect provisioning profile
  for this exact ID and certificate. Profiles from other apps cannot be reused.
- `ASC_ISSUER_ID`, `ASC_KEY_ID` and `ASC_PRIVATE_KEY` belong to an App Store
  Connect team API key with access to Trace. Use the original multiline .p8
  content for the private key.

Rerun **all jobs** on the latest iOS TestFlight run for `unstable` after
adding the secrets. The preflight checks the version in pubspec.yaml and
avoids duplicate uploads. A build awaiting processing, export compliance or
tester assignment needs review in TestFlight. Answer Apple's encryption
questions for the actual Matrix implementation. Assign only the intended
existing internal group. Group names and testers stay out of public CI logs.

The simulator checks first launch and relaunch through the Matrix login screen.
Before relying on a signed build, install it from TestFlight on a test device.
Use disposable accounts on an authorized test homeserver, exchange synthetic
text in a private encrypted room, force quit and reopen, then confirm the same
session, decrypted history and a new encrypted reply. Do not use real messages.
An install with the former project ID has a separate sandbox and Keychain.
Keep it installed until recovery and device verification are confirmed.
