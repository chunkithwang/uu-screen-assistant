import importlib.util
from unittest.mock import patch
s=importlib.util.spec_from_file_location('g','work/betterdisplay/guard.py');g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
data=[{'tag':'2'}, {'tag':'13'}]
def run_case(failure=None):
 calls=[]; state={'36':{'connected':'off','resolution':'2560x1440','hiDPI':'on','main':'false'},'2':{'connected':'on'},'13':{'connected':'on'}}
 def setv(tag,key,value):
  calls.append(('set',tag,key,value))
  if failure=='virtual' and tag=='36' and key=='connected': return
  state[tag][key]='true' if key=='main' else value
 def get(tag,key): calls.append(('get',tag,key)); return state[tag][key]
 def probe(): calls.append(('probe',)); return {'trusted':True,'controllers':0 if failure=='disconnected' else 1}
 with patch.object(g,'snapshot',return_value=data), patch.object(g,'save',side_effect=lambda d:calls.append(('save',))), patch.object(g,'setv',side_effect=setv), patch.object(g,'get',side_effect=get), patch.object(g,'probe',side_effect=probe), patch.object(g,'restore',side_effect=lambda:calls.append(('restore',))), patch.object(g,'log'),patch.object(g.PAUSE.__class__,'exists',return_value=False),patch.object(g.time,'sleep'), patch.object(g,'wait_for_display',side_effect=lambda t,k,v,**kw:get(t,k)==v):
  try: g.connect(); ok=True
  except RuntimeError: ok=False
 return ok,calls
ok,c=run_case(); assert ok
saved=c.index(('save',)); main=c.index(('set','36','main','on')); off=c.index(('set','2','connected','off'))
assert saved<main<off and ('get','36','main') in c[main:off] and ('probe',) in c[main:off]
assert c.count(('probe',))==3
for case in ('virtual','disconnected'):
 ok,c=run_case(case); assert not ok
 if case=='virtual': assert ('restore',) in c
 else: assert ('save',) not in c and ('restore',) not in c
 assert not any(x[:2]==('set','2') and x[2]=='connected' and x[3]=='off' for x in c)
with patch.object(g.PAUSE.__class__,'exists',return_value=False),patch.object(g,'probe',side_effect=[{}, {'trusted':True,'controllers':1}]),patch.object(g.time,'sleep'):
 assert g.inbound_checkpoint()
with patch.object(g.PAUSE.__class__,'exists',return_value=False),patch.object(g,'probe',return_value={'trusted':True,'controllers':0,'overlay':True}),patch.object(g.time,'sleep'):
 assert not g.inbound_checkpoint()
print('entry readiness and direction safeguards passed')
class Clock:
 def __init__(self): self.now=0
 def monotonic(self): return self.now
 def sleep(self,seconds): self.now+=seconds
clock=Clock(); readings=iter([RuntimeError('transient'),'off','on']); timeouts=[]
def read(tag,key,timeout):
 timeouts.append(timeout); v=next(readings)
 if isinstance(v,Exception): raise v
 return v
with patch.object(g,'get',side_effect=read),patch.object(g.time,'monotonic',side_effect=clock.monotonic),patch.object(g.time,'sleep',side_effect=clock.sleep):
 assert g.wait_for_display('36','connected','on',timeout=2,interval=0.4)
assert timeouts == [2,1.6,1.2], timeouts
clock=Clock()
with patch.object(g,'get',return_value='off'),patch.object(g.time,'monotonic',side_effect=clock.monotonic),patch.object(g.time,'sleep',side_effect=clock.sleep):
 assert not g.wait_for_display('36','connected','on',timeout=1,interval=0.4)
clock=Clock(); readings=iter(['true','false','true','true'])
with patch.object(g,'get',side_effect=lambda *a,**k:next(readings)),patch.object(g.time,'monotonic',side_effect=clock.monotonic),patch.object(g.time,'sleep',side_effect=clock.sleep):
 assert g.wait_for_display('36','main','true',timeout=2,interval=0.4,samples=2)
assert abs(clock.now-1.2)<0.00001
print('bounded readiness and stable main tests passed')
