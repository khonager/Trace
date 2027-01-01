"""Drive only the disposable Android guest. Never print UI trees or field contents."""
import re
import subprocess as sp
import time
from xml.etree import ElementTree as ET

app = 'chat.trace.client'


def shell(*args, body=None):
    return sp.check_output(['adb', 'shell', *args], input=body,
                           stderr=sp.DEVNULL, timeout=40)


def start():
    shell('am', 'start', '-W', '-n', app + '/.MainActivity')


def find(label=None, index=None, timeout=55):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        time.sleep(.6)
        try:
            shell('uiautomator', 'dump', '/data/local/tmp/lab.xml')
            data = shell('cat','/data/local/tmp/lab.xml')
            tree = ET.fromstring(data[data.index(b'<?xml'):data.index(b'</hierarchy>')+12])
        except (ValueError, ET.ParseError, sp.SubprocessError):
            continue
        nodes = [n for n in tree.iter('node') if n.get('package') == app]
        if label in ('Verify device','Retry unlock','Recovery incomplete. Check your recovery key and connection.'):
            assert not any(v in ('outbound','inbound') for n in nodes for k in ('content-desc','text') for v in n.get(k,'').splitlines())
        fields = [n for n in nodes if n.get('class') == 'android.widget.EditText']
        if index is not None:
            if len(fields) > index:
                return fields[index]
            continue
        for n in nodes:
            if any(label == n.get(k, '') or label in n.get(k, '').splitlines()
                   for k in ['text', 'content-desc']):
                return n
        for error in ['Could not start native sign-in', 'Cannot open encrypted store',
                      'Secure storage unavailable', 'Password sign-in failed',
                      'Recovery incomplete', 'No encrypted backup', 'Could not check']:
            if any(error in n.get('content-desc', '') for n in nodes) and label != 'Recovery incomplete. Check your recovery key and connection.':
                raise RuntimeError(error)
    raise RuntimeError('No matching synthetic control: ' + str(label or index))


def tap(node):
    x,y,X,Y = map(int,re.findall(r'\d+',node.get('bounds')))
    shell('input','tap',str((x+X)//2),str((y+Y)//2))
    time.sleep(.4)


def fill(index, value):
    tap(find(index=index))
    shell('input','keyevent','KEYCODE_MOVE_END')
    shell('input','keyevent',*(['KEYCODE_DEL']*16))
    assert re.fullmatch(r'[A-Za-z0-9_:. -]+',value)
    shell('sh',body=('input text '+value.replace(' ','%s')+'\n').encode())


def exercise(password, approval):
    shell('settings','put','secure','show_ime_with_hard_keyboard','0')
    shell('wm','size','1080x2340')
    shell('wm','density','360')
    assert b'tcp:18443 tcp:18443' in sp.check_output(['adb','reverse','--list'])
    print('LAB Android reverse route registered',flush=True)
    start()
    tap(find('Matrix.org • browser sign-in'))
    fill(0,'localhost:18443')
    fill(1,'alpha')
    fill(2,password)
    for i,want in enumerate(['localhost:18443','alpha',password]):
        node=find(index=i)
        value=node.get('text','')
        matches=want in value if i!=2 else len(value)==len(want)
        print('LAB field',i,'input check',matches,flush=True)
        if not matches and i<2 and value and not value.startswith(want):
            fill(i,want)
            if want not in find(index=i).get('text',''): raise RuntimeError('lab form did not retain input')
    tap(find('Sign in'))
    tap(find('HistoryLab'))
    find('Verify device')
    print('LAB Android fresh device verification screen reached',flush=True)
    fill(0,'invalid')
    tap(find('Verify device'))
    find('Recovery incomplete. Check your recovery key and connection.')
    print('LAB Android invalid recovery rejected',flush=True)
    fill(0,approval)
    tap(find('Verify device'))
    find('outbound')
    find('inbound')
    find('Photo • preview unavailable')
    find('Audio • preview unavailable')
    print('LAB Android sent and received history rendered',flush=True)
    shell('am','force-stop',app)
    start()
    tap(find('HistoryLab'))
    find('outbound')
    find('inbound')
    shell("am","force-stop",app)
    print('LAB Android recovered session and timeline after process restart',flush=True)


def revoked():
    start()
    find('Retry unlock')
    print('LAB Android revoked session blocked at startup',flush=True)
