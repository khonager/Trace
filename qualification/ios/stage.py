"""Stage the Rust target only in a clean iOS build checkout."""
from pathlib import Path
import plistlib
def replace(path, old, new):
    p=Path(path)
    data=p.read_text()
    assert data.count(old)==1, (path,old)
    p.write_text(data.replace(old,new))

ui=Path('lib/rust_beta')
ui.mkdir()
for src in Path('qualification/ui').glob('*.dart.in'):
    (ui/src.stem).write_text(src.read_text())
# Share the Android presentation adapter without running any Gradle setup.
widgets=Path('qualification/stage.sh').read_text().split("<<'DART'\n")[-1].split('\nDART\n')[0]
assert 'Widget traceRoomRow' in widgets and 'Widget traceAvatar' in widgets
with open('lib/features/chat/presentation/chats_page.dart','a') as out:
    out.write(widgets+'\n')
replace('pubspec.yaml','\ndependencies:\n','\ndependencies:\n  ffi: ^2.1.4\n')
replace(ui/'bridge.dart','DynamicLibrary.open(library)','DynamicLibrary.process()')
main=ui/'main.dart'
replace(main,"'libtrace_sandbox.so'","'process'")
replace(main,"final base=(await getApplicationSupportDirectory()).path;","""final base=await const MethodChannel('de.khonager.trace/storage')
        .invokeMethod<String>('prepareRustStorage');
    if(base==null||base.isEmpty)throw StateError('storage');""")
replace(main,"import 'package:path_provider/path_provider.dart';","")
replace(main,'Trace Android dev.123','Trace iOS Rust')
replace(main,'Android browser return unavailable','Browser return unavailable')
replace(main,'Could not open Android browser','Could not open browser')
replace(main,'Sign in with your existing account.', 'Sign in with your existing account to start a new session. Earlier data stays separate. You can send new messages without restoring old chats.')
plist=Path('ios/Runner/Info.plist')
data=plistlib.loads(plist.read_bytes())
data['CFBundleURLTypes']=[dict(CFBundleURLName='de.khonager.trace.login',CFBundleURLSchemes=['com.github.khonager.trace'])]
plist.write_bytes(plistlib.dumps(data))
app='ios/Runner/AppDelegate.swift'
replace(app,'    let storage = FlutterMethodChannel(','''    let auth = FlutterMethodChannel(name: "chat.trace/rust-auth-return",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    auth.setMethodCallHandler { call, result in
      guard call.method == "take" else { result(FlutterMethodNotImplemented); return }
      let value = SceneDelegate.pendingLogin
      SceneDelegate.pendingLogin = nil
      result(value)
    }
    let storage = FlutterMethodChannel(''')
replace(app,'"prepareMatrixStorage"','"prepareRustStorage"')
replace(app,'root.appendPathComponent("Matrix", isDirectory: true)','root.appendPathComponent("TraceRustV1", isDirectory: true)')
replace(app,'        var values = URLResourceValues()', '''        try files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                ofItemAtPath: root.path)
        var values = URLResourceValues()''')
scene=Path('ios/Runner/SceneDelegate.swift')
s=scene.read_text().split('  private func deliverLogin')[0]
scene.write_text(s.replace('  // app_links buffers the first URL until the initialized client subscribes.\n','')+'''
  static var pendingLogin: String?
  private func deliverLogin(_ contexts: Set<UIOpenURLContext>) {
    guard contexts.count == 1, let raw = contexts.first?.url.absoluteString,
          raw.utf8.count <= 8192, raw.hasPrefix("com.github.khonager.trace:/login?"),
          Self.pendingLogin == nil else { return }
    Self.pendingLogin = raw
  }
}
''')
for config in ['Debug','Release']:
    with open(f'ios/Flutter/{config}.xcconfig','a') as out:
        out.write("""
ENABLE_DEBUG_DYLIB = NO
TRACE_SDK[sdk=iphoneos*] = device
TRACE_SDK[sdk=iphonesimulator*] = sim
OTHER_LDFLAGS = $(inherited) "$(PROJECT_DIR)/Flutter/$(TRACE_SDK)/libtrace_sandbox.a" -Wl,-u,_trace_call,-u,_trace_release,-export_dynamic -framework Security -framework SystemConfiguration -framework CoreFoundation -lc++ -lz -liconv
""")
