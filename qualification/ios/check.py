"""Simulator only. No live authorization or private URLs."""
import sys, subprocess as sp, time
from pathlib import Path
main=Path('lib/rust_beta/main.dart')
if sys.argv[1]=='instrument':
    source=main.read_text()
    anchor="    if (await File('${sdk.root}/trace-rust-v3/auth.v1').exists()) {"
    assert source.count(anchor)==1
    main.write_text(source.replace(anchor,"""    await sdk.close();
    final flag=File('${Directory.systemTemp.path}/trace-ready');
    await flag.writeAsString('ready');
    unawaited(()async{
      for(var n=0;n<240;n++){
        final raw=await authReturn.invokeMethod<String>('take');
        if(raw!=null){
          if(raw=='com.github.khonager.trace:/login?error=access_denied&state=fixture' &&
             await authReturn.invokeMethod<String>('take')==null){
            await File('${Directory.systemTemp.path}/trace-return').writeAsString('once');
          }
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds:500));
      }
    }());
"""+anchor))
    sys.exit()
device=sys.argv[1]
app='de.khonager.trace'
def sim(op,*args):
    return sp.check_output(['xcrun','simctl',op,device,*args],timeout=80).decode().strip()
tmp=Path(sim('get_app_container',app,'data'))/'tmp'
def wait(name,value):
    marker=tmp/('trace-'+name)
    for _ in range(180):
        if marker.exists() and marker.read_text()==value:
            marker.unlink()
            return
        time.sleep(.5)
    raise RuntimeError('Missing '+name+' marker')
callback='com.github.khonager.trace:/login?error=access_denied&state=fixture'
sim('launch',app)
wait('ready','ready')
print('Real Flutter startup and Rust FFI close succeeded',flush=True)
sim('openurl',callback)
wait('return','once')
print('Warm cancellation returned exactly once',flush=True)
sim('terminate',app)
sim('openurl',callback)
wait('ready','ready')
wait('return','once')
print('Cold cancellation returned exactly once',flush=True)
