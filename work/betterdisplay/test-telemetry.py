import importlib.util,json,tempfile
from pathlib import Path
s=importlib.util.spec_from_file_location('g','work/betterdisplay/guard.py');g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
with tempfile.TemporaryDirectory() as d:
 g.STATUS=Path(d)/'status.json';g.publish_status({'trusted':True,'controllers':1,'outbound':False,'overlay':True,'controllerNames':['iPhone 16 Pro']},'connecting')
 data=json.loads(g.STATUS.read_text());assert data['trusted'] is True and data['controllers']==1 and data['outbound'] is False and data['phase']=='connecting' and data['controllerNames']==['iPhone 16 Pro']
 g.publish_status({},'paused');data=json.loads(g.STATUS.read_text());assert data['phase']=='paused' and data['controllers'] is None
 g.STATUS=Path(d)/'missing'/'status.json';g.publish_status({},'waiting')
print('atomic status publication and failure isolation passed')
