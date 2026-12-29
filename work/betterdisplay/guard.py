#!/usr/bin/python3
import fcntl, json, os, pathlib, plistlib, re, subprocess, sys, time, threading
D = pathlib.Path.home() / 'Library/Application Support/UUDisplayGuard'
B = '/Applications/BetterDisplay.app/Contents/MacOS/BetterDisplay'
STATE = D / 'session.json'
PAUSE = D / 'paused'
LOG = D / 'guard.log'
LOCK = D / 'lock'
HEART = D / 'heartbeat'
STATUS = D / 'status.json'
def display_settings(path):
    # Never guess which physical displays may be disconnected on a new Mac.
    try:
        settings=json.loads(path.read_text())
        tag=str(settings['virtualTag'])
        ids=settings['physicalUUIDs']
        if tag.isdecimal() and isinstance(ids,list) and ids and all(
                isinstance(u,str) and re.fullmatch(r'[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}',u)
                for u in ids):
            return tag, frozenset(u.upper() for u in ids)
    except (OSError,ValueError,KeyError,TypeError):
        pass
    return '36', frozenset()

VIRTUAL,MANAGED_UUIDS = display_settings(D / 'displays.json')
REASON = D / 'pause-reason.txt'
MANUAL = D / 'manual-pause'
def log(s):
    with LOG.open('a') as f: f.write(time.strftime('%F %T ') + s + '\n')
def run(*args, timeout=20):
    p = subprocess.run([B, *args], capture_output=True, text=True, timeout=timeout)
    if p.returncode or 'Failed' in p.stdout or 'Failed' in p.stderr: raise RuntimeError('BetterDisplay: ' + ' '.join(args) + ' rc=' + str(p.returncode) + ' stdout=' + repr(p.stdout.strip()) + ' stderr=' + repr(p.stderr.strip()))
    return p.stdout.strip()
def get(tag, key, timeout=20):
    x = run('get', '-tagID='+tag, '-'+key, timeout=timeout)
    if key in ('connected','hiDPI'): return 'on' if re.search(r'\bon\b', x) else ('off' if re.search(r'\boff\b', x) else None)
    if key == 'main':
        values = [v.strip().lower() for v in x.split(',')]
        mapped = {'true': 'true', 'on': 'true', 'false': 'false', 'off': 'false'}
        if not values or any(v not in mapped for v in values): return None
        normalized = {mapped[v] for v in values}
        return normalized.pop() if len(normalized) == 1 else None
    if key in ('resolution','placement'):
        m = re.search(r'-?\d+x-?\d+', x); return m.group() if m else None
    if key == 'rotation':
        m = re.search(r'\b(?:0|90|180|270)\b', x); return m.group() if m else None
    return x
def setv(tag, key, value):
    try: run('set', '-tagID='+tag, '-'+key+'='+str(value))
    except Exception as e:
        time.sleep(2)
        observed = get(tag,key)
        expected = 'true' if key == 'main' and value == 'on' else str(value)
        if observed != expected: raise RuntimeError(str(e)+'; readback='+str(observed))
        log('set returned error but readback confirms '+tag+' '+key+'='+expected)
def physical():
    raw = run('get', '-identifiers'); data = json.loads('['+raw+']')
    if not any(str(x.get('tagID')) == VIRTUAL and x.get('deviceType') == 'VirtualScreen' for x in data):
        raise SnapshotUnavailable('configured virtual tag is not a BetterDisplay virtual screen')
    return [str(x['tagID']) for x in data if x.get('deviceType') == 'Display' and str(x.get('UUID') or '').upper() in MANAGED_UUIDS]
class SnapshotUnavailable(RuntimeError):
    pass

class EntryCancelled(RuntimeError):
    pass

def selected_physical_main(tag):
    try:
        raw=run('get','-displayWithMainStatus','-identifiers',timeout=5)
        items=json.loads('['+raw+']')
        if len(items)!=1:return False
        item=items[0]
        return (item.get('deviceType')=='Display' and str(item.get('tagID'))==str(tag)
                and str(item.get('UUID') or '').upper() in MANAGED_UUIDS)
    except Exception:
        return False

