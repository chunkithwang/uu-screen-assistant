import importlib.util,tempfile,sys
from pathlib import Path
from unittest.mock import patch
s=importlib.util.spec_from_file_location('g','work/betterdisplay/guard.py');g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
with tempfile.TemporaryDirectory() as t:
 p=Path(t);g.D=p;g.STATE=p/'session.json';g.PAUSE=p/'paused';g.REASON=p/'reason';g.MANUAL=p/'manual';g.LOCK=p/'lock';g.LOG=p/'guard.log';g.STATUS=p/'status.json';g.HEART=p/'heartbeat'
 def setup(reason='restore_failed',manual=False,state=False):
  for f in (g.PAUSE,g.REASON,g.MANUAL,g.STATE): f.unlink(missing_ok=True)
  g.PAUSE.touch();g.REASON.write_text(reason)
  if manual:g.MANUAL.touch()
  if state:g.STATE.touch()
 setup();g.clear_fault_pause_after_recovery(True);assert not g.PAUSE.exists() and not g.REASON.exists()
 setup();g.clear_fault_pause_after_recovery(False);assert g.PAUSE.exists()
 setup(state=True);g.clear_fault_pause_after_recovery(True);assert g.PAUSE.exists()
 setup(manual=True);g.clear_fault_pause_after_recovery(True);assert g.PAUSE.exists()
 setup(reason='transition_failed');g.clear_fault_pause_after_recovery(True);assert g.PAUSE.exists()
 setup();
 with patch.object(sys,'argv',['guard','restore']),patch.object(g,'restore',return_value=True): assert g.main()==0
 assert g.PAUSE.exists() and g.MANUAL.exists()
 setup();
 with patch.object(sys,'argv',['guard','restore','--watchdog']),patch.object(g,'restore',return_value=True): assert g.main()==0
 assert g.PAUSE.exists() and not g.MANUAL.exists()
print('fault pause recovery, manual intent and watchdog distinction passed')
class StopLoop(Exception): pass
class NoThread:
 def __init__(self,*a,**kw):pass
 def start(self):pass
for manual in (False,True):
 with tempfile.TemporaryDirectory() as t:
  p=Path(t);g.D=p;g.STATE=p/'session.json';g.PAUSE=p/'paused';g.REASON=p/'reason';g.MANUAL=p/'manual';g.LOCK=p/'lock';g.LOG=p/'guard.log';g.STATUS=p/'status.json';g.HEART=p/'heartbeat';g.HEART=p/'heartbeat';g.STATUS=p/'status.json';g.STATE.touch()
  if manual:g.PAUSE.touch()
  calls=[]
  def restore():
   calls.append(1)
   if len(calls)==1:return False
   g.STATE.unlink();return True
  with patch.object(sys,'argv',['guard']),patch.object(g,'restore',side_effect=restore),patch.object(g.threading,'Thread',NoThread),patch.object(g.time,'sleep',side_effect=StopLoop),patch.object(g,'log'):
   try:g.main()
   except StopLoop:pass
  assert len(calls)==2 and not g.STATE.exists()
  assert g.PAUSE.exists()==manual
print('startup failure then successful retry preserves manual pause only')

with tempfile.TemporaryDirectory() as t:
 p=Path(t);g.D=p;g.STATE=p/'session.json';g.PAUSE=p/'paused';g.REASON=p/'reason';g.MANUAL=p/'manual';g.LOCK=p/'lock';g.HEART=p/'heartbeat';g.STATUS=p/'status.json';g.LOG=p/'guard.log'
 def incoming_manual():
  g.MANUAL.touch();g.PAUSE.touch();return {}
 with patch.object(sys,'argv',['guard']),patch.object(g,'probe',side_effect=incoming_manual),patch.object(g.threading,'Thread',NoThread),patch.object(g.time,'sleep',side_effect=StopLoop):
  try:g.main()
  except StopLoop:pass
 assert g.MANUAL.exists() and g.PAUSE.exists()
 with patch.object(sys,'argv',['guard','resume']): assert g.main()==0
 assert not g.MANUAL.exists() and not g.PAUSE.exists()
print('manual request after unpaused check is preserved; explicit resume clears under lock')
with tempfile.TemporaryDirectory() as t:
 p=Path(t);g.D=p;g.STATE=p/'session.json';g.PAUSE=p/'paused';g.REASON=p/'reason';g.MANUAL=p/'manual';g.LOCK=p/'lock';g.HEART=p/'heartbeat';g.STATUS=p/'status.json';g.LOG=p/'guard.log';g.PAUSE.touch();g.REASON.write_text('restore_failed')
 original=Path.unlink
 def raced(path,*a,**k):
  if path==g.PAUSE:g.MANUAL.touch();g.PAUSE.touch()
  return original(path,*a,**k)
 with patch.object(Path,'unlink',raced):g.clear_fault_pause_after_recovery(True)
 assert g.MANUAL.exists() and g.PAUSE.exists()
print('manual pause racing fault clear remains paused')
