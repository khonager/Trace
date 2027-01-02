"""Disposable loopback OAuth fixture. Only Synapse issues Matrix credentials."""
import base64,datetime,hashlib,http.client,ipaddress,json,os,secrets,ssl,subprocess,sys,tempfile,time
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from urllib.parse import parse_qs,urlsplit,urlencode
from cryptography import x509
from cryptography.hazmat.primitives import hashes,serialization
from cryptography.hazmat.primitives.asymmetric import rsa

origin='https://127.0.0.1:18748'
callback='com.github.khonager.trace:/login'
users=('alpha','bravo')
codes={}
sessions={}
clients=set()
encrypted=0
offline=False
def cert(root):
    now=datetime.datetime.now(datetime.timezone.utc)
    for ca in [True,False]:
        key=rsa.generate_private_key(65537,2048)
        name=x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME,'Trace disposable CA' if ca else 'localhost')])
        if ca: issuer,signer=name,key
        b=(x509.CertificateBuilder().subject_name(name).issuer_name(issuer)
           .serial_number(x509.random_serial_number()).public_key(key.public_key())
           .not_valid_before(now-datetime.timedelta(hours=1)).not_valid_after(now+datetime.timedelta(days=1))
           .add_extension(x509.BasicConstraints(ca=ca,path_length=None),critical=True)
           .add_extension(x509.SubjectKeyIdentifier.from_public_key(key.public_key()),False)
           .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(signer.public_key()),False)
           .add_extension(x509.KeyUsage(True,False,not ca,False,False,ca,ca,False,False),True))
        if not ca:
            b=b.add_extension(x509.SubjectAlternativeName([x509.DNSName('localhost'),x509.IPAddress(ipaddress.ip_address('127.0.0.1'))]),False).add_extension(x509.ExtendedKeyUsage([x509.oid.ExtendedKeyUsageOID.SERVER_AUTH]),False)
            (root/'key').write_bytes(key.private_bytes(serialization.Encoding.PEM,serialization.PrivateFormat.PKCS8,serialization.NoEncryption()))
        (root/('root.pem' if ca else 'leaf.pem')).write_bytes(b.sign(signer,hashes.SHA256()).public_bytes(serialization.Encoding.PEM))

def mx(path,payload,token=None):
    h=http.client.HTTPConnection('127.0.0.1',18749,timeout=15)
    headers={'Content-Type':'application/json'}
    if token:headers['Authorization']='Bearer '+token
    h.request('POST','/_matrix/client/v3/'+path,json.dumps(payload),headers)
    r=h.getresponse()
    assert r.status==200,r.status
    return json.loads(r.read())
