"""Simulator only. No live authorization or private URLs."""
import sys, subprocess as sp, time
from pathlib import Path
main=Path('lib/rust_beta/main.dart')
if sys.argv[1]=='instrument':
    delegate=Path('ios/Runner/AppDelegate.swift')
    delegate.write_text(delegate.read_text().replace('    return super.application', '''    try? Data("ok".utf8).write(to: FileManager.default.temporaryDirectory.appendingPathComponent("trace-native"))
    return super.application'''))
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
    main.write_text(source.replace(anchor,"""    Future<void> mark(String stage)async{await File('${Directory.systemTemp.path}/trace-$stage').writeAsString('ok');}
    await mark('configured');
    await sdk.close();
    await mark('rust');
    final flag=File('${Directory.systemTemp.path}/trace-ready');
    await WidgetsBinding.instance.endOfFrame;
    await mark('frame');
    await traceSecureStorage.write(key:'trace.lab.synthetic',value:'fixture');
    if(await traceSecureStorage.read(key:'trace.lab.synthetic')!='fixture')throw StateError('storage');
    await flag.writeAsString('ready');
    unawaited(()async{
      for(var n=0;n<600;n++){
        final raw=await authReturn.invokeMethod<String>('take');
        if(n==0) await File('${Directory.systemTemp.path}/trace-poll').writeAsString('ok');
        if(raw!=null){
          await File('${Directory.systemTemp.path}/trace-dart').writeAsString('ok');
          if(raw=='com.github.khonager.trace:/login?code=synthetic&state=fixture' &&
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
    return sp.check_output(['xcrun','simctl',op,device,*args],timeout=120,stderr=sp.DEVNULL).decode().strip()
tmp=Path(sim('get_app_container',app,'data'))/'tmp'
stages='native configured rust frame ready poll scene route dart return'.split()
def snapshot():
    result=sp.run(['pgrep','-f','/Runner.app/Runner'],stdout=sp.PIPE,stderr=sp.DEVNULL,timeout=5)
    return ('process='+str(result.returncode==0),' '.join(k for k in stages if (tmp/('trace-'+k)).exists()))
def exercise(op,*args):
    for k in stages: (tmp/('trace-'+k)).unlink(missing_ok=True)
    begin=time.monotonic()
    proc=sp.Popen(['xcrun','simctl',op,device,*args],stdout=sp.DEVNULL,stderr=sp.DEVNULL)
    last=None
    try:
        while time.monotonic()-begin<255:
            state=(proc.poll(),*snapshot())
            if state!=last:
                print(op,int(time.monotonic()-begin),'exit/process/stages',state,flush=True)
                last=state
            if state[0] not in (0,None):raise RuntimeError(op+' rejected')
            if state[0]==0 and all((tmp/('trace-'+k)).exists() for k in ('ready','poll')):
                return
            time.sleep(1)
        raise TimeoutError('Trace app readiness')
    finally:
        if proc.poll() is None:proc.kill();proc.wait()
def wait(name,value):
    marker=tmp/('trace-'+name)
    for _ in range(180):
        if marker.exists() and marker.read_text()==value:
            marker.unlink()
            return
        time.sleep(.5)
    print('Synthetic stages',[(k,(tmp/('trace-'+k)).exists()) for k in ['ready','scene','route','poll','dart','return']],flush=True)
    raise RuntimeError('Missing '+name+' marker')
callback='com.github.khonager.trace:/login?code=synthetic&state=fixture'
exercise('launch',app)
wait('ready','ready')
wait('poll','ok')
print('Flutter startup, Rust FFI, Keychain and native channel ready',flush=True)
from http.server import HTTPServer,BaseHTTPRequestHandler
class Fixture(BaseHTTPRequestHandler):
    visited=False
    def do_GET(self):
        Fixture.visited=True
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"Disposable browser fixture")
    def log_message(self,*args): pass
with HTTPServer(('127.0.0.1',0),Fixture) as server:
    server.timeout=40
    sim('openurl','http://127.0.0.1:'+str(server.server_port))
    server.handle_request()
    if not Fixture.visited:raise RuntimeError('Browser never reached loopback')
print('Safari reached loopback',flush=True)
time.sleep(2)
sim('openurl',callback)
wait('return','once')
print('Warm synthetic response returned exactly once',flush=True)
sim('terminate',app)
for k in ['scene','route','dart','poll']:
    (tmp/('trace-'+k)).unlink(missing_ok=True)
exercise('openurl',callback)
wait('ready','ready')
wait('return','once')
print('Cold synthetic response returned exactly once',flush=True)
