set -euo pipefail
repo=${TRACE_UI:?}
app=$repo/android/app
main=$app/src/main
[[ ! -e $main/jniLibs && ! -e $app/trace-rust.pro ]]
(cd android && python3 verify.py)
mkdir -p "$repo/lib/rust_beta" "$main/kotlin/chat/trace/client"
for f in ui/*.dart.in; do cp "$f" "$repo/lib/rust_beta/$(basename "$f" .in)"; done
cp android/TraceRustProbe.kt android/TraceAuthReturn.kt "$main/kotlin/chat/trace/client/"
cp -rl android/jniLibs "$main/"
sed -i 's/android:name="${applicationName}"/android:name="chat.trace.client.TraceRustProbe"/' "$main/AndroidManifest.xml"
# Rust beta only: replace legacy callback; native one-shot buffer owns the return.
python3 - "$main/AndroidManifest.xml" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1]); s = p.read_text()
old = '<data android:scheme="trace" android:host="login" />'
anchor = '<intent-filter android:autoVerify="false">'
assert s.count(old) == 1 and s.count(anchor) == 1
s = s.replace(old, '<data android:scheme="com.github.khonager.trace" android:sspPrefix="/login?" />')
s = s.replace(anchor, '<meta-data android:name="flutter_deeplinking_enabled" android:value="false" />\n            ' + anchor)
# Keep the original Flutter/native transaction in the existing task even when
# an external browser dispatches from a different task.
assert s.count('android:launchMode="singleTop"') == 1
assert s.count('android:taskAffinity=""') == 1
s = s.replace('android:launchMode="singleTop"', 'android:launchMode="singleTask"')
s = s.replace('android:taskAffinity=""', 'android:taskAffinity="chat.trace.client"')
p.write_text(s)
activity = p.parent / 'kotlin/chat/trace/client/MainActivity.kt'
s = activity.read_text()
for old, new in [
    ('        TracePush.visible = true', '        TraceAuthReturn.capture(intent)\n        TracePush.visible = true'),
    ('        super.onNewIntent(intent)', '        TraceAuthReturn.capture(intent)\n        super.onNewIntent(intent)\n        setIntent(intent)'),
    ('        super.configureFlutterEngine(flutterEngine)', '        super.configureFlutterEngine(flutterEngine)\n        TraceAuthReturn.install(flutterEngine)'),
]:
    assert s.count(old) == 1
    s = s.replace(old, new)
activity.write_text(s)
PY
sed '/^android {/,$d;s/debugImplementation/implementation/' android/debug.gradle.kts >>"$app/build.gradle.kts"
echo 'android { buildTypes.getByName("release") { proguardFiles("trace-rust.pro") } }' >>"$app/build.gradle.kts"
printf '%s\n' '-keep class chat.trace.client.TraceRustProbe** { *; }' '-keep class org.rustls.** { *; }' >"$app/trace-rust.pro"
cd "$repo"


# Reuse presentation widgets only. The Rust entrypoint owns its session.
cat >> "$repo/lib/features/chat/presentation/chats_page.dart" <<'DART'

// Use the original two-word convention without splitting a Unicode grapheme.
// A Matrix user ID contributes only its localpart, never its server address.
String _traceInitials(String label) {
  var value=label.trim();
  if(value.isEmpty||value.startsWith('!'))return '?';
  if(value.startsWith('@'))value=value.substring(1).split(':').first;
  final letters=value.split(RegExp(r'\s+')).where((s)=>s.isNotEmpty)
      .take(2).map((part)=>part.characters.first.toUpperCase().characters.first).join();
  return letters.isEmpty?'?':letters;
}

Widget traceAvatar(String label,{Uint8List? photo}) => ExcludeSemantics(child:_InitialsAvatar(
  mediaUri:photo==null?null:Uri(scheme:"trace",path:"avatar"),onLoadMediaThumbnail:(_)async=>photo!,initials:_traceInitials(label),diameter:36));

Widget traceRoomRow(String id,String name,VoidCallback open,{String preview="",String time="",Uint8List? photo}) {
 final label=name.trim().isEmpty?'Encrypted chat':name.trim();
 return SizedBox(height:_conversationRowHeight,child:_ConversationRow(
   conversation:_Conversation(id:id,name:label,initials:_traceInitials(label),
     profileMediaUri:photo==null?null:Uri(scheme:"trace",path:"avatar"),preview:preview,time:time,unreadCount:0,messages:[]),
   selected:false,avatarVisible:true,onTap:open,
   onLoadMediaThumbnail: (_) async => photo!));
}
DART

dart analyze lib/rust_beta