def snapshot():
    entries=[]
    try:
        online=[]
        for tag in physical():
            connected=get(tag,'connected')
            if connected == 'off': continue
            if connected != 'on': raise SnapshotUnavailable('physical connection status unavailable')
            online.append(tag)
        for tag in online:
            d={'tag':tag}
            for k in ('main','resolution','hiDPI','rotation','placement'):
                value=None
                for attempt in range(3):
                    try: value=get(tag,k,timeout=4)
                    except Exception: value=None
                    if value is not None: break
                    if attempt<2: time.sleep(0.4)
                if value is None:
                    if k=='main' and len(online)==1 and selected_physical_main(tag): value='true'
                    else: raise SnapshotUnavailable('cannot read '+k+' for '+tag)
                d[k]=value
            entries.append(d)
    except SnapshotUnavailable: raise
    except Exception as e: raise SnapshotUnavailable('physical display snapshot unavailable: '+str(e)) from e
    if not entries or sum(x['main']=='true' for x in entries)!=1:
        raise SnapshotUnavailable('no unique online physical main display')
    return entries

def save(data):
    temp = STATE.with_suffix('.tmp'); temp.write_text(json.dumps(data)); os.replace(temp, STATE)
def console_locked():
    try:
        p = subprocess.run(['/usr/sbin/ioreg','-n','Root','-d1','-a'], capture_output=True, timeout=5, check=True)
        return plistlib.loads(p.stdout).get('IOConsoleLocked') is True
    except Exception: return None

def recent_outbound_fallback(final, assertion, locked, last_outbound, last_at, now):
    return (locked is True and final.get('trusted') is True and final.get('controllers') is None
            and final.get('overlay') is False and assertion is False
            and last_outbound is False and 0 <= now-last_at <= 30)

def read_main_for_restore(tag, single):
    try:
        value=get(tag,'main')
    except Exception:
        value=None
    if value is None and single and selected_physical_main(tag): return 'true'
    if value not in ('true','false'): raise RuntimeError('main status unavailable')
    return value

