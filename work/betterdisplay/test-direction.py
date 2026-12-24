import importlib.util
s=importlib.util.spec_from_file_location('guard','work/betterdisplay/guard.py'); g=importlib.util.module_from_spec(s); s.loader.exec_module(g)
assert g.is_inbound({'trusted':True,'controllers':1,'overlay':False})
assert g.is_inbound({'trusted':True,'controllers':2,'overlay':True})
assert not g.is_inbound({'trusted':True,'controllers':0,'overlay':True})
assert not g.is_inbound({'trusted':True,'controllers':None,'overlay':True})
assert not g.is_inbound({'trusted':False,'controllers':1,'overlay':True})
assert not g.is_inbound({})
print('inbound direction tests passed')
