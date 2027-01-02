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
        if label in ('Verify device','Try again','Recovery incomplete. Check your recovery key and connection.'):
            assert not any(v in ('outbound','inbound','HistoryLab','freshpeer','freshandroid','whileaway','You: grocery19','You: bringumbrella') for n in nodes for k in ('content-desc','text') for v in n.get(k,'').splitlines())
        fields = [n for n in nodes if n.get('class') == 'android.widget.EditText']
        if index is not None:
            if len(fields) > index:
                return fields[index]
            continue
        for n in nodes:
            if label in ('bringumbrella','freshandroid','buyoranges') and n.get('class')=='android.widget.EditText':continue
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


def exercise(password,root):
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
    fill(0,'freshandroid')
    tap(find('Send'))
    find('freshandroid')
    find('freshpeer',timeout=80)
    print('LAB Android new messages both ways rendered without recovery',flush=True)
    def back():
        tap(find('Back',timeout=14))
        find('Refresh chats',timeout=12)
    def capture(name):
        from pathlib import Path
        Path('/tmp/trace-'+name+'.png').write_bytes(sp.check_output(['adb','exec-out','screencap','-p']))
    back()
    time.sleep(1.5)
    capture('preview-first')
    print('LAB returned to initial room list',flush=True)
    tap(find('Open SecondLab',timeout=15))
    time.sleep(2)
    capture('preview-second')
    print('LAB tapped second avatar',flush=True)
    find('grocery7',timeout=25)
    print('LAB second room messages visible',flush=True)
    fill(0,'buyoranges')
    tap(find('Send'))
    time.sleep(2)
    capture('preview-pending')
    find('buyoranges',timeout=25)
    time.sleep(3)
    (root/'away').touch()
    for _ in range(25):
        if (root/'sent').exists():break
        time.sleep(1)
    assert (root/'sent').exists()
    find('grocery19')
    back()
    time.sleep(1)
    capture('preview-away')
    tap(find('Open HistoryLab'))
    time.sleep(2)
    capture('preview-return')
    find('freshpeer')
    find('whileaway')
    time.sleep(1)
    capture('preview-header')
    capture('warm')
    back()
    tap(find('ThirdLab'))
    find('No recent messages')
    fill(0,'bringumbrella')
    tap(find('Send'))
    find('bringumbrella')
    time.sleep(3)
    back()
    time.sleep(2)
    capture('preview-initial')
    find('You: bringumbrella',timeout=20)
    find('whileaway',timeout=15)
    find('You: grocery19',timeout=15)
    time.sleep(1)
    capture('preview')
    tap(find('Settings'))
    find('Appearance')
    time.sleep(2)
    capture('preview-profile')
    shell('input','keyevent','KEYCODE_BACK')
    find('Refresh chats')
    print('LAB authorized local previews in three rooms, including own message',flush=True)
    shell('input','keyevent','KEYCODE_WAKEUP')
    sp.check_call(['adb','reverse','--remove','tcp:18443'])
    try:
        tap(find('HistoryLab'))
        find('freshpeer',timeout=12)
        find('Offline · Reconnecting…',timeout=35)
        shell('am','force-stop',app)
        start()
        find('Offline · Reconnecting…',timeout=20)
        find('You: bringumbrella',timeout=20)
        find('whileaway',timeout=15)
        find('You: grocery19',timeout=15)
        time.sleep(1)
        capture('preview-offline')
        print('LAB cold offline previews passed',flush=True)
        tap(find('HistoryLab'))
        find('freshandroid',timeout=14)
        find('freshpeer')
        print('LAB offline cold restart opened chat with original messages',flush=True)
        capture('offline')
        back()
        tap(find('SecondLab'))
        find('grocery19',timeout=14)
        capture('second')
        for _ in range(4):
            shell('input','swipe','500','450','500','1850','380')
            time.sleep(.45)
        find('grocery0',timeout=12)
        capture('scroll')
        print('LAB older loaded text scrolled offline beyond newest server page',flush=True)
        back()
        tap(find('HistoryLab'))
        find('whileaway',timeout=14)
        back()
        tap(find('ThirdLab'))
        find('bringumbrella',timeout=14)
        capture('third')
        print('LAB three rooms reopened offline after restart with 48h-old records',flush=True)
        print('LAB offline warm room visible',flush=True)
    finally:
        sp.check_call(['adb','reverse','tcp:18443','tcp:18443'])
    for _ in range(14):
        if find('Send').get('enabled')=='true':break
        time.sleep(1)
    else:raise RuntimeError('offline did not reconnect')
    print('LAB automatically reconnected without login',flush=True)
    logs=sp.check_output(['adb','logcat','-d','-s','flutter:I'])
    timings=re.findall(rb'TRACE_FRAME (cold|warm) ([0-9]+)',logs)
    print('LAB entry to rendered Flutter frame microseconds',timings,flush=True)
    assert sum(x==b'warm' for x,y in timings)>=2
    shell('am','force-stop',app)
    start()
    tap(find('HistoryLab'))
    find('freshandroid')
    find('freshpeer')
    shell('am','force-stop',app)
    from pathlib import Path
    expired=Path('/tmp/lab-expired')
    outage=Path('/tmp/lab-refresh-down')
    expired.touch()
    outage.touch()
    start()
    find('Offline · Reconnecting…',timeout=25)
    assert Path('/tmp/lab-refresh-observed').exists()
    tap(find('ThirdLab'))
    find('bringumbrella')
    capture('refresh')
    shell('am','force-stop',app)
    start()
    find('Offline · Reconnecting…',timeout=25)
    tap(find('HistoryLab'))
    find('freshpeer')
    outage.unlink()
    for _ in range(25):
        if not expired.exists() and find('Send').get('enabled')=='true':break
        time.sleep(1)
    else:raise RuntimeError('renewal did not recover')
    fill(0,'afterrenewal')
    tap(find('Send'))
    time.sleep(4)
    shell('am','force-stop',app)
    start()
    tap(find('HistoryLab'))
    find('afterrenewal')
    shell('am','force-stop',app)
    print('LAB Android refresh outage, restart, reconnect, send and reopen passed',flush=True)
    delay=Path('/tmp/lab-sync-stall')
    waiting=Path('/tmp/lab-sync-waiting')
    delay.touch()
    try:
        start()
        node=find('ThirdLab')
        for _ in range(40):
            if waiting.exists():break
            time.sleep(.25)
        assert waiting.exists()
        before=time.monotonic()
        tap(node)
        find('bringumbrella',timeout=10)
        assert waiting.exists()
        print('LAB local read during held sync including UI automation ms',int(1000*(time.monotonic()-before)),flush=True)
        shell('am','force-stop',app)
    finally:delay.unlink()
    lag=Path('/tmp/lab-timeout')
    lag.touch()
    try:
        start()
        find('Offline · Reconnecting…',timeout=22)
        find('HistoryLab')
        print('LAB cold timeout retained room list',flush=True)
        shell('am','force-stop',app)
    finally:lag.unlink()
    start()
    hold=Path('/tmp/hold-denial')
    hold.touch()
    tap(find('HistoryLab'))
    find('freshpeer')
    for _ in range(50):
        if Path('/tmp/denial-start').exists():break
        time.sleep(.2)
    assert Path('/tmp/denial-start').exists()
    back()
    tap(find('ThirdLab'))
    find('bringumbrella')
    hold.unlink()
    time.sleep(4)
    assert Path('/tmp/denial-finished').exists()
    find('bringumbrella',timeout=10)
    capture('isolated')
    back()
    find('You: bringumbrella',timeout=18)
    time.sleep(1)
    find('HistoryLab')
    screen=shell('cat','/data/local/tmp/lab.xml')
    assert b'whileaway' not in screen and b'freshpeer' not in screen
    time.sleep(1)
    capture('preview-denied')
    print('LAB denied preview hidden while other room remains readable',flush=True)
    tap(find('HistoryLab'))
    find('freshpeer')
    print('LAB delayed room 403 retained current chat, denied room reopened after authorization',flush=True)
    shell('am','force-stop',app)
    mismatch=Path('/tmp/lab-mismatch')
    mismatch.touch()
    try:
        start()
        find('This session does not match the saved device. Access is blocked.')
        find('Try again')
        shell('am','force-stop',app)
        print('LAB account mismatch blocked',flush=True)
    finally:mismatch.unlink()
    start()
    tap(find('HistoryLab'))
    find('freshpeer')
    shell('am','force-stop',app)
    print('LAB Android restarted without recovery',flush=True)


