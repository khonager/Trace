"""Simulator only. No live authorization or private URLs."""
import sys, subprocess as sp, time
from pathlib import Path
main=Path('lib/rust_beta/main.dart')
if sys.argv[1]=='instrument':
    delegate=Path('ios/Runner/AppDelegate.swift')
    delegate.write_text(delegate.read_text().replace('    return super.application', '''    try? Data("ok".utf8).write(to: FileManager.default.temporaryDirectory.appendingPathComponent("trace-native"))
    return super.application'''))
    swift=delegate.read_text()
    guard='url.scheme == "https", url.host == "account.matrix.org", (url.port ?? 443) == 443,'
    assert swift.count(guard)==1
    swift=swift.replace(guard,'url.scheme == "http", url.host == "127.0.0.1", url.port == 18748,')
    swift=swift.replace('    if !auth.start() {','''    let started = auth.start()
    try? Data("ok".utf8).write(to: FileManager.default.temporaryDirectory.appendingPathComponent(started ? "trace-started" : "trace-failed"))
    if !started {''')
    delegate.write_text(swift)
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
    for(var n=0;n<100;n++){
      if(WidgetsBinding.instance.lifecycleState==AppLifecycleState.resumed)break;
      await Future<void>.delayed(const Duration(milliseconds:200));
    }
    await Future<void>.delayed(const Duration(seconds:1));
    if(await keys.read(RustDeviceKeys.name)==null)await keys.provisionFresh();
    await mark('poll');
    final first=await appleAuthorize(Uri.parse('http://127.0.0.1:18748/login'));
    await mark('dart');
    if(first.toString()!='com.github.khonager.trace:/login?code=synthetic&state=fixture')throw StateError('shape');
    for(var attempt=0;attempt<2;attempt++){
      try{
        await sdk.finish(first);
        throw StateError('unexpected session');
      }on SignInFailure catch(e){
        if(e.stage!='return-session')rethrow;
      }
    }
    await mark('rejected');
    await Future<void>.delayed(const Duration(seconds:1));
    final pendingAuth=appleAuthorize(Uri.parse('http://127.0.0.1:18748/hold'));
    await Future<void>.delayed(const Duration(seconds:3));
    await authReturn.invokeMethod<void>('cancel');
    if((await pendingAuth).hasScheme)throw StateError('cancel');
    await mark('cancelled');
    await File('${Directory.systemTemp.path}/trace-return').writeAsString('once');
"""+anchor))
    sys.exit()
device=sys.argv[1]
app='de.khonager.trace'
def sim(op,*args):
    return sp.check_output(['xcrun','simctl',op,device,*args],timeout=120,stderr=sp.DEVNULL).decode().strip()
tmp=Path(sim('get_app_container',app,'data'))/'tmp'
stages='native configured rust frame ready poll started failed dart rejected cancelled return'.split()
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
    print('Synthetic stages',[(k,(tmp/('trace-'+k)).exists()) for k in stages],flush=True)
    raise RuntimeError('Missing '+name+' marker')
from http.server import HTTPServer,BaseHTTPRequestHandler
from threading import Thread
class Fixture(BaseHTTPRequestHandler):
    hits=0
    def do_GET(self):
        if self.path=='/login':
            Fixture.hits+=1
            print('Disposable authorize endpoint reached',flush=True)
            self.send_response(302)
            self.send_header('Location','com.github.khonager.trace:/login?code=synthetic&state=fixture')
        else:
            self.send_response(200)
        self.end_headers()
    def log_message(self,*args): pass
with HTTPServer(('127.0.0.1',18748),Fixture) as server:
    Thread(target=server.serve_forever,daemon=True).start()
    for attempt in range(2):
        exercise('launch',app)
        try:
            wait('return','once')
        finally:
            print('AuthenticationServices stages',snapshot(),flush=True)
        assert Fixture.hits==attempt+1
        print('Native return, Rust rejection without pending login, replay denial and cancellation passed',flush=True)
        sim('terminate',app)
    server.shutdown()
