set -euo pipefail
repo=${TRACE_UI:?}
[[ $(git -C "$repo" rev-parse HEAD^) == ab85962cfc010792bee15a04d184df80d4c69c39 ]]
app=$repo/android/app
main=$app/src/main
[[ ! -e $main/jniLibs && ! -e $app/trace-rust.pro ]]
(cd android && python3 verify.py)
mkdir -p "$repo/lib/rust_beta" "$main/kotlin/chat/trace/client"
cp ui/*.dart "$repo/lib/rust_beta/"
cp android/TraceRustProbe.kt "$main/kotlin/chat/trace/client/"
cp -rl android/jniLibs "$main/"
sed -i 's/android:name="${applicationName}"/android:name="chat.trace.client.TraceRustProbe"/' "$main/AndroidManifest.xml"
sed '/^android {/,$d;s/debugImplementation/implementation/' android/debug.gradle.kts >>"$app/build.gradle.kts"
echo 'android { buildTypes.getByName("release") { proguardFiles("trace-rust.pro") } }' >>"$app/build.gradle.kts"
printf '%s\n' '-keep class chat.trace.client.TraceRustProbe** { *; }' '-keep class org.rustls.** { *; }' >"$app/trace-rust.pro"
cd "$repo"
flutter build apk --release --target-platform android-arm64,android-x64 --no-pub -t lib/rust_beta/main.dart
