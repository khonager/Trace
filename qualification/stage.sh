set -euo pipefail
repo=${TRACE_UI:?}
app=$repo/android/app
main=$app/src/main
[[ ! -e $main/jniLibs && ! -e $app/trace-rust.pro ]]
(cd android && python3 verify.py)
mkdir -p "$repo/lib/rust_beta" "$main/kotlin/chat/trace/client"
for f in ui/*.dart.in; do cp "$f" "$repo/lib/rust_beta/$(basename "$f" .in)"; done
cp android/TraceRustProbe.kt "$main/kotlin/chat/trace/client/"
cp -rl android/jniLibs "$main/"
sed -i 's/android:name="${applicationName}"/android:name="chat.trace.client.TraceRustProbe"/' "$main/AndroidManifest.xml"
# Rust beta only: replace legacy callback; Flutter app_links owns the route.
python3 - "$main/AndroidManifest.xml" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text()
old = '<data android:scheme="trace" android:host="login" />'
anchor = '<intent-filter android:autoVerify="false">'
assert s.count(old) == 1 and s.count(anchor) == 1
s = s.replace(old, '<data android:scheme="com.github.khonager.trace" android:sspPrefix="/login?" />')
s = s.replace(anchor, '<meta-data android:name="flutter_deeplinking_enabled" android:value="false" />\n            ' + anchor)
p.write_text(s)
PY
sed '/^android {/,$d;s/debugImplementation/implementation/' android/debug.gradle.kts >>"$app/build.gradle.kts"
echo 'android { buildTypes.getByName("release") { proguardFiles("trace-rust.pro") } }' >>"$app/build.gradle.kts"
printf '%s\n' '-keep class chat.trace.client.TraceRustProbe** { *; }' '-keep class org.rustls.** { *; }' >"$app/trace-rust.pro"
cd "$repo"
dart analyze lib/rust_beta
