"""Loopback-only one-shot missing session response for the synthetic homeserver."""
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from threading import Thread, Lock
import time


def delay_once(port):
    attempts = {}
    lock = Lock()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def forward(self):
            url = self.path.split('?',1)[0]
            if self.command=='GET' and '/room_keys/keys/' in url and url.split('/room_keys/keys/')[1].count('/')==1:
                with lock:
                    history = attempts.setdefault(url, [])
                    history.append(time.monotonic())
                    if len(history)==1:
                        payload=b'{"errcode":"M_NOT_FOUND","error":"not available yet"}'
                        self.send_response(404)
                        self.send_header('Content-Type','application/json')
                        self.send_header('Content-Length',str(len(payload)))
                        self.end_headers()
                        self.wfile.write(payload)
                        return
            conn=HTTPConnection('127.0.0.1',port,timeout=45)
            try:
                data=self.rfile.read(int(self.headers.get('Content-Length',0)))
                conn.request(self.command,self.path,body=data,headers=dict(self.headers))
                response=conn.getresponse()
                body=response.read()
                self.send_response(response.status)
                for k,v in response.getheaders():
                    if k.lower() not in ('transfer-encoding','connection','content-length'):
                        self.send_header(k,v)
                self.send_header('Content-Length',str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            except (BrokenPipeError,ConnectionResetError):
                pass
            finally:
                conn.close()
        do_GET=do_POST=do_PUT=do_DELETE=forward

    server=ThreadingHTTPServer(('127.0.0.1',0),Handler)
    Thread(target=server.serve_forever,daemon=True).start()

    def check():
        server.shutdown()
        server.server_close()
        assert len(attempts)>=2 and all(2<=len(h)<=3 and h[1]-h[0]>=1.8 for h in attempts.values())
        print('LAB temporary missing sessions recovered within retry budget:',len(attempts))
    return server.server_port,check
