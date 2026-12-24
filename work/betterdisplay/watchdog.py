#!/usr/bin/python3
import fcntl, pathlib, subprocess, time
D=pathlib.Path.home()/'Library/Application Support/UUDisplayGuard'
def stale(path, now):
    try: return now-path.stat().st_mtime > 180
    except FileNotFoundError: return True
def recovery_needed(state, heartbeat, now=time.time, wait=time.sleep):
    if not state.exists() or not stale(heartbeat,now()): return False
    # Give a restarting or waking guard time to publish a fresh heartbeat.
    wait(10)
    return state.exists() and stale(heartbeat,now())
def claim_recovery(state, heartbeat, lock_path, pause, now=time.time):
    with lock_path.open('a') as lock:
        try: fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError: return False
        if not state.exists() or not stale(heartbeat,now()): return False
        pause.touch()
        return True

def main():
    while True:
        state=D/'session.json'; heartbeat=D/'heartbeat'
        if recovery_needed(state,heartbeat) and claim_recovery(state,heartbeat,D/'lock',D/'paused'):
            try: subprocess.run(['/usr/bin/python3', str(D/'guard.py'), 'restore', '--watchdog'], timeout=240)
            except Exception: pass
        time.sleep(10)
if __name__=='__main__': main()
