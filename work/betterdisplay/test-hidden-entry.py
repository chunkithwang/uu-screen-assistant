import importlib.util
s=importlib.util.spec_from_file_location('guard','work/betterdisplay/guard.py');g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
hidden={'trusted':True,'overlay':True,'controllers':None}
assert g.should_refresh_hidden(hidden,False,3,0,100)
assert not g.is_inbound(hidden)
assert g.is_inbound({'trusted':True,'overlay':True,'controllers':1})
assert not g.is_inbound({'trusted':True,'overlay':True,'controllers':0,'outbound':True})
assert not g.should_refresh_hidden(hidden,False,3,90,100)
assert not g.should_refresh_hidden({'trusted':False,'overlay':True,'controllers':None},False,3,0,100)
assert not g.should_refresh_hidden({'trusted':True,'overlay':False,'controllers':None},False,3,0,100)
assert g.should_refresh_hidden({'trusted':True,'overlay':False,'controllers':None},True,3,0,100)
print('hidden entry safeguards passed')

no_overlay={'trusted':True,'overlay':False,'controllers':None}
assert g.should_refresh_hidden(no_overlay,False,3,0,100,True)
assert not g.should_refresh_hidden(no_overlay,False,3,0,100,False)
assert not g.should_refresh_hidden(no_overlay,False,3,0,100,None)
assert not g.is_inbound(no_overlay)
print('assertion candidate safeguards passed')
