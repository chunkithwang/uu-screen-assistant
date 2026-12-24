import importlib.util,json,tempfile
from pathlib import Path
from unittest.mock import patch
s=importlib.util.spec_from_file_location('g',Path(__file__).with_name('guard.py'));g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
g.VIRTUAL='36'
g.MANAGED_UUIDS=frozenset(('00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000002'))
uid='00000000-0000-4000-8000-000000000001'
def selector(data):
 with patch.object(g,'run',return_value=','.join(json.dumps(x) for x in data)):
  return g.selected_physical_main('13')
assert selector([{'deviceType':'Display','tagID':'13','UUID':uid}])
assert not selector([{'deviceType':'VirtualScreen','tagID':'13','UUID':uid}])
assert not selector([{'deviceType':'Display','tagID':'2','UUID':uid}])
assert not selector([{'deviceType':'Display','tagID':'13','UUID':uid},{'deviceType':'Display','tagID':'13','UUID':uid}])
values={'connected':'on','main':None,'resolution':'2560x1440','hiDPI':'on','rotation':'0','placement':'0x0'}
with patch.object(g,'physical',return_value=['13']),patch.object(g,'get',side_effect=lambda tag,key,**kw:values[key]),patch.object(g,'selected_physical_main',return_value=True),patch.object(g.time,'sleep'):
 assert g.snapshot()[0]['main']=='true'
for key,val in [('connected',None),('main','false'),('rotation',None)]:
 v=dict(values);v.update(main='true');v[key]=val
 with patch.object(g,'physical',return_value=['13']),patch.object(g,'get',side_effect=lambda tag,k,**kw:v[k]),patch.object(g,'selected_physical_main',return_value=False),patch.object(g.time,'sleep'):
  try:g.snapshot();raise AssertionError(key)
  except g.SnapshotUnavailable:pass
with patch.object(g,'snapshot',return_value=[{'tag':'13'}]),patch.object(g,'inbound_checkpoint',return_value=False),patch.object(g,'save') as save,patch.object(g,'setv') as setv:
 try:g.connect();raise AssertionError('not cancelled')
 except g.EntryCancelled:pass
 save.assert_not_called();setv.assert_not_called()
with tempfile.TemporaryDirectory() as t:
 g.STATE=Path(t)/'session';d={'tag':'13','main':'true','resolution':'2560x1440','hiDPI':'on','rotation':'0','placement':'0x0'};g.STATE.write_text(json.dumps([d]));calls=[]
 def get(tag,key,**kw):return 'on' if key=='connected' else d[key]
 with patch.object(g,'get',side_effect=get),patch.object(g,'setv',side_effect=lambda *a:calls.append(a)),patch.object(g.time,'sleep'),patch.object(g,'log'):
  assert g.restore()
 assert not any(c[1]=='protectAsMain' for c in calls) and not any(c[0]=='2' for c in calls)
 assert ('36','connected','off') in calls
print('single physical snapshot, strict main evidence, pre-entry cancellation and restore safeguards passed')
with patch.object(g,'get',side_effect=RuntimeError('unavailable')),patch.object(g,'selected_physical_main',return_value=True):
 assert g.read_main_for_restore('13',True)=='true'
 try:g.read_main_for_restore('13',False);raise AssertionError('dual must not guess')
 except RuntimeError:pass
with patch.object(g,'get',return_value='false'),patch.object(g,'selected_physical_main',return_value=True) as selected:
 assert g.read_main_for_restore('13',True)=='false';selected.assert_not_called()
with patch.object(g,'get',side_effect=RuntimeError('unavailable')),patch.object(g,'selected_physical_main',return_value=False):
 try:g.read_main_for_restore('13',True);raise AssertionError('unknown main accepted')
 except RuntimeError:pass
print('restore main fallback requires exact evidence and never overrides false')
