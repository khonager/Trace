"""Simulator only. No live authorization or private URLs."""
import sys, subprocess as sp, time
from pathlib import Path
main=Path('lib/rust_beta/main.dart')
if sys.argv[1]=='instrument':
    scene=Path('ios/Runner/SceneDelegate.swift')
    scene.write_text(scene.read_text().replace('    guard contexts.count', '''
    guard !contexts.isEmpty else { return }
    let temp=FileManager.default.temporaryDirectory
    try? Data("ok".utf8).write(to: temp.appendingPathComponent("trace-scene"))
    guard contexts.count''').replace('    Self.pendingLogin = raw','''    Self.pendingLogin = raw
    try? Data("ok".utf8).write(to: temp.appendingPathComponent("trace-route"))'''))
    source=main.read_text()
    anchor="    if (await File('${sdk.root}/trace-rust-v3/auth.v1').exists()) {"
    assert source.count(anchor)==1
    main.write_text(source.replace(anchor,"""    await sdk.close();
    final flag=File('${Directory.systemTemp.path}/trace-ready');
    await WidgetsBinding.instance.endOfFrame;
    await traceSecureStorage.write(key:'trace.lab.synthetic',value:'fixture');
    if(await traceSecureStorage.read(key:'trace.lab.synthetic')!='fixture')throw StateError('storage');
    await flag.writeAsString('ready');
    unawaited(()async{
      for(var n=0;n<600;n++){
        final raw=await authReturn.invokeMethod<String>('take');
        if(n==0) await File('${Directory.systemTemp.path}/trace-poll').writeAsString('ok');
        if(raw!=null){
          await File('${Directory.systemTemp.path}/trace-dart').writeAsString('ok');
          if(raw=='com.github.khonager.trace:/login?error=access_denied&state=fixture' &&
             await authReturn.invokeMethod<String>('take')==null){
            await File('${Directory.systemTemp.path}/trace-return').writeAsString('once');
          }
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds:500));
      }
    }());
"""+anchor))
    sys.exit()
device=sys.argv[1]
app='de.khonager.trace'
def sim(op,*args):
    return sp.check_output(['xcrun','simctl',op,device,*args],timeout=80).decode().strip()
tmp=Path(sim('get_app_container',app,'data'))/'tmp'
def wait(name,value):
    marker=tmp/('trace-'+name)
    for _ in range(180):
        if marker.exists() and marker.read_text()==value:
            marker.unlink()
            return
        time.sleep(.5)
    print('Synthetic stages',[(k,(tmp/('trace-'+k)).exists()) for k in ['ready','scene','route','poll','dart','return']],flush=True)
    raise RuntimeError('Missing '+name+' marker')
callback='com.github.khonager.trace:/login?error=access_denied&state=fixture'
sim('launch',app)
wait('ready','ready')
wait('poll','ok')
print('Flutter startup, Rust FFI, Keychain and native channel ready',flush=True)
from http.server import HTTPServer,BaseHTTPRequestHandler
class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"Disposable browser fixture")
    def log_message(self,*args): pass
with HTTPServer(('127.0.0.1',0),Fixture) as server:
    server.timeout=40
    sim('openurl','http://127.0.0.1:'+str(server.server_port))
    server.handle_request()
time.sleep(2)
sim('openurl',callback)
wait('return','once')
print('Warm cancellation returned exactly once',flush=True)
sim('terminate',app)
for k in ['scene','route','dart','poll']:
    (tmp/('trace-'+k)).unlink(missing_ok=True)
sim('openurl',callback)
wait('ready','ready')
wait('return','once')
print('Cold cancellation returned exactly once',flush=True)