def boot(root):
    global password
    password=secrets.token_urlsafe(32)
    (root/'homeserver.yaml').write_text(f"""server_name: localhost
report_stats: false
listeners:
 - port: 18749
   type: http
   bind_addresses: ['127.0.0.1']
   resources:
    - names: [client]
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
    server=subprocess.Popen([sys.executable,'-m','synapse.app.homeserver','-c','homeserver.yaml'],cwd=root,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    for i in range(240):
        try:
            c=http.client.HTTPConnection('127.0.0.1',18749,timeout=1)
            c.request('GET','/_matrix/client/versions')
            if c.getresponse().status==200:break
        except OSError:pass
        if server.poll()!=None:raise RuntimeError('Synapse startup')
        time.sleep(.25)
    else:raise TimeoutError('Synapse')
    return server
def seed():
    a,b=[mx('register',dict(username=u,password=password,auth={'type':'m.login.dummy'}))['access_token'] for u in users]
    for name in ['First','Second']:
        rid=mx('createRoom',dict(name=name,invite=['@bravo:localhost'],initial_state=[dict(type='m.room.encryption',state_key='',content={'algorithm':'m.megolm.v1.aes-sha2'})]),a)['room_id']
        mx('join/'+rid,{},b)
    for t in (a,b):mx('logout',{},t)
    print('Two private encrypted Synapse rooms ready',flush=True)

class Provider(BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(self,*args):pass
    def reply(self,status,data):
        payload=data if isinstance(data,bytes) else json.dumps(data).encode()
        self.send_response(status)
        self.send_header('Content-Length',str(len(payload)))
        self.send_header('Content-Type','application/json')
        self.end_headers()
        self.wfile.write(payload)
    def handle_api(self):
        global encrypted
        if offline:return self.reply(503,{'errcode':'M_UNAVAILABLE'})
        url=urlsplit(self.path)
        path=url.path
        body=self.rfile.read(int(self.headers.get('Content-Length',0)))
        if path.endswith('/auth_metadata'):
            print('Route', 'unstable' if '/unstable/' in path else 'stable',flush=True)
            print('Discovery',flush=True)
            return self.reply(200,dict(issuer=origin+'/',authorization_endpoint=origin+'/authorize',registration_endpoint=origin+'/register',token_endpoint=origin+'/token',revocation_endpoint=origin+'/revoke',response_types_supported=['code'],grant_types_supported=['authorization_code','refresh_token'],token_endpoint_auth_methods_supported=['none'],code_challenge_methods_supported=['S256']))
        if path=='/register':
            meta=json.loads(body)
            assert meta['redirect_uris']==[callback] and meta['token_endpoint_auth_method']=='none'
            client=secrets.token_hex(12)
            clients.add(client)
            print('Native client registered',flush=True)
            return self.reply(201,dict(meta,client_id=client))
        if path=='/authorize':
            q=parse_qs(url.query)
            assert q['client_id'][0] in clients and q['redirect_uri']==[callback] and q['code_challenge_method']==['S256'] and q['response_type']==['code']
            assert len(q['state'])==1 and len(q['code_challenge'][0])==43
            code=secrets.token_urlsafe(24)
            codes[code]=q
            print('Browser authorize with S256',flush=True)
            self.send_response(302)
            self.send_header('Content-Length','0')
            self.send_header('Location',callback+'?'+urlencode(dict(code=code,state=q['state'][0],iss=origin+'/'))+'#')
            self.end_headers()
            return
        if path=='/token':
            form=parse_qs(body.decode())
            q=codes.pop(form.get('code',[''])[0],None)
            if not q:return self.reply(400,dict(error='invalid_grant'))
            challenge=base64.urlsafe_b64encode(hashlib.sha256(form['code_verifier'][0].encode()).digest()).decode().rstrip('=')
            if not (form.get('grant_type')==['authorization_code'] and form.get('redirect_uri')==[callback] and form.get('client_id')==q['client_id'] and secrets.compare_digest(challenge,q['code_challenge'][0])):
                return self.reply(400,dict(error='invalid_grant'))
            user=users[len(sessions)]
            device=next(x.split(':')[-1] for x in q['scope'][0].split() if ':device:' in x)
            login=mx('login',dict(type='m.login.password',identifier=dict(type='m.id.user',user=user),password=password,device_id=device))
            sessions[user]=login['access_token']
            print('Single-use PKCE exchange accepted by fixture, Synapse session created',flush=True)
            return self.reply(200,dict(access_token=login['access_token'],token_type='Bearer',expires_in=3600))
        if not path.startswith('/_matrix/'):return self.reply(404,{})
        if '/send/' in path:
            assert '/send/m.room.encrypted/' in path and 'ciphertext' in json.loads(body)
            encrypted+=1
        c=http.client.HTTPConnection('127.0.0.1',18749,timeout=50)
        headers={k:v for k,v in self.headers.items() if k.lower() in ('authorization','content-type')}
        c.request(self.command,self.path,body,headers)
        r=c.getresponse()
        data=r.read()
        if path=='/_matrix/client/versions' and r.status==200:
            info=json.loads(data)
            info.setdefault('unstable_features',{})['org.matrix.msc2965']=True
            print('Matrix versions reached',flush=True)
            return self.reply(200,info)
        if r.status>=400:print('Local Synapse HTTP',r.status,flush=True)
        self.reply(r.status,data)
    do_GET=do_POST=do_PUT=do_DELETE=handle_api
class Server(ThreadingHTTPServer):
    def get_request(self):
        try:return super().get_request()
        except ssl.SSLError:
            print('Fixture TLS handshake failed',flush=True)
            raise
    def handle_error(self,*args):print('Fixture HTTP handler failed',sys.exc_info()[0].__name__,flush=True)
def serve(root):
    if not (root/'root.pem').exists():cert(root)
    server=Server(('127.0.0.1',18748),Provider)
    tls=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(root/'leaf.pem',root/'key')
    server.socket=tls.wrap_socket(server.socket,server_side=True)
    Thread(target=server.serve_forever,daemon=True).start()
    return server
if __name__=='__main__':
    with tempfile.TemporaryDirectory() as tmp:
        root=Path(tmp)
        srv=boot(root)
        try:
            seed()
            front=serve(root)
            def request(method,path,data=None):
                c=http.client.HTTPSConnection('127.0.0.1',18748,context=ssl.create_default_context(cafile=str(root/'root.pem')))
                c.request(method,path,data)
                return c.getresponse()
            assert request('GET','/_matrix/client/v3/auth_metadata').status==200
            assert request('GET','/_matrix/client/unstable/org.matrix.msc2965/auth_metadata').status==200
            assert json.loads(request('GET','/_matrix/client/versions').read())['unstable_features']['org.matrix.msc2965']
            cid=json.loads(request('POST','/register',json.dumps(dict(redirect_uris=[callback],token_endpoint_auth_method='none'))).read())['client_id']
            verifier=secrets.token_urlsafe(36)
            for correct in [False,True]:
                q=dict(client_id=cid,response_type='code',scope='urn:matrix:client:device:TRACE',redirect_uri=callback,state=secrets.token_urlsafe(),code_challenge_method='S256',code_challenge=base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip('='))
                resp=request('GET','/authorize?'+urlencode(q))
                params=parse_qs(urlsplit(resp.getheader('Location')).query)
                assert params['state']==[q['state']] and params['iss']==[origin+'/']
                form=urlencode(dict(grant_type='authorization_code',code=params['code'][0],client_id=cid,redirect_uri=callback,code_verifier=verifier if correct else 'incorrect'))
                assert request('POST','/token',form).status==(200 if correct else 400)
                assert request('POST','/token',form).status==400
            print('TLS, discovery, registration, issuer, state, PKCE mismatch, exchange, replay passed')
        finally:srv.terminate();srv.wait(15)
