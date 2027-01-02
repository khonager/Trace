"""Simulator only. No live authorization or private URLs."""
import sys, subprocess as sp, time
from pathlib import Path
main=Path('lib/rust_beta/main.dart')
if sys.argv[1]=='sdk':
    import provider,os
    assets=Path(os.environ['TRACE_FIXTURE_DIR'])
    assets.mkdir(mode=0o700)
    provider.cert(assets)
    p=Path('qualification/android/src/lib.rs')
    code=p.read_text()
    assert code.count('.homeserver_url(&server)')==1 and code.count('issuer=c.oauth().server_metadata().await?;')==1
    code=code.replace('.homeserver_url(&server)', '''.homeserver_url(&server)
        .add_root_certificates(vec![matrix_sdk::reqwest::Certificate::from_pem(
          include_bytes!(concat!(env!("TRACE_FIXTURE_DIR"),"/root.pem")))?])''')
    code=code.replace('issuer=c.oauth().server_metadata().await?;', '''issuer=c.oauth().server_metadata().await.map_err(|e|{
        use matrix_sdk::{authentication::oauth::error::OAuthDiscoveryError as D,HttpError as H};
        stage(match &e {
          D::NotSupported=>"lab-unsupported",
          D::Http(H::Reqwest(q)) if q.is_timeout()=>"lab-timeout",
          D::Http(H::Reqwest(q)) if q.is_connect()=>"lab-connect",
          D::Http(H::Reqwest(q)) if q.is_body()=>"lab-body",
          D::Http(H::Reqwest(q)) if q.is_decode()=>"lab-decode",
          D::Http(H::Reqwest(_))=>"lab-request",
          D::Http(H::Api(_))=>"lab-response",
          D::Http(H::IntoHttp(_))=>"lab-version",
          D::Json(_)=>"lab-json", D::Validation(_)=>"lab-policy",D::Url(_)=>"lab-url",
          _=>"lab-other"
        });e
    })?;''')
    p.write_text(code)
    sys.exit()
if sys.argv[1]=='instrument':
    delegate=Path('ios/Runner/AppDelegate.swift')
    delegate.write_text(delegate.read_text().replace('    return super.application', '''    try? Data("ok".utf8).write(to: FileManager.default.temporaryDirectory.appendingPathComponent("trace-native"))
    return super.application'''))
    swift=delegate.read_text()
    guard='url.scheme == "https", url.host == "account.matrix.org", (url.port ?? 443) == 443,'
    assert swift.count(guard)==1
    swift=swift.replace(guard,'url.scheme == "https", url.host == "127.0.0.1", url.port == 18748,')
    swift=swift.replace('    if !auth.start() {','''    let started = auth.start()
    try? Data("ok".utf8).write(to: FileManager.default.temporaryDirectory.appendingPathComponent(started ? "trace-started" : "trace-failed"))
    if !started {''')
    swift=swift.replace('      if call.method == "cancel"', '''      if call.method == "probe" {
        let u = URL(string:"https://127.0.0.1:18748/_matrix/client/v1/auth_metadata")!
        var req = URLRequest(url:u)
        req.timeoutInterval = 10
        URLSession(configuration: .ephemeral).dataTask(with:req) { _, response, error in
          let status = (response as? HTTPURLResponse)?.statusCode ?? (error as NSError?)?.code ?? 0
          DispatchQueue.main.async { result(status) }
        }.resume()
        return
      }
      if call.method == "cancel"''')
    delegate.write_text(swift)
    bridge=main.with_name('bridge.dart')
    bridge.write_text(bridge.read_text().replace('https://matrix-client.matrix.org','https://127.0.0.1:18748'))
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

    await mark('poll');
    final phase=int.parse(await File('${Directory.systemTemp.path}/scenario').readAsString());
    await configure((phase==0||phase==2?'a':'b')*32);
    try{
      if(phase==0){
        final status=await authReturn.invokeMethod<int>('probe');
        await mark('http-$status');
      }
      if(phase<2){
        await browser();
        await mark('authorized');
        if(page!='rooms'||rooms.length!=2)throw StateError('rooms');
      }else{
        await sdk.initialize();
        if(phase==5)throw StateError('revocation');
        final local=await sdk.local();
        rooms=local.first as List;
        offline=local.last as bool;
        if(phase==4&&!offline)throw StateError('offline');
      }
      if(rooms.length!=2)throw StateError('count');
      await mark('rooms');
      final id=rooms.firstWhere((r)=>r['name']=='First')['id'] as String;
      sdk.selected=id;
      if(phase==4){
        final saved=await sdk.cached();
        if(!saved.$1.any((m)=>m.body=='first-synthetic'&&m.sentByMe)||
           !saved.$1.any((m)=>m.body=='second-synthetic'&&!m.sentByMe))throw StateError('cache');
        await mark('cache');
        for(var i=0;i<80;i++){
          if(await File('${Directory.systemTemp.path}/online').exists())break;
          await Future<void>.delayed(const Duration(milliseconds:500));
        }
        if((await sdk.rooms()).length!=2)throw StateError('reconnect');
        await mark('reconnected');
      }
      await sdk.select(id);
      page='chat';
      Future<void> expectText(String value,bool own)async{
        for(var n=0;n<16;n++){
          rows=(await sdk.recent([id])).$1;
          if(rows.any((m)=>!m.isUndecryptable&&m.sentByMe==own&&m.body==value)){
            setState((){});
            await WidgetsBinding.instance.endOfFrame;
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds:600));
        }
        throw StateError('decrypt');
      }
      if(phase==2||phase==3){
        await expectText(phase==2?'first-synthetic':'second-synthetic',false);
        await mark('decrypted');
      }
      if(phase==1||phase==2){
        final body=phase==1?'first-synthetic':'second-synthetic';
        draft.text=body;
        await send();
        if(draft.text.isNotEmpty||error.isNotEmpty)throw StateError('send');
        await expectText(body,true);
        await mark('echo');
      }
      if(phase==3)await expectText('first-synthetic',true);
      await mark('success');
    }on SignInFailure catch(e){
      if(phase==5&&e.stage=='sync-auth'){await mark('revoked');return;}
      await mark('error-'+e.stage);
      rethrow;
    }on StateError catch(e){
      await mark('assertion');
      rethrow;
    }
    return;
