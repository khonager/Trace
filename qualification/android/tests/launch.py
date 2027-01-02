"""Disposable Synapse only, no account input, no data retained."""
import hashlib, json, os, pathlib, resource, secrets, shutil, socket, struct
import subprocess as sp, sys, tempfile, time, urllib.request as http, zlib

base = pathlib.Path(__file__).resolve().parents[1]
os.umask(0o077)
resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
assert shutil.which('ffmpeg') and shutil.which('cargo')
os.environ.update(NO_PROXY='localhost,127.0.0.1', no_proxy='localhost,127.0.0.1',
                  RUST_LOG='off', RUST_BACKTRACE='0')
sp.run(['cargo','test','--locked','--test','history','--no-run'],cwd=base,check=True)
with tempfile.TemporaryDirectory(prefix='trace-history-') as tmp:
    root=pathlib.Path(tmp)
    with socket.socket() as sock:
        sock.bind(('127.0.0.1',0))
        port=sock.getsockname()[1]
    origin=f'http://127.0.0.1:{port}'
    password=secrets.token_hex(24)
    (root/'homeserver.yaml').write_text(f"""server_name: localhost
report_stats: false
listeners:
 - port: {port}
   type: http
   bind_addresses: ['127.0.0.1']
   resources:
    - names: [client, media]
database:
 name: sqlite3
 args:
  database: local.db
enable_registration: true
enable_registration_without_verification: true
federation_domain_whitelist: []
url_preview_enabled: false
rc_login:
 account: {{per_second: 10, burst_count: 30}}
rc_message: {{per_second: 20, burst_count: 40}}
media_store_path: media
signing_key_path: localhost.signing.key
macaroon_secret_key: {secrets.token_urlsafe(40)}
""")
    def chunk(kind,data):
        return struct.pack('>I',len(data))+kind+data+struct.pack('>I',zlib.crc32(kind+data))
    # Deterministic color values, no gallery or third-party media.
    large = os.environ.get("TRACE_LAB_LARGE") == "1"
    side = 800 if large else 96
    pixels=b''.join(b'\0'+hashlib.shake_256(i.to_bytes(2,'little') if large else bytes([i])).digest(3*side) for i in range(side))
    (root/'fixture.png').write_bytes(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',side,side,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(pixels))+chunk(b'IEND',b''))
    for name,primary in [('sun',(255,81,24)),('sea',(13,191,161))]:
        def pixel(x,y):
            return bytes((255,255,255) if ((x-48)**2+(y-48)**2<18**2 if name=='sun' else abs(y-48-9*((x//12)%2))<6) else primary)
        rows=b''.join(b'\0'+b''.join(pixel(x,y) for x in range(96)) for y in range(96))
        (root/(name+'.png')).write_bytes(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',96,96,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(rows))+chunk(b'IEND',b''))
    sp.run(['ffmpeg','-loglevel','error','-f','lavfi','-i','anoisesrc=r=48000:seed=123:amplitude=0.02' if large else 'anullsrc=r=48000:cl=mono','-t','15' if large else '0.25','-c:a','libopus','-fflags','+bitexact','fixture.ogg'],cwd=root,check=True)
    for file in ['fixture.png','fixture.ogg']:
        data=(root/file).read_bytes()
        print(file,len(data),hashlib.sha256(data).hexdigest(),flush=True)
    mobile = os.environ.get('TRACE_LAB_EMULATOR') == '1'
    if mobile:
        tls = pathlib.Path(os.environ['RUNNER_TEMP'])
    server=sp.Popen([sys.executable,'-m','synapse.app.homeserver','-c','homeserver.yaml'],cwd=root,stdout=sp.DEVNULL,stderr=sp.DEVNULL)
    try:
        for _ in range(150):
            try:
                http.urlopen(origin+'/_matrix/client/versions',timeout=1).close()
                break
            except OSError:
                if server.poll() is not None: raise RuntimeError('localhost startup failed')
                time.sleep(.2)
        else: raise TimeoutError('server readiness')
        for username in ('alpha','bravo'):
            data=json.dumps(dict(username=username,password=password,auth={'type':'m.login.dummy'},inhibit_login=True)).encode()
            with http.urlopen(http.Request(origin+'/_matrix/client/v3/register',data,{'Content-Type':'application/json'}),timeout=15) as response:
                assert 'access_token' not in json.load(response)
        if os.environ.get("TRACE_LAB_DELAY")=="1":
            assert not mobile
            from delay import delay_once
            port,check=delay_once(port)
        env=dict(os.environ,TRACE_LAB_PORT=str(port),TRACE_LAB_PASS=password,TRACE_LAB_DIR=tmp)
        if mobile:
            from concurrent.futures import ThreadPoolExecutor
            from phone import exercise
            from transport import start
            ingress=start(port,tls,password)
            def guest():
                for _ in range(80):
                    if (root/'ready').exists():return exercise(password,root)
                    time.sleep(1)
                raise RuntimeError("peer not ready")
            pool=ThreadPoolExecutor(max_workers=1)
            future=pool.submit(guest)
        result=sp.run(['cargo','test','--locked','--test','history','--','--ignored','--nocapture','--exact','local_history'],env=env,cwd=base,timeout=210,stdout=sp.PIPE,stderr=sp.STDOUT,text=True)
        for line in result.stdout.splitlines():
            if line.startswith(('LAB ','test result:')):print(line)
        if result.returncode:
            import re
            print("LAB failure lines",re.findall(r'panicked at tests/history.rs:(\d+)',result.stdout))
            for tag in ['stack overflow','overflowed its stack','panicked at','fatal runtime error','SIGABRT','SIGSEGV','M_FORBIDDEN','M_NOT_FOUND','M_LIMIT_EXCEEDED','M_UNRECOGNIZED','membership not synchronized','Connection refused','Timeout','M_UNKNOWN_TOKEN']:
                if tag in result.stdout:print('LAB category',tag)
            if mobile and future.done() and future.exception():
                raise future.exception()
            sys.exit(result.returncode)
        if os.environ.get("TRACE_LAB_DELAY")=="1":
            check()
        if mobile:
            try:
                future.result(timeout=480)
                # Revoke only alpha in this temporary loopback Synapse after the Android restart.
                from http.client import HTTPConnection
                from phone import revoked
                local=HTTPConnection('127.0.0.1',port,timeout=10)
                local.request('POST','/_matrix/client/v3/login',json.dumps({'type':'m.login.password','identifier':{'type':'m.id.user','user':'alpha'},'password':password}),{'Content-Type':'application/json'})
                reply=local.getresponse()
                assert reply.status==200
                synthetic=json.load(reply)
                assert synthetic['user_id']=='@alpha:localhost'
                local.request('POST','/_matrix/client/v3/logout/all','{}',{'Content-Type':'application/json','Authorization':'Bearer '+synthetic['access_token']})
                assert local.getresponse().status==200
                local.close()
                del synthetic
                print('LAB temporary Synapse revoked synthetic account sessions',flush=True)
                job=pool.submit(revoked,password)
                peer=sp.run(['cargo','test','--locked','--test','history','--','--ignored','--exact','local_history'],env=dict(env,TRACE_REAUTH_PEER='1'),cwd=base,timeout=230,stdout=sp.DEVNULL,stderr=sp.DEVNULL)
                job.result(timeout=280)
                assert peer.returncode==0
            finally:
                ingress.shutdown()
                ingress.server_close()
    finally:
        server.terminate()
        server.wait(timeout=12)
