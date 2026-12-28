#!/bin/bash
set -euo pipefail
# Reuse the repository's original Trace artwork, with no remote assets.
icons=macos/Runner/Assets.xcassets/AppIcon.appiconset
for size in 16 32 64 128 256 512 1024; do
  sips -z "$size" "$size" ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png \
    --out "$icons/app_icon_$size.png" >/dev/null
done
rustup target add aarch64-apple-darwin x86_64-apple-darwin
flutter pub get --enforce-lockfile