def restore():
    if not STATE.exists(): return True
    data = json.loads(STATE.read_text()); ok = True
    mains = [d for d in data if d.get('main') == 'true']
    if len(mains) != 1:
        log('restore failed: snapshot has no unique physical main display'); return False
    main = mains[0]
    single = len(data)==1
    # Bring back the original main first, while the virtual screen remains available.
    try:
        setv(main['tag'], 'connected', 'on')
        if single:
            online=wait_for_display(main['tag'],'connected','on')
        else:
            time.sleep(2); online=get(main['tag'],'connected') == 'on'
        if not online and console_locked() is True:
            subprocess.run(['/usr/bin/caffeinate','-u','-t','3'], timeout=6, check=True)
            setv(main['tag'], 'connected', 'on')
            if single: online=wait_for_display(main['tag'],'connected','on')
            else: time.sleep(2); online=get(main['tag'],'connected') == 'on'
        if not online: raise RuntimeError('original main is offline')
        setv(main['tag'], 'main', 'on')
        if single:
            selected=wait_for_display(main['tag'],'main','true') or read_main_for_restore(main['tag'],True)=='true'
        else:
            time.sleep(2); selected=get(main['tag'],'main') == 'true'
        if not selected: raise RuntimeError('original main not selected')
        log('restore stage: original main online and verified')
        if len(data)>1:
            if 'priorMainProtection' not in main:
                prior=get(main['tag'],'protectAsMain')
                if prior not in ('on','off'): raise RuntimeError('cannot determine prior main protection')
                main['priorMainProtection']=prior
                save(data)
            if main['priorMainProtection']=='off' and get(main['tag'],'protectAsMain') != 'on':
                setv(main['tag'],'protectAsMain','on')
                if get(main['tag'],'protectAsMain') != 'on': raise RuntimeError('main protection did not activate')
    except Exception as e:
        log('early main restore failed; virtual and snapshot retained '+str(e)); return False
    # Connect the remaining displays only after the original main is confirmed.
    for d in data:
        if d is main: continue
        try:
            setv(d['tag'],'connected','on')
            if get(main['tag'],'main') != 'true': setv(main['tag'],'main','on')
        except Exception as e: ok=False; log('connect failed '+str(e))
    if len(data)>1:
        time.sleep(1)
        try:
            if get(main['tag'],'main') != 'true': setv(main['tag'],'main','on'); time.sleep(2)
            if get(main['tag'],'main') != 'true': raise RuntimeError('original main lost after reconnect')
            if any(get(d['tag'],'connected') != 'on' for d in data if d is not main): raise RuntimeError('secondary offline')
            log('restore stage: secondary connected and original main verified')
        except Exception as e: ok=False; log('main verification failed '+str(e))
    for d in data:
        try:
            if get(d['tag'],'connected') != 'on': ok=False; continue
            for k in ('rotation','resolution','hiDPI'):
                if get(d['tag'],k) != d[k]: setv(d['tag'],k,d[k]); time.sleep(1)
        except Exception as e: ok=False; log('mode restore failed '+str(e))
    for d in data:
        if d['main']=='true':
            try:
                if read_main_for_restore(d['tag'], single) != 'true': setv(d['tag'],'main','on'); time.sleep(2)
            except Exception as e: ok=False; log('main restore failed '+str(e))
    for d in data:
        try:
            if get(d['tag'],'placement') != d['placement']: setv(d['tag'],'placement',d['placement'])
        except Exception as e: ok=False; log('placement restore failed '+str(e))
    for d in data:
        try:
            if get(d['tag'],'connected') != 'on': ok=False
        except Exception: ok=False
    for d in data:
        for k in ('main','resolution','hiDPI','rotation','placement'):
            try:
                if (read_main_for_restore(d['tag'],single) if k=='main' else get(d['tag'],k)) != d[k]: ok=False; log('restore mismatch '+d['tag']+' '+k)
            except Exception: ok=False
    if ok:
        try:
            setv(VIRTUAL,'connected','off'); time.sleep(3)
            if read_main_for_restore(main['tag'],single) != 'true':
                setv(main['tag'],'main','on'); time.sleep(2)
            for d in data:
                if get(d['tag'],'placement') != d['placement']: setv(d['tag'],'placement',d['placement'])
            for d in data:
                for k in ('connected','main','resolution','hiDPI','rotation','placement'):
                    expected = 'on' if k=='connected' else d[k]
                    if (read_main_for_restore(d['tag'],single) if k=='main' else get(d['tag'],k)) != expected: ok=False; log('final mismatch '+d['tag']+' '+k)
            if ok: log('restore stage: virtual off and original main verified')
        except Exception as e: ok=False; log('final restore failed '+str(e))
    if ok:
        try:
            if main.get('priorMainProtection') == 'off':
                setv(main['tag'],'protectAsMain','off')
                if get(main['tag'],'protectAsMain') != 'off': raise RuntimeError('main protection did not restore')
        except Exception as e: ok=False; log('main protection cleanup failed '+str(e))
    if ok: STATE.unlink(missing_ok=True); log('physical displays restored')
    else: log('restore incomplete; virtual retained and snapshot preserved')
    return ok
def wait_for_display(tag, key, expected, timeout=8, interval=0.4, samples=1):
    deadline=time.monotonic()+timeout
    consecutive=0
    while True:
        remaining=deadline-time.monotonic()
        if remaining <= 0: return False
        try:
            consecutive = consecutive+1 if get(tag,key,timeout=remaining)==expected else 0
        except Exception: consecutive=0
        if consecutive >= samples: return True
        remaining=deadline-time.monotonic()
        if remaining <= 0: return False
        time.sleep(min(interval,remaining))

def inbound_checkpoint(attempts=3):
    for i in range(attempts):
        if PAUSE.exists(): return False
        p=probe()
        if is_inbound(p): return True
        if p.get('trusted') is True and p.get('controllers') == 0: return False
        if i+1 < attempts: time.sleep(0.5)
    return False

