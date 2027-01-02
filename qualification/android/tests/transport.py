"""TLS ingress for loopback-only synthetic Synapse. Never log requests or responses."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from http.client import HTTPConnection
import json, ssl, threading, urllib.request


def start(port, tls, password):
    ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(tls/'host.pem', tls/'host.key')
    class Server(ThreadingHTTPServer):
        def get_request(self):
            sock, address=super().get_request()
            sock.settimeout(8)
            try:
                peer=ctx.wrap_socket(sock,server_side=True)
                peer.settimeout(60)
                print('LAB TLS handshake completed',flush=True)
                return peer,address
            except OSError as error:
                reason=getattr(error,'reason','')
                category='certificate' if 'CERT' in reason or 'UNKNOWN_CA' in reason else 'transport'
                print('LAB TLS handshake stopped:',category,flush=True)
                sock.close()
                raise
        def handle_error(self,*args):
            print('LAB TLS handler interrupted',flush=True)
    class Ingress(BaseHTTPRequestHandler):
        def log_message(self,*args): pass
        def forward(self):
            if not self.path.startswith('/_matrix/') or self.headers.get('Transfer-Encoding'):
                self.send_error(400)
                return
            size=int(self.headers.get('Content-Length','0'))
            if not 0<=size<=4*1024*1024:
                self.send_error(413)
                return
            data=self.rfile.read(size)
            path=self.path.partition('?')[0]
            from pathlib import Path
            if path.endswith('/messages') and Path('/tmp/hold-denial').exists():
                import time
                Path('/tmp/denial-start').touch()
                for _ in range(300):
                    if not Path('/tmp/hold-denial').exists():break
                    time.sleep(.1)
                body=json.dumps({'errcode':'M_FORBIDDEN','error':'fixture'}).encode()
                self.send_response(403)
                self.send_header('Content-Type','application/json')
                self.send_header('Content-Length',str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                Path('/tmp/denial-finished').touch()
                return
            expired=Path('/tmp/lab-expired')
            outage=Path('/tmp/lab-refresh-down')
            if expired.exists() and (path.endswith('/whoami') or (path.endswith('/refresh') and outage.exists())):
                refresh=path.endswith('/refresh')
                if refresh:
                    Path('/tmp/lab-refresh-observed').touch()
                body=json.dumps({'errcode':'M_UNKNOWN' if refresh else 'M_UNKNOWN_TOKEN','error':'fixture'}).encode()
                self.send_response(503 if refresh else 401)
                self.send_header('Content-Type','application/json')
                self.send_header('Content-Length',str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            if path.endswith('/sync'):
                from pathlib import Path
                import time
                if Path('/tmp/lab-sync-stall').exists():
                    pending=Path('/tmp/lab-sync-waiting')
                    pending.touch()
                    for _ in range(100):
                        if not Path('/tmp/lab-sync-stall').exists():break
                        time.sleep(.25)
                    pending.unlink(missing_ok=True)
            if path.endswith('/whoami'):
                from pathlib import Path
                if Path('/tmp/lab-mismatch').exists():
                    body=json.dumps({'user_id':'@bravo:localhost','device_id':'OTHER'}).encode()
                    self.send_response(200)
                    self.send_header('Content-Type','application/json')
                    self.send_header('Content-Length',str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                    return
                if Path('/tmp/lab-timeout').exists():
                    import time
                    time.sleep(9)
            stage='login' if path.endswith('/login') else 'versions' if path.endswith('/versions') else 'sync' if path.endswith('/sync') else 'matrix'
            if stage=='login' and self.command=='POST':
                obj=json.loads(data)
                obj['refresh_token']=True
                data=json.dumps(obj).encode()
                self.headers.replace_header('Content-Length',str(len(data)))
                print('LAB login input user_matches=%s password_matches=%s'%(obj.get('identifier',{}).get('user')=='alpha',obj.get('password')==password),flush=True)
            conn=HTTPConnection('127.0.0.1',port,timeout=45)
            try:
                conn.request(self.command,self.path,body=data,headers=dict(self.headers))
                response=conn.getresponse()
                body=response.read(4*1024*1024+1)
                assert len(body)<=4*1024*1024
                if stage=='login' and self.command=='POST' and response.status==200:
                    assert json.loads(body).get('refresh_token')
                if path.endswith('/refresh') and response.status==200:
                    expired.unlink(missing_ok=True)
                    print('LAB Android Synapse refresh succeeded',flush=True)
                if stage!='matrix' or response.status>=400:
                    print('LAB HTTP',stage,response.status,flush=True)
                self.send_response(response.status)
                for name,value in response.getheaders():
                    if name.lower() not in ('transfer-encoding','connection','content-length'):
                        self.send_header(name,value)
                self.send_header('Content-Length',str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            finally:
                conn.close()
        do_GET=do_POST=do_PUT=do_DELETE=forward

    server=Server(('127.0.0.1',18443),Ingress)
    threading.Thread(target=server.serve_forever,daemon=True).start()
    ca=ssl.create_default_context(cafile=str(tls/'lab_ca.pem'))
    ca.verify_flags |= ssl.VERIFY_X509_STRICT
    with urllib.request.urlopen('https://localhost:18443/_matrix/client/versions',context=ca,timeout=8) as r:
        assert r.status==200 and json.load(r)['versions']
    print('LAB local TLS and Synapse ready, awaiting Android',flush=True)
    return server
