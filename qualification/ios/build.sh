set -euo pipefail
export IPHONEOS_DEPLOYMENT_TARGET=15.0 CARGO_PROFILE_RELEASE_DEBUG=0
for arch in "$@"; do
  case "$arch" in
    sim) target=aarch64-apple-ios-sim; sdk=iphonesimulator;;
    device) target=aarch64-apple-ios; sdk=iphoneos;;
    *) exit 2;;
  esac
  rustup target add "$target"
  SDKROOT="$(xcrun --sdk "$sdk" --show-sdk-path)" cargo rustc --manifest-path qualification/android/Cargo.toml --locked --release --lib --target "$target" --crate-type staticlib
  mkdir -p "ios/Flutter/$arch"
  cp "qualification/android/target/$target/release/libtrace_sandbox.a" "ios/Flutter/$arch/"
done
