"""Local simulator only. The test browser requests our fixture, simctl confirms the URL."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread
from pathlib import Path
import re
import subprocess
import sys
import time
from urllib.parse import parse_qs, urlsplit

device, container = sys.argv[1:]
tmp = Path(container) / 'tmp'
mode, result = tmp / 'fixture-mode', tmp / 'fixture-result'


class Provider(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        url = urlsplit(self.path)
        target = parse_qs(url.query).get('redirectUrl', [''])[0]
        if (url.path == '/_matrix/client/v3/login/sso/redirect'
                and re.fullmatch(r'trace://login\?state=[a-zA-Z0-9_-]{43}', target)):
            self.server.target = target
        self.send_response(200)
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(b'Synthetic Matrix sign-in')


def sim(action, argument='de.khonager.trace'):
    print(f'Simulator {action}', flush=True)
    try:
        status = subprocess.run(['xcrun', 'simctl', action, device, argument],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                timeout=90).returncode
    except subprocess.TimeoutExpired:
        sys.exit(f'Simulator {action} timed out')
    if status:
        sys.exit(f'Simulator {action} failed')


with ThreadingHTTPServer(('127.0.0.1', 18748), Provider) as provider:
    Thread(target=provider.serve_forever, daemon=True).start()
    for launch in ('warm', 'cold'):
        provider.target = None
        for marker in tmp.glob('fixture-*'):
            marker.unlink(missing_ok=True)
        mode.write_text('start')
        sim('launch')
        deadline = time.monotonic() + 75
        while (not provider.target or not (tmp / 'fixture-idle').exists()) and time.monotonic() < deadline:
            time.sleep(1)
        if not provider.target:
            sys.exit('Browser did not reach local SSO fixture')
        print(f'{launch} local browser request, Keychain present={(tmp / "fixture-keychain").exists()}', flush=True)
        if not (tmp / 'fixture-idle').exists() or not (tmp / 'fixture-keychain').exists():
            sys.exit('SSO state was not ready')
        mode.write_text('resume')
        if launch == 'cold':
            sim('terminate')
        callback = provider.target + '&loginToken=sim-fixture'
        sim('openurl', callback)
        for _ in range(90):
            if result.exists():
                break
            time.sleep(1)
        if not result.exists():
            for name in ('scene', 'dart', 'shape', 'error', 'idle'):
                print(f'Callback {name}={(tmp / ("fixture-" + name)).exists()}', flush=True)
            sys.exit(f'Missing {launch} callback')
        if launch == 'warm':
            sim('openurl', callback)
        else:
            sim('openurl', 'trace://login?state=wrong&loginToken=invalid')
        time.sleep(3)
        if result.read_text() != 'accepted\n':
            sys.exit('Unexpected Matrix exchange or replay')
        sim('terminate')
        print(f'Verified {launch} native callback and single exchange', flush=True)