def connect():
    started=time.monotonic()
    data=snapshot()
    if not inbound_checkpoint(): raise EntryCancelled('incoming session no longer confirmed')
    save(data)
    log('entry snapshot saved: %.1fs' % (time.monotonic()-started))
    try:
        setv(VIRTUAL,'connected','on')
        if not wait_for_display(VIRTUAL,'connected','on'): raise RuntimeError('virtual display offline')
        if get(VIRTUAL,'resolution') != '2560x1440' or get(VIRTUAL,'hiDPI') != 'on':
            try: run('set', '-tagID='+VIRTUAL, '-resolution=2560x1440', '-hiDPI=on')
            except Exception as e: log('mode command returned error; verifying: '+str(e))
        if not wait_for_display(VIRTUAL,'resolution','2560x1440') or not wait_for_display(VIRTUAL,'hiDPI','on'): raise RuntimeError('virtual mode unavailable')
        log('entry virtual ready: %.1fs' % (time.monotonic()-started))
        setv(VIRTUAL,'main','on')
        if not wait_for_display(VIRTUAL,'main','true',samples=2): raise RuntimeError('virtual is not main')
        log('entry virtual main verified: %.1fs' % (time.monotonic()-started))
        for d in data:
            if not inbound_checkpoint(): raise RuntimeError('session paused or no longer confirmed')
            setv(d['tag'],'connected','off')
            if not wait_for_display(d['tag'],'connected','off'): raise RuntimeError('physical display did not disconnect')
            log('entry physical disconnected: %.1fs' % (time.monotonic()-started))
        log('remote virtual session active; entry duration %.1fs' % (time.monotonic()-started))
    except Exception:
        restore(); raise

def probe(open_ui=False):
    try:
        p=subprocess.run([str(D/'UUDisplayGuard.app/Contents/MacOS/UUDisplayGuard')] + (['--open'] if open_ui else []),capture_output=True,text=True,timeout=12,check=True)
        o=json.loads(p.stdout); return o
    except Exception as e: log('probe unavailable '+str(e)); return {}
def uu_display_assertion():
    try:
        p = subprocess.run(['/usr/bin/pmset', '-g', 'assertions'], capture_output=True, text=True, timeout=8, check=True)
        return any('UURemoteServer' in line and 'PreventUserIdleDisplaySleep' in line and 'UURemote Disable Display Sleep' in line for line in p.stdout.splitlines())
    except Exception as e:
        log('UU assertion unavailable '+str(e)); return None

def is_inbound(status):
    return status.get('trusted') is True and isinstance(status.get('controllers'), int) and not isinstance(status.get('controllers'), bool) and status['controllers'] > 0

def is_disconnected(status, saw_assertion, assertion):
    return status.get('trusted') is True and (status.get('controllers') == 0 or (status.get('overlay') is False and status.get('controllers') is None and saw_assertion and assertion is False))

def token_evidence(status, assertion, locked, last_outbound, last_at, now):
    return (locked is True and status.get('trusted') is True and status.get('overlay') is False
            and status.get('controllers') in (None, 0) and assertion is False
            and last_outbound is False and 0 <= now-last_at <= 30)

def token_final_valid(token, invalid, elapsed, final, locked, assertion):
    return (token and not invalid and 0 <= elapsed <= 60 and locked is True
            and final.get('trusted') is True and final.get('overlay') is False
            and final.get('controllers') in (None,0) and final.get('outbound') is not True and assertion is False)

def monitor_token(stop, invalid):
    while not stop.is_set():
        p=probe(); locked=console_locked()
        if locked is not True or p.get('trusted') is not True or is_inbound(p) or p.get('overlay') is True or p.get('outbound') is True or PAUSE.exists():
            invalid.set(); return
        stop.wait(2)

def sleep_after_disconnect(restored, status):
    if not restored or PAUSE.exists() or status.get('overlay') is not False or status.get('controllers') != 0 or status.get('outbound') is not False:
        log('display sleep skipped: recovery or disconnected state not confirmed')
        return False
    try:
        subprocess.run(['/usr/bin/pmset', 'displaysleepnow'], check=True, timeout=10)
        log('displays sleeping after UU disconnect')
        return True
    except Exception as e:
        log('display sleep failed '+str(e)); return False

def should_refresh_hidden(status, has_session, unknown_count, last_refresh, now, assertion=None):
    if status.get('trusted') is not True or status.get('controllers') is not None:
        return False
    candidate = has_session or status.get('overlay') is True or assertion is True
    return candidate and unknown_count >= 3 and now - last_refresh >= 60

def entry_sample(count, started, status, assertion, now, ttl=10):
    if count and (now - started > ttl or now < started): count, started = 0, 0
    if status.get('trusted') is not True: return 0, 0
    if is_inbound(status): return count + 1, started if count else now
    if status.get('controllers') == 0 or status.get('outbound') is True: return 0, 0
    if status.get('controllers') is None and (status.get('overlay') is True or assertion is True): return count, started
    return 0, 0

