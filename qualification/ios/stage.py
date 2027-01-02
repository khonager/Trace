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
# Only ASWebAuthenticationSession owns the return. No global URL handler.
data.pop('CFBundleURLTypes',None)
plist.write_bytes(plistlib.dumps(data))
replace(main,"import 'package:url_launcher/url_launcher.dart';","")
src=main.read_text()
start=src.index('    // Discard any orphaned')
end=src.index('      if (!redirect.hasScheme',start)
src=src[:start]+"""    final url = await sdk.begin();
    loginError = 'Could not open browser.';
    final response = Completer<Uri>();
    pending = response;
    try {
      if (mounted) setState(() {});
      reportProgress('Waiting for browser sign-in…');
      final redirect = await Future.any([appleAuthorize(url),response.future])
          .timeout(const Duration(minutes:5));
"""+src[end:]
src=src.replace('      receiver?.cancel();',"""      try {
        await authReturn.invokeMethod<void>('cancel');
      } finally {
        await sdk.cancel();
      }""").replace('      }\n      await sdk.cancel();','      }')
src=src.replace('  Future<void> browser()',"""  Future<Uri> appleAuthorize(Uri url) async {
    final raw=await authReturn.invokeMethod<String>('authorize',url.toString());
    return raw==null?Uri():Uri.parse(raw);
  }

  Future<void> browser()""")
assert 'launchUrl' not in src and 'appleAuthorize(Uri' in src
main.write_text(src)
app='ios/Runner/AppDelegate.swift'
replace(app,'import UIKit','''import UIKit
import AuthenticationServices

private final class TraceBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
  private let anchor: UIWindow
  private var session: ASWebAuthenticationSession?
  private var reply: FlutterResult?
  private var current: UUID?
  init(anchor: UIWindow) { self.anchor = anchor; super.init() }
  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }
  func cancel() {
    let active = session
    let send = reply
    current = nil
    reply = nil
    session = nil
    active?.cancel()
    send?(nil)
  }
  func begin(_ url: URL, _ result: @escaping FlutterResult) {
    let id = UUID()
    current = id
    reply = result
    let auth = ASWebAuthenticationSession(url: url, callbackURLScheme: "com.github.khonager.trace") { [weak self] callback, error in
      DispatchQueue.main.async {
        guard let self = self, self.current == id, let send = self.reply else { return }
        self.current = nil
        self.session = nil
        self.reply = nil
        if let e = error as? ASWebAuthenticationSessionError, e.code == .canceledLogin { send(nil); return }
        guard error == nil, let raw = callback?.absoluteString, raw.utf8.count <= 8192,
              raw.hasPrefix("com.github.khonager.trace:/login?") else {
          send(FlutterError(code:"return", message:"Cannot verify sign-in response", details:nil)); return
        }
        send(raw)
      }
    }
    auth.presentationContextProvider = self
    auth.prefersEphemeralWebBrowserSession = true
    session = auth
    if !auth.start() {
      current = nil
      reply = nil
      session = nil
      result(FlutterError(code:"start",message:"Cannot start sign-in",details:nil))
    }
  }
  var busy: Bool { current != nil }
}
''')
replace(app,'    let storage = FlutterMethodChannel(','''    let auth = FlutterMethodChannel(name: "chat.trace/rust-auth-return",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    var browser: TraceBrowser?
    auth.setMethodCallHandler { call, result in
      if call.method == "cancel" { browser?.cancel(); browser = nil; result(nil); return }
      guard call.method == "authorize" else { result(FlutterMethodNotImplemented); return }
      guard browser?.busy != true, let value = call.arguments as? String,
            let url = URL(string: value), url.user == nil, url.password == nil,
            url.scheme == "https", url.host == "account.matrix.org", (url.port ?? 443) == 443,
            let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
              .first(where: { $0.activationState == .foregroundActive })?.windows.first(where: { $0.isKeyWindow })
      else { result(FlutterError(code:"presentation", message:"Sign-in unavailable",details:nil)); return }
      let owner = TraceBrowser(anchor: window)
      browser = owner
      owner.begin(url, result)
    }
    let storage = FlutterMethodChannel(''')
replace(app,'"prepareMatrixStorage"','"prepareRustStorage"')
replace(app,'root.appendPathComponent("Matrix", isDirectory: true)','root.appendPathComponent("TraceRustV1", isDirectory: true)')
replace(app,'        var values = URLResourceValues()', '''        try files.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                ofItemAtPath: root.path)
        var values = URLResourceValues()''')
Path('ios/Runner/SceneDelegate.swift').write_text("""import Flutter
import UIKit
class SceneDelegate: FlutterSceneDelegate {}
""")
for config in ['Debug','Release']:
    with open(f'ios/Flutter/{config}.xcconfig','a') as out:
        out.write("""
ENABLE_DEBUG_DYLIB = NO
TRACE_SDK[sdk=iphoneos*] = device
TRACE_SDK[sdk=iphonesimulator*] = sim
OTHER_LDFLAGS = $(inherited) "$(PROJECT_DIR)/Flutter/$(TRACE_SDK)/libtrace_sandbox.a" -Wl,-u,_trace_call,-u,_trace_release,-export_dynamic -framework Security -framework SystemConfiguration -framework CoreFoundation -lc++ -lz -liconv
""")
