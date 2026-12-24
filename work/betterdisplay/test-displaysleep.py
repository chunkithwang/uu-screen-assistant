import importlib.util
from unittest.mock import patch
spec=importlib.util.spec_from_file_location('guard','work/betterdisplay/guard.py')
g=importlib.util.module_from_spec(spec); spec.loader.exec_module(g)
with patch.object(g, 'log'), patch.object(g.PAUSE.__class__, 'exists', return_value=False), patch.object(g.subprocess, 'run') as run:
    assert not g.sleep_after_disconnect(False, {'overlay':False,'controllers':0,'outbound':False}); assert run.call_count == 0
    assert not g.sleep_after_disconnect(True, {'overlay':True,'controllers':1}); assert run.call_count == 0
    assert not g.sleep_after_disconnect(True, {'overlay':False,'controllers':None}); assert run.call_count == 0
    assert not g.sleep_after_disconnect(True, {}); assert run.call_count == 0
    assert g.sleep_after_disconnect(True, {'overlay':False,'controllers':0,'outbound':False}); run.assert_called_once_with(['/usr/bin/pmset','displaysleepnow'],check=True,timeout=10)
print('display-sleep decision tests passed')

assert g.is_disconnected({'trusted':True,'overlay':False,'controllers':None}, True, False)
assert not g.is_disconnected({'trusted':True,'overlay':False,'controllers':None}, False, False)
assert not g.is_disconnected({'trusted':True,'overlay':False,'controllers':None}, True, None)
assert not g.is_disconnected({'trusted':True,'overlay':True,'controllers':None}, True, False)
assert not g.is_disconnected({'trusted':True,'overlay':False,'controllers':1}, True, False)
print('disconnect evidence tests passed')

with patch.object(g, 'log'), patch.object(g.PAUSE.__class__, 'exists', return_value=False), patch.object(g.subprocess, 'run') as run:
    assert not g.sleep_after_disconnect(True, {'overlay':False,'controllers':0,'outbound':True})
    assert not g.sleep_after_disconnect(True, {'overlay':False,'controllers':0})
    run.assert_not_called()
print('outbound sleep safeguards passed')

assert g.is_disconnected({'trusted':True,'overlay':True,'controllers':0,'outbound':True}, True, True)
assert not g.is_disconnected({'trusted':False,'overlay':False,'controllers':0}, True, False)
print('mixed disconnect safeguards passed')
f={'trusted':True,'overlay':False,'controllers':None,'outbound':None}
assert g.recent_outbound_fallback(f,False,True,False,100,130)
assert not g.recent_outbound_fallback(f,False,True,False,100,130.01)
assert not g.recent_outbound_fallback(f,False,True,True,100,101)
assert not g.recent_outbound_fallback(f,False,True,None,0,1)
assert not g.recent_outbound_fallback(f,False,False,False,100,101)
assert not g.recent_outbound_fallback(f,None,True,False,100,101)
assert not g.recent_outbound_fallback(dict(f,controllers=1),False,True,False,100,101)
assert not g.recent_outbound_fallback(dict(f,overlay=True),False,True,False,100,101)
print('locked-session fallback safety tests passed')
t={'trusted':True,'overlay':False,'controllers':None}
assert g.token_evidence(t,False,True,False,100,129)
assert not g.token_evidence(t,False,True,False,100,131)
assert not g.token_evidence(t,False,True,True,100,101)
assert not g.token_evidence(t,False,False,False,100,101)
assert not g.token_evidence(dict(t,controllers=1),False,True,False,100,101)
assert not g.token_evidence(t,None,True,False,100,101)
print('one-shot evidence tests passed')
assert g.token_final_valid(True,False,50,t,True,False)
assert not g.token_final_valid(True,False,61,t,True,False)
assert not g.token_final_valid(True,True,50,t,True,False)
assert not g.token_final_valid(True,False,50,t,False,False)
assert not g.token_final_valid(True,False,50,dict(t,controllers=1),True,False)
assert not g.token_final_valid(True,False,50,dict(t,outbound=True),True,False)
assert not g.token_final_valid(False,False,50,t,True,False)
print('one-shot completion safety tests passed')
