import importlib.util
from pathlib import Path
s=importlib.util.spec_from_file_location('candidate',Path(__file__).with_name('guard.py'))
g=importlib.util.module_from_spec(s); s.loader.exec_module(g)
pos={'trusted':True,'controllers':1,'overlay':True,'outbound':False}
unknown={'trusted':True,'controllers':None,'overlay':True,'outbound':None}
zero={'trusted':True,'controllers':0,'overlay':True,'outbound':True}
assert g.entry_sample(0,0,unknown,True,1)==(0,0)
c,t=g.entry_sample(0,0,pos,True,1); assert (c,t)==(1,1)
c,t=g.entry_sample(c,t,unknown,True,2); assert (c,t)==(1,1)
c,t=g.entry_sample(c,t,pos,True,3); assert (c,t)==(2,1)
c,t=g.entry_sample(c,t,pos,True,4); assert (c,t)==(3,1) and g.is_inbound(pos)
assert g.entry_sample(2,1,zero,True,2)==(0,0)
assert g.entry_sample(2,1,{'trusted':False,'controllers':None,'overlay':True},True,2)==(0,0)
assert g.entry_sample(2,1,unknown,True,12)==(0,0)
assert g.entry_sample(2,1,{'trusted':True,'controllers':None,'overlay':False},False,2)==(0,0)
assert g.entry_sample(2,1,{'trusted':True,'controllers':None,'overlay':True,'outbound':True},True,2)==(0,0)
print('bounded independent positive sampling safeguards passed')
assert g.should_refresh_early(unknown,False,1,100,0,101,True)
assert not g.should_refresh_early(unknown,False,1,100,101,102,True)
assert not g.should_refresh_early(unknown,False,1,100,0,111,True)
assert not g.should_refresh_early(dict(unknown,outbound=True),False,1,100,0,101,True)
assert not g.should_refresh_early(dict(unknown,trusted=False),False,1,100,0,101,True)
assert not g.should_refresh_early(pos,False,1,100,0,101,True)
assert not g.should_refresh_early(unknown,False,0,0,0,101,True)
assert g.entry_sample(1,100,dict(unknown,overlay=False),True,101)==(1,100)
print('early refresh throttling and assertion-only evidence passed')
