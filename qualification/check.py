import subprocess as sp,time,re,xml.etree.ElementTree as ET
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread
def adb(*args):
 return sp.check_output(['adb',*args],stderr=sp.DEVNULL,timeout=45)
adb('install','build/app/outputs/flutter-apk/app-release.apk')
# Resolve synthetic callback intents only; never inject authorization tokens.
def resolves(uri):
 return b'chat.trace.client/' in adb('shell','cmd','package','resolve-activity','--brief','-a','android.intent.action.VIEW','-c','android.intent.category.BROWSABLE','-d',uri)
assert resolves('com.github.khonager.trace:/login?code=synthetic'), 'Expected callback is not routed to Trace'
for bad in ['com.github.khonager.trace:/other?code=synthetic','com.github.khonager.trace://login?code=synthetic','trace://login?code=synthetic']:
 assert not resolves(bad), 'Unexpected callback route accepted'
print('Android callback resolution passed')
adb('shell','am','start','-n','chat.trace.client/.MainActivity')
tapped=False
for _ in range(32):
 time.sleep(2)
 try:
  adb('shell','uiautomator','dump','/sdcard/ui.xml')
  nodes=list(ET.fromstring(adb('exec-out','cat','/sdcard/ui.xml')).iter('node'))
 except Exception: continue
 if tapped and any(n.get('package') in ['com.android.chrome','com.android.browser','org.chromium.chrome'] for n in nodes):
  browser_pkg=next(n.get('package') for n in nodes if n.get('package') in ['com.android.chrome','com.android.browser','org.chromium.chrome'])
  print('External browser reached:',browser_pkg)
  original_pid=adb('shell','pidof','chat.trace.client').strip()
  break
 for n in nodes:
  label=n.get('content-desc','')+' '+n.get('text','')
  if not tapped and 'Continue to Matrix.org' in label:
   x,y,X,Y=map(int,re.findall('[0-9]+',n.get('bounds')))
   adb('shell','input','tap',str((x+X)//2),str((y+Y)//2))
   print('Hosted login tapped')
   tapped=True
   break
  if tapped:
   for error in ['Local session','Cannot open encrypted','Matrix.org discovery','Matrix.org server identity','Matrix.org app registration','Browser authorization','Secure storage unavailable','Could not start native','Could not open Android','Native client failed','Server timed out','Native session unavailable','Browser return failed']:
    if error in label:raise SystemExit('Stage: '+error)
else:raise SystemExit('No confirmed browser handoff. Tapped='+str(tapped))

# Return to the *warm* Activity with a deliberately invalid, synthetic callback.
# This must reach Dart/native validation, reject the state/code, and unblock UI.
# No real account, access token, valid authorization code, or password is used.
class ReturnPage(BaseHTTPRequestHandler):
 requests=0
 loaded=False
 def do_GET(self):
  ReturnPage.requests+=1
  if self.path.startswith('/?probe='):ReturnPage.loaded=True
  body=b'<html><head><title>Synthetic Trace Callback</title></head><body><a style="font-size:36px;display:flex;position:fixed;inset:0;align-items:center;justify-content:center" href="com.github.khonager.trace:/login?code=synthetic&amp;state=wrong#">Return to Trace</a></body></html>'
  self.send_response(200);self.send_header('Content-Type','text/html');self.send_header('Cache-Control','no-store');self.end_headers();self.wfile.write(body)
 def log_message(self,*args):pass
server=ThreadingHTTPServer(('127.0.0.1',0),ReturnPage)
Thread(target=server.serve_forever,daemon=True).start()
# Real browser click from another task, not adb firing the callback directly.
adb('shell','input','keyevent','KEYCODE_HOME')
adb('reverse', 'tcp:18888', f'tcp:{server.server_port}')
def open_return():
 adb('shell','am','start','-W','-a','android.intent.action.VIEW','-d','http://127.0.0.1:18888/?probe=warm','-p',browser_pkg)
open_return()
# Only dismiss the synthetic emulator browser's optional first-run screens;
# never approve an account, sync, password, or other real authorization.
skipped=set()
reopens=0
for _ in range(24):
 time.sleep(2)
 try:
  adb('shell','uiautomator','dump','/sdcard/ui.xml')
  nodes=list(ET.fromstring(adb('exec-out','cat','/sdcard/ui.xml')).iter('node'))
 except Exception:continue
 if not ReturnPage.loaded and reopens<2 and any(n.get('package')=='com.google.android.apps.nexuslauncher' for n in nodes) and not any(n.get('package')==browser_pkg for n in nodes):
  reopens+=1
  print('Launcher remained foreground. Reopening only local Chrome fixture.')
  open_return()
  continue
 link=next((n for n in nodes if 'Return to Trace' in n.get('text','')+' '+n.get('content-desc','')),None)
 if link is not None:
  x,y,X,Y=map(int,re.findall('[0-9]+',link.get('bounds')))
  adb('shell','input','tap',str((x+X)//2),str((y+Y)//2))
  print('Actual cross-task browser return link tapped; local requests:',ReturnPage.requests)
  assert ReturnPage.requests>0
  break
 labels=' '.join(n.get('text','')+' '+n.get('content-desc','') for n in nodes)
 # Some Chrome builds omit web content in the accessibility tree. The fixture
 # fills the whole page with its only link; require loopback address and GET.
 if ReturnPage.loaded and ('127.0.0.1:18888' in labels or 'Synthetic Trace Callback' in labels) and any(n.get('package')==browser_pkg for n in nodes) and not any(x in labels for x in ['Welcome to Chrome','Choose an app','Open with','Privacy','Use without an account']):
  size=adb('shell','wm','size').decode().strip().splitlines()[-1]
  w,h=map(int,re.search(r'(\d+)x(\d+)',size).groups())
  adb('shell','input','tap',str(w//2),str(h//2))
  print('Actual local page linked via verified browser viewport')
  break
 for n in nodes:
  label=(n.get('text','') or n.get('content-desc','')).strip()
  if label in ['Use without an account','Continue without an account','No thanks','Not now'] and label not in skipped:
   skipped.add(label)
   x,y,X,Y=map(int,re.findall('[0-9]+',n.get('bounds')))
   adb('shell','input','tap',str((x+X)//2),str((y+Y)//2))
   time.sleep(2);open_return()
   break
else:
 # Report only fixed diagnostic flags; never print authorization URLs or state.
 labels=' '.join(n.get('text','')+' '+n.get('content-desc','') for n in nodes)
 print('Local server requests:',ReturnPage.requests,'browser packages:',sorted(set(n.get('package','') for n in nodes)))
 print('Browser diagnostic flags:',[x for x in ['ERR_CONNECTION_REFUSED','This site can’t be reached','This site can\'t be reached','Welcome to Chrome','Choose an app','Open with','Privacy','Use without an account','Continue without an account','Return to Trace'] if x in labels])
 raise SystemExit('Synthetic return page did not render')
server.shutdown()
adb('reverse','--remove','tcp:18888')
for _ in range(24):
 time.sleep(2)
 try:
  adb('shell','uiautomator','dump','/sdcard/ui.xml')
  nodes=list(ET.fromstring(adb('exec-out','cat','/sdcard/ui.xml')).iter('node'))
 except Exception:continue
 labels=' '.join(n.get('content-desc','')+' '+n.get('text','') for n in nodes)
 if 'Browser return belongs to no matching sign-in' in labels and 'Continue to Matrix.org' in labels and 'Waiting for you' not in labels:
  assert original_pid and original_pid==adb('shell','pidof','chat.trace.client').strip(), 'Trace process was replaced'
  print('Real browser link delivered; invalid synthetic callback safely rejected; retry visible')
  break
 if ('Trace' in labels and ('Open' in labels or 'Launch' in labels)):
  button=next((n for n in nodes if n.get('text','').strip() in ['Open','Open app','Launch','Continue']),None)
  if button is not None:
   x,y,X,Y=map(int,re.findall('[0-9]+',button.get('bounds')))
   adb('shell','input','tap',str((x+X)//2),str((y+Y)//2))
else:raise SystemExit('Real browser callback did not reach validated retry state')

# Resuming the same activity must not consume the old callback again.
adb('shell','input','keyevent','KEYCODE_HOME')
adb('shell','am','start','-W','-n','chat.trace.client/.MainActivity')
time.sleep(2)
def trace_login_visible():
 adb('shell','uiautomator','dump','/sdcard/ui.xml')
 nodes=ET.fromstring(adb('exec-out','cat','/sdcard/ui.xml')).iter('node')
 labels=' '.join(n.get('content-desc','')+' '+n.get('text','') for n in nodes if n.get('package')=='chat.trace.client')
 return 'Continue to Matrix.org' in labels and 'Waiting for you' not in labels
assert trace_login_visible()
print('Warm resume returned to idle sign-in')
# Supplemental cold-start check. A dead process has no PKCE verifier.
adb('shell','am','force-stop','chat.trace.client')
adb('shell','am','start','-W','-a','android.intent.action.VIEW','-d','com.github.khonager.trace:/login?code=synthetic','-p','chat.trace.client')
for _ in range(8):
 time.sleep(2)
 if trace_login_visible():break
else:raise SystemExit('Unexpected cold callback sign-in state')
print('Cold orphaned return left sign-in available')

def locate(text,click=False):
 for _ in range(12):
  time.sleep(.7)
  adb('shell','uiautomator','dump','/sdcard/ui.xml')
  for n in ET.fromstring(adb('exec-out','cat','/sdcard/ui.xml')).iter('node'):
   if n.get('package')=='chat.trace.client' and text in n.get('text','')+' '+n.get('content-desc',''):
    if click:
     x,y,X,Y=map(int,re.findall('[0-9]+',n.get('bounds')))
     adb('shell','input','tap',str((x+X)//2),str((y+Y)//2))
    return
 raise RuntimeError('Missing synthetic control '+text)
def capture(name):
 open('qa-'+name+'.png','wb').write(adb('exec-out','screencap','-p'))
locate('Open fixture',True)
locate('Weekend plans')
capture('chats')
locate('Morgan',True)
for label in ['See you at the station','Yes, by the clock','Message key unavailable','Photo','Audio']:
 locate(label)
capture('conversation')
adb('shell','input','keyevent','KEYCODE_BACK')
locate('Weekend plans',True)
locate('Unlock encrypted history')
capture('locked')
adb('shell','input','keyevent','KEYCODE_BACK')
locate('Morgan',True)
locate('See you soon')
print('Synthetic Android chats, text, locked, image/audio placeholders, back and reopen passed')
