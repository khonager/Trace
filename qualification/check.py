import subprocess as sp,time,re,xml.etree.ElementTree as ET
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
  print('External browser reached')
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