def should_refresh_early(status, has_session, count, started, last_refresh, now, assertion):
    return (not has_session and count > 0 and 0 <= now-started <= 10
            and status.get('trusted') is True and status.get('controllers') is None
            and status.get('outbound') is not True and now-last_refresh >= 60
            and (status.get('overlay') is True or assertion is True))

def publish_status(status, phase):
    try:
        data={'updatedAt':time.time(),'trusted':status.get('trusted'),'controllers':status.get('controllers'),
              'outbound':status.get('outbound'),'overlay':status.get('overlay'),'phase':phase,
              'reason': (REASON.read_text().strip() if phase=='paused' and REASON.exists() else None)}
        names=status.get('controllerNames')
        if isinstance(names,list) and all(isinstance(x,str) and len(x)<=120 for x in names):
            data['controllerNames']=names[:16]
        temp=STATUS.with_suffix('.tmp')
        temp.write_text(json.dumps(data)); os.replace(temp,STATUS)
    except Exception:
        pass  # Monitoring must never prevent display recovery.

def pause_for_failure(reason):
    try: REASON.write_text(reason)
    except OSError: pass
    PAUSE.touch()

def clear_failure_reason():
    try: REASON.unlink(missing_ok=True)
    except OSError: pass

def clear_fault_pause_after_recovery(recovered):
    try:
        if recovered and not STATE.exists() and REASON.read_text().strip() == 'restore_failed' and not MANUAL.exists():
            PAUSE.unlink(missing_ok=True)
            if MANUAL.exists():
                PAUSE.touch()  # A manual request racing the clear wins.
                return
            clear_failure_reason()
            log('automatic recovery completed; fault pause cleared')
    except OSError:
        pass

