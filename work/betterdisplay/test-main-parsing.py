import importlib.util
from pathlib import Path
from unittest.mock import patch
s = importlib.util.spec_from_file_location('guard', Path(__file__).with_name('guard.py'))
g = importlib.util.module_from_spec(s); s.loader.exec_module(g)
for raw, expected in [('on','true'),('off','false'),('true','true'),('false','false'),('on,on','true'),('true,on','true'),('off,false','false'),('on,off',None),('true,false',None),('',None),('on,unknown',None),('not on',None)]:
    with patch.object(g,'run',return_value=raw): assert g.get('36','main') == expected, (raw, expected)
with patch.object(g,'run',side_effect=['on','true,on']):
    assert g.wait_for_display('36','main','true',timeout=2,interval=0,samples=2)
print('main parsing and virtual readiness passed')
