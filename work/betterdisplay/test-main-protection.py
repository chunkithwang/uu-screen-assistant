import importlib.util,json,tempfile
from pathlib import Path
from unittest.mock import patch
s=importlib.util.spec_from_file_location('g','work/betterdisplay/guard.py');g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
data=[{'tag':'2','main':'false','resolution':'1296x2304','hiDPI':'on','rotation':'270','placement':'2560x-232'},{'tag':'13','main':'true','resolution':'2560x1440','hiDPI':'on','rotation':'0','placement':'0x0'}]
for scenario in ('normal','enable_failure','crash_retry','cleanup_failure','prior_on'):
 with tempfile.TemporaryDirectory() as t:
  g.STATE=Path(t)/'session.json'; saved=json.loads(json.dumps(data)); flag={'protection':'on' if scenario in ('crash_retry','prior_on') else 'off'}; calls=[]
  if scenario=='crash_retry': saved[1]['priorMainProtection']='off'
  g.STATE.write_text(json.dumps(saved))
  def read(tag,key):
   if key=='protectAsMain': return flag['protection']
   if key=='connected': return 'on'
   return next(d[key] for d in data if d['tag']==tag)
  def change(tag,key,value):
   calls.append((tag,key,value))
   if key=='protectAsMain':
    if scenario=='enable_failure' and value=='on': raise RuntimeError('failed')
    if scenario=='cleanup_failure' and value=='off': raise RuntimeError('failed')
    flag['protection']=value
  with patch.object(g,'get',side_effect=read),patch.object(g,'setv',side_effect=change),patch.object(g.time,'sleep'),patch.object(g,'log'):
   ok=g.restore()
  if scenario in ('enable_failure','cleanup_failure'):
   assert not ok and g.STATE.exists() and json.loads(g.STATE.read_text())[1]['priorMainProtection']=='off'
  else:
   assert ok and not g.STATE.exists()
   assert flag['protection']==('on' if scenario=='prior_on' else 'off')
  if scenario=='crash_retry': assert ('13','protectAsMain','on') not in calls
print('main protection lifecycle tests passed')
