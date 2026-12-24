import importlib.util, tempfile, os
from pathlib import Path
s=importlib.util.spec_from_file_location('w','work/betterdisplay/watchdog.py');w=importlib.util.module_from_spec(s);s.loader.exec_module(w)
with tempfile.TemporaryDirectory() as d:
 state=Path(d)/'session.json'; heart=Path(d)/'heartbeat'; state.touch(); heart.touch(); os.utime(heart,(100,100))
 assert w.recovery_needed(state,heart,now=lambda:400,wait=lambda _:None)
 def restart(_): os.utime(heart,(400,400))
 assert not w.recovery_needed(state,heart,now=lambda:400,wait=restart)
 os.utime(heart,(100,100))
 def completed(_): state.unlink()
 assert not w.recovery_needed(state,heart,now=lambda:400,wait=completed)
 assert not w.recovery_needed(state,heart,now=lambda:400,wait=lambda _:None)
print('restart, genuine stale heartbeat, and completed recovery safeguards passed')
with tempfile.TemporaryDirectory() as d:
 import fcntl
 d=Path(d); state=d/'session'; state.touch(); heart=d/'heart'; heart.touch(); os.utime(heart,(100,100)); lock=d/'lock'; pause=d/'paused'
 with lock.open('a') as held:
  fcntl.flock(held,fcntl.LOCK_EX)
  assert not w.claim_recovery(state,heart,lock,pause,now=lambda:400)
  assert not pause.exists()
 assert w.claim_recovery(state,heart,lock,pause,now=lambda:400) and pause.exists()
 pause.unlink(); os.utime(heart,(400,400))
 assert not w.claim_recovery(state,heart,lock,pause,now=lambda:400) and not pause.exists()
print('lock ownership and fresh heartbeat checks passed')
