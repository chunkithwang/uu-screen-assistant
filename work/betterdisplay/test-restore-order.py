import importlib.util, json, tempfile
from pathlib import Path
from unittest.mock import patch
spec=importlib.util.spec_from_file_location('guard','work/betterdisplay/guard.py'); g=importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
data=[{'tag':'2','main':'false','resolution':'1296x2304','hiDPI':'on','rotation':'270','placement':'2560x-232'},{'tag':'13','main':'true','resolution':'2560x1440','hiDPI':'on','rotation':'0','placement':'0x0'}]
with tempfile.TemporaryDirectory() as t:
 g.STATE=Path(t)/'session.json'; g.STATE.write_text(json.dumps(data)); calls=[]
 def setv(tag,key,value): calls.append((tag,key,value))
 def get(tag,key):
  if key=='protectAsMain': return 'on'
  if key=='connected': return 'on'
  return next(d[key] for d in data if d['tag']==tag)
 with patch.object(g,'setv',side_effect=setv),patch.object(g,'get',side_effect=get),patch.object(g.time,'sleep'),patch.object(g,'log'):
  assert g.restore()
 assert calls[:3] == [('13','connected','on'),('13','main','on'),('2','connected','on')],calls
 assert calls[-1] == ('36','connected','off'),calls
print('restore order test passed')
with tempfile.TemporaryDirectory() as t:
 g.STATE=Path(t)/'session.json'; g.STATE.write_text(json.dumps(data)); calls=[]
 def failed_set(tag,key,value):
  calls.append((tag,key,value))
  if (tag,key)==('13','main'): raise RuntimeError('main unavailable')
 with patch.object(g,'setv',side_effect=failed_set),patch.object(g,'get',side_effect=get),patch.object(g.time,'sleep'),patch.object(g,'log'):
  assert not g.restore()
 assert g.STATE.exists()
 assert ('2','connected','on') not in calls and ('36','connected','off') not in calls
print('main failure safety test passed')
for change_at in ('secondary','virtual'):
 with tempfile.TemporaryDirectory() as t:
  g.STATE=Path(t)/'session.json'; g.STATE.write_text(json.dumps(data)); calls=[]; state={'main':'13'}
  def switch(tag,key,value):
   calls.append((tag,key,value))
   if key=='main': state['main']=tag
   if change_at=='secondary' and (tag,key)==('2','connected'): state['main']='2'
   if change_at=='virtual' and (tag,key)==('36','connected'): state['main']='2'
  def read(tag,key):
   if key=='protectAsMain': return 'on'
   if key=='connected': return 'on'
   if key=='main': return 'true' if state['main']==tag else 'false'
   return next(d[key] for d in data if d['tag']==tag)
  with patch.object(g,'setv',side_effect=switch),patch.object(g,'get',side_effect=read),patch.object(g.time,'sleep'),patch.object(g,'log'):
   assert g.restore(), calls
  assert state['main']=='13'
  assert len([c for c in calls if c==('13','main','on')])==2
print('main reassignment tests passed')
with tempfile.TemporaryDirectory() as t:
 g.STATE=Path(t)/'session.json'; g.STATE.write_text(json.dumps(data)); calls=[]; checks=[0]
 def read_wake(tag,key):
  if tag=='13' and key=='connected':
   checks[0]+=1
   return 'off' if checks[0]==1 else 'on'
  return get(tag,key)
 with patch.object(g,'setv',side_effect=lambda *x:calls.append(x)),patch.object(g,'get',side_effect=read_wake),patch.object(g,'console_locked',return_value=True),patch.object(g.subprocess,'run') as wake,patch.object(g.time,'sleep'),patch.object(g,'log'):
  assert g.restore()
  wake.assert_called_once_with(['/usr/bin/caffeinate','-u','-t','3'],timeout=6,check=True)
print('locked offline wake test passed')