"""+anchor))
    sys.exit()
device=sys.argv[1]
app='de.khonager.trace'
def sim(op,*args):
    return sp.check_output(['xcrun','simctl',op,device,*args],timeout=120,stderr=sp.DEVNULL).decode().strip()
tmp=Path(sim('get_app_container',app,'data'))/'tmp'
stages='native configured rust frame ready poll started failed authorized rooms cache reconnected decrypted echo success revoked assertion'.split()
def snapshot():
    return ('markers', ' '.join(k for k in stages if (tmp/('trace-'+k)).exists()))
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
    for _ in range(260):
        if any(tmp.glob('trace-error-*')) or (tmp/'trace-assertion').exists():break
        if marker.exists() and marker.read_text()==value:
            marker.unlink()
            return
        time.sleep(.5)
    print('Synthetic stages',[(k,(tmp/('trace-'+k)).exists()) for k in stages],flush=True)
    for code in ('lab-body','lab-decode','lab-unsupported','lab-timeout','lab-connect','lab-request','lab-response','lab-version','lab-json','lab-policy','lab-url','lab-other','storage','client','discovery','issuer','authorize','registration','exchange','return-session','return-state','return-issuer','save','sync-auth','sync-network','sync-timeout','room-access','send-encrypted','sync-store','sync-process','sync-response','identity','timeout'):
        if (tmp/('trace-error-'+code)).exists():print('Rust stage',code,flush=True)
    raise RuntimeError('Missing '+name+' marker')
import provider as lab
import tempfile,os
os.umask(0o077)
with tempfile.TemporaryDirectory() as work:
    root=Path(work)
    srv=lab.boot(root)
    try:
        lab.seed()
        root=Path(os.environ['TRACE_FIXTURE_DIR'])
        front=lab.serve(root)
        sim('keychain','add-root-cert',str(root/'root.pem'))
        for i in range(6):
            (tmp/'scenario').write_text(str(i))
            lab.offline=(i==4)
            if i==5:lab.mx('logout',{},lab.sessions['bravo'])
            exercise('launch',app)
            if i==4:
                wait('cache','ok')
                lab.offline=False
                (tmp/'online').touch()
            try:wait('revoked' if i==5 else 'success','ok')
            finally:
                if i==0:
                    print('Apple URLSession probe', [n for n in range(-1300,600) if (tmp/('trace-http-'+str(n))).exists()],flush=True)
            print('Phase',i,snapshot(),flush=True)
            sim('terminate',app)
        assert lab.encrypted==2 and len(lab.sessions)==2
        print('Two encrypted events, peer decrypt, echo, offline, reconnect, revocation passed',flush=True)
    finally:
        srv.terminate()
        srv.wait(15)
