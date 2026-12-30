import sys, pathlib, zipfile, subprocess, re, hashlib
for abi,expected in [('arm64-v8a','AArch64'),('x86_64','Advanced Micro Devices X86-64')]:
 path=pathlib.Path('jniLibs',abi,'libtrace_sandbox.so')
 if not path.exists(): raise SystemExit('missing '+abi)
 def elf(*args):
  return subprocess.check_output(['readelf','-W',*args,str(path)],text=True)
 header=elf('-h')
 assert 'ELF64' in header and 'DYN' in header and expected in header
 syms=elf('--dyn-syms')
 for name in ['trace_call','trace_release','Java_chat_trace_client_TraceRustProbe_initialize']:
  assert re.search(r'FUNC\s+GLOBAL\s+DEFAULT\s+\d+\s+'+name+'$',syms,re.M)
 align=[int(x.split()[-1],16) for x in elf('-l').splitlines() if x.strip().startswith('LOAD ')]
 assert align and min(align)>=16384
 deps=re.findall(r'Shared library: \[(.*?)\]',elf('-d'))
 assert set(deps)<=set('libc.so libm.so libdl.so liblog.so libandroid.so libz.so'.split()),deps
 assert 'automatic-room-key-forwarding' not in pathlib.Path(abi+'.features').read_text()
 print(abi,'exports OK, alignment',min(align),'dependencies',deps,hashlib.sha256(path.read_bytes()).hexdigest())
 if len(sys.argv)>1:
  with zipfile.ZipFile(sys.argv[1]) as z:
   assert z.read('lib/'+abi+'/'+path.name)==path.read_bytes()