def main():
    D.mkdir(parents=True, exist_ok=True)
    if len(sys.argv)>1 and sys.argv[1]=='resume':
        with LOCK.open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            MANUAL.unlink(missing_ok=True); PAUSE.unlink(missing_ok=True); clear_failure_reason()
        return 0
    if len(sys.argv)>1 and sys.argv[1]=='restore':
        if '--watchdog' not in sys.argv: MANUAL.touch()
        PAUSE.touch()
        with LOCK.open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            if '--watchdog' not in sys.argv:
                MANUAL.touch(); PAUSE.touch()
            clear_failure_reason()
            if restore(): return 0
            pause_for_failure('restore_failed')
            return 1
    if MANUAL.exists():
        PAUSE.touch()  # A pending manual request survives a restart.
    elif PAUSE.exists() and (not REASON.exists() or REASON.read_text().strip() != 'restore_failed'):
        MANUAL.touch()  # Preserve legacy user pauses across upgrade.
    # Heartbeat must begin before startup recovery, which can take minutes.
    def beat():
        while True:
            HEART.touch(); time.sleep(5)
    HEART.touch()
    threading.Thread(target=beat, daemon=True).start()
    with LOCK.open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if STATE.exists():
            publish_status({}, 'restoring')
            log('recovering unfinished session')
            recovered=restore()
            if not recovered:
                pause_for_failure('restore_failed')
            else:
                clear_fault_pause_after_recovery(recovered)
    active=0; active_since=0; inactive=0; unknown=0; retry_entry_at=0; last_probe=None; saw_assertion=False; last_refresh=0; last_early_refresh=0; last_outbound=None; last_outbound_at=0
    while True:
        if PAUSE.exists():
            publish_status({}, 'paused')
            saw_assertion=False; unknown=0; active=0; active_since=0; last_outbound=None; last_outbound_at=0
            if STATE.exists():
                with LOCK.open('a') as lock:
                    fcntl.flock(lock, fcntl.LOCK_EX)
                    recovered=restore()
                    clear_fault_pause_after_recovery(recovered)
            time.sleep(3); continue
        clear_failure_reason()
        p=probe(); sampled_assertion=None
        if p.get('controllers') is None:
            unknown+=1
            now=time.monotonic()
            if p.get('trusted') is True and active and p.get('overlay') is not True: sampled_assertion=uu_display_assertion()
            if should_refresh_early(p, STATE.exists(), active, active_since, last_early_refresh, now, sampled_assertion):
                last_early_refresh=now
                log('entry early UI refresh requested')
                p=probe(open_ui=True); unknown=0; last_refresh=now
                log('entry early UI refresh result trusted=%s controllers=%s' % (p.get('trusted'),p.get('controllers')))
            candidate_assertion = uu_display_assertion() if p.get('trusted') is True and not STATE.exists() and p.get('overlay') is not True and unknown >= 3 and time.monotonic() - last_refresh >= 60 else None
            if should_refresh_hidden(p, STATE.exists(), unknown, last_refresh, time.monotonic(), candidate_assertion):
                last_refresh=time.monotonic()
                log('UI refresh requested')
                p=probe(open_ui=True); unknown=0
                log('UI refresh result trusted=%s controllers=%s' % (p.get('trusted'),p.get('controllers')))
        else: unknown=0
        if STATE.exists() and p.get('trusted') is True and isinstance(p.get('outbound'), bool):
            last_outbound=p['outbound']; last_outbound_at=time.monotonic()
        status=(p.get('trusted'), p.get('overlay'), p.get('controllers'))
        if status != last_probe:
            log('UU status trusted=%s overlay=%s controllers=%s' % status); last_probe=status
        assertion=uu_display_assertion() if STATE.exists() or p.get('overlay') is True or (isinstance(p.get('controllers'), int) and p['controllers'] > 0) else sampled_assertion
        if assertion is True: saw_assertion=True
        publish_status(p, 'active' if STATE.exists() else 'waiting')
        positive=is_inbound(p)
        negative=is_disconnected(p, saw_assertion, assertion)
        active, active_since=entry_sample(active, active_since, p, assertion, time.monotonic())
        if positive: inactive=0
        elif negative: inactive+=1; retry_entry_at=0
        else: inactive=0
        try:
            if positive and active>=3 and not STATE.exists() and time.monotonic()>=retry_entry_at:
                log('entry incoming confirmed')
                with LOCK.open('a') as lock:
                    fcntl.flock(lock, fcntl.LOCK_EX)
                    if not PAUSE.exists() and not STATE.exists():
                        publish_status(p, 'connecting'); connect()
                active=0; active_since=0
            if inactive>=5 and STATE.exists():
                with LOCK.open('a') as lock:
                    fcntl.flock(lock, fcntl.LOCK_EX)
                    if STATE.exists():
                        token_start=time.monotonic()
                        token=token_evidence(p, assertion, console_locked(), last_outbound, last_outbound_at, token_start)
                        token_stop=threading.Event(); token_invalid=threading.Event()
                        token_thread=None
                        if token:
                            token_thread=threading.Thread(target=monitor_token,args=(token_stop,token_invalid),daemon=True); token_thread.start()
                        publish_status(p, 'restoring')
                        restored = restore()
                        token_stop.set()
                        if token_thread:
                            token_thread.join(timeout=15)
                            if token_thread.is_alive(): token_invalid.set()
                        final=probe()
                        if final.get('outbound') is None: final=probe(open_ui=True)
                        final_assertion=uu_display_assertion()
                        if final.get('outbound') is None:
                            now=time.monotonic(); locked=console_locked()
                            eligible=token_final_valid(token, token_invalid.is_set(), now-token_start, final, locked, final_assertion) if token else recent_outbound_fallback(final, final_assertion, locked, last_outbound, last_outbound_at, now)
                            log('sleep fallback: locked=%s outbound=%s age=%.1fs assertion=%s eligible=%s' % (locked, last_outbound, now-last_outbound_at if last_outbound_at else -1, final_assertion, eligible))
                            if eligible: final['outbound']=False
                        if final_assertion is False and is_disconnected(final, saw_assertion, final_assertion):
                            final['controllers']=0
                            sleep_after_disconnect(restored, final)
                        else: log('display sleep skipped: UU state not confirmed disconnected')
                        if restored and not STATE.exists():
                            saw_assertion=False; last_outbound=None; last_outbound_at=0
                inactive=0
        except EntryCancelled as e:
            log('entry cancelled before display changes: '+str(e)); active=0; retry_entry_at=0
        except SnapshotUnavailable as e:
            log('entry precheck deferred: '+str(e)); retry_entry_at=time.monotonic()+15; active=0
        except Exception as e:
            log('transition error '+str(e))
            pause_for_failure('transition_failed')
        time.sleep(0.4 if 0 < active < 3 else 2)
if __name__ == '__main__': sys.exit(main() or 0)
