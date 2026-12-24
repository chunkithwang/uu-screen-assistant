import importlib.util,json
from unittest.mock import patch
s=importlib.util.spec_from_file_location('g','work/betterdisplay/guard.py');g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
g.VIRTUAL='36'
g.MANAGED_UUIDS=frozenset(('00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000002'))
rows=[{'deviceType':'Display','tagID':'91','UUID':'00000000-0000-4000-8000-000000000001'}, {'deviceType':'Display','tagID':'2','UUID':'00000000-0000-4000-8000-000000000002'}, {'deviceType':'Display','tagID':'38','UUID':'00000000-0000-4000-8000-000000000003','name':'UU远程 1'}, {'deviceType':'VirtualScreen','tagID':'36'}]
with patch.object(g,'run',return_value=','.join(json.dumps(x) for x in rows)):
 assert g.physical()==['91','2']
with patch.object(g,'physical',return_value=['91']),patch.object(g,'get',side_effect=lambda t,k:'on' if k=='connected' else (_ for _ in ()).throw(RuntimeError('read failed'))):
 try:g.snapshot();assert False
 except RuntimeError:pass
print('managed UUID filtering and physical-read failure safeguards passed')
import tempfile
from pathlib import Path
with tempfile.TemporaryDirectory() as d:
 d=Path(d);g.REASON=d/'reason';g.PAUSE=d/'paused';g.STATUS=d/'status.json'
 g.pause_for_failure('transition_failed');g.publish_status({},'paused')
 assert json.loads(g.STATUS.read_text())['reason']=='transition_failed'
 assert g.PAUSE.exists()
 g.PAUSE.unlink();g.clear_failure_reason();g.PAUSE.touch();g.publish_status({},'paused')
 assert json.loads(g.STATUS.read_text())['reason'] is None
print('failure and manual pause reason distinction passed')
import sys
with tempfile.TemporaryDirectory() as d:
 d=Path(d);g.D=d;g.LOCK=d/'lock';g.PAUSE=d/'paused';g.REASON=d/'reason';g.MANUAL=d/'manual';g.LOG=d/'log';g.STATUS=d/'status';g.HEART=d/'heartbeat';g.REASON.write_text('transition_failed')
 with patch.object(sys,'argv',['guard','restore']),patch.object(g,'restore',return_value=True): assert g.main()==0
 assert g.PAUSE.exists() and not g.REASON.exists()
 with patch.object(sys,'argv',['guard','restore']),patch.object(g,'restore',return_value=False): assert g.main()==1
 assert g.REASON.read_text()=='restore_failed'
with patch.object(g,'physical',return_value=['2','13']),patch.object(g,'get',side_effect=lambda t,k: {'connected':'on','main':'false','resolution':'2560x1440','hiDPI':'on','rotation':'0','placement':'0x0'}[k]):
 try:g.snapshot();assert False
 except RuntimeError as e:assert 'cannot read main' in str(e) or 'no unique online physical main' in str(e)
print('manual restore reason handling and unknown main fail-closed passed')

with tempfile.TemporaryDirectory() as t:
 cfg=Path(t)/'displays.json'
 assert not g.display_settings(cfg)[1]
 cfg.write_text('{"virtualTag":"2","physicalUUIDs":["bad"]}')
 assert not g.display_settings(cfg)[1]
 cfg.write_text(json.dumps({'virtualTag':'39','physicalUUIDs':[rows[0]['UUID']]}))
 assert g.display_settings(cfg)==('39',frozenset([rows[0]['UUID']]))
with patch.object(g,'run',return_value=','.join(json.dumps(x) for x in rows[:-1])):
 try: g.physical(); raise AssertionError('missing virtual tag accepted')
 except g.SnapshotUnavailable: pass
print('local display mapping and virtual tag validation passed')
