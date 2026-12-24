import importlib.util, tempfile, os, sys, time
from pathlib import Path
from unittest.mock import patch
s=importlib.util.spec_from_file_location('g','work/betterdisplay/guard.py');g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
s=importlib.util.spec_from_file_location('w','work/betterdisplay/watchdog.py');w=importlib.util.module_from_spec(s);s.loader.exec_module(w)
class Stop(Exception): pass
class NoThread:
 def __init__(self,*a,**k): pass
 def start(self): pass
with tempfile.TemporaryDirectory() as d:
 d=Path(d);g.D=d;g.STATE=d/'session.json';g.PAUSE=d/'paused';g.LOCK=d/'lock';g.HEART=d/'heartbeat';g.REASON=d/'reason';g.MANUAL=d/'manual';g.STATUS=d/'status';g.LOG=d/'log';g.STATE.touch();g.PAUSE.touch();g.HEART.touch();os.utime(g.HEART,(1,1))
 def restore():
  assert time.time()-g.HEART.stat().st_mtime < 5
  assert not w.recovery_needed(g.STATE,g.HEART,now=time.time,wait=lambda _:None)
  assert g.PAUSE.exists()
  raise Stop()
 with patch.object(sys,'argv',['guard']),patch.object(g,'restore',side_effect=restore),patch.object(g,'log'),patch.object(g.threading,'Thread',NoThread):
  try:g.main()
  except Stop:pass
 assert g.PAUSE.exists()
print('startup recovery heartbeat and pre-existing manual pause passed')
