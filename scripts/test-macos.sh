#!/bin/bash
set -euo pipefail
[[ $(uname -m) == arm64 && "${GITHUB_ACTIONS:-}" == true ]]
app=build/macos/Build/Products/Release/Trace.app
db="$HOME/Library/Containers/de.khonager.trace.macos.dev/Data/Library/Application Support/Matrix"
# Refuse to touch an existing user's store. Use only a fresh hosted runner.
[[ ! -e "$db" ]]
flutter build macos --release --target=scripts/check_macos_login.dart --no-tree-shake-icons
for attempt in first second; do
  "$app/Contents/MacOS/Trace" >/dev/null 2>&1 &
  pid=$!
  trap 'kill "$pid" 2>/dev/null || true' EXIT
  for tick in {1..60}; do
    if [[ -s "$db/trace-$attempt" ]]; then break; fi
    kill -0 "$pid" || break
    sleep 1
  done
  test -s "$db/matrix.sqlite" || { echo 'No sandboxed Matrix database'; exit 1; }
  test -s "$db/login-rendered" || { echo 'Matrix login did not render'; exit 1; }
  test -s "$db/trace-$attempt" || { echo 'Synthetic Keychain check failed'; exit 1; }
  echo "Matrix startup and Keychain verified on $attempt launch"
  kill "$pid"
  wait "$pid" || true
  trap - EXIT
done