def revoked(password):
    start()
    find('This session is no longer active. Your local data is still here.')
    find('Try again')
    print('LAB Android revoked session blocked at startup',flush=True)

    tap(find('Copy diagnostic'))
    find('Diagnostic copied')
    tap(find('Sign in again'))
    fill(0,'alpha')
    fill(1,password)
    tap(find('Sign in'))
    tap(find('HistoryLab'))
    fill(0,'freshagain')
    tap(find('Send'))
    find('receivedagain',timeout=75)
    shell('am','force-stop',app)
    start()
    find('Cannot confirm encrypted room access. Refresh chats.')
    from pathlib import Path
    Path('/tmp/trace-retry.png').write_bytes(sp.check_output(['adb','exec-out','screencap','-p']))
    tap(find('Copy diagnostic'))
    find('Diagnostic copied')
    tap(find('Try again'))
    tap(find('HistoryLab'))
    find('freshagain')
    find('receivedagain')
    def capture(name):
        Path('/tmp/trace-'+name+'.png').write_bytes(sp.check_output(['adb','exec-out','screencap','-p']))
    print('LAB replacement restart rendered',flush=True)
    capture('light')
    tap(find('Back'))
    find('Refresh chats')
    find('receivedagain',timeout=15)
    screen=shell('cat','/data/local/tmp/lab.xml')
    assert b'whileaway' not in screen and b'bringumbrella' not in screen
    capture('list')
    tap(find('Search chats'))
    fill(0,'History')
    find('HistoryLab')
    tap(find('Close search'))
    print('LAB local search closed',flush=True)
    tap(find('Settings'))
    find('Appearance')
    print('LAB settings sheet visible',flush=True)
    tap(find('Dark'))
    time.sleep(.7)
    shell('input','keyevent','KEYCODE_BACK')
    find('Refresh chats')
    tap(find('HistoryLab'))
    find('receivedagain')
    capture('night')
    print('LAB settings and night conversation passed',flush=True)
    print('LAB replacement session encrypted peer exchange and restart passed',flush=True)
