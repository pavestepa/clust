"""Materialize the same modules as lab.assembled, C6 smoke and the P14 selector."""
import json
from pathlib import Path
import subprocess as sp
import sys
from corpus import LAB, WORK, inventory

sys.path.insert(0,str(LAB.resolve()))
from p14_calibrate import render

WORK.mkdir(exist_ok=True,parents=True)
sp.run([sys.executable,'compiler/bundle.py','--check','--stage',WORK/'package'],check=True)
root = Path('target/puro-compiler')
todo = Path('performance/todo')
main = (todo/'clust/main.cl').read_text()
router = (todo/'clust/postgres.cl').read_text()
postgres = main[:main.index('// A record holds')] + router + '\n' + main[main.index('fn readHeader'):]
pg = todo/'async_pg'
http = 'use core.http.{bodyLengthPrefix, findByte, decimal, responseHead};\n'
http += (pg/'codec.cl').read_text().replace('todoCodec','nativePuroCodec')
http += (pg/'http.cl').read_text().replace('todoHttp','nativePuroHttp')
model = Path('performance/results/2026-12-17/puro-compiler/p14/model.json')
selector = render(json.loads(model.read_text())['model'])
for rel, source in [('assembled/postgres.cl',postgres), ('assembled/native-http.cl',http),
                    ('p14/select.cl',selector)]:
    path = root/rel
    path.parent.mkdir(parents=True,exist_ok=True)
    if path.exists():
        assert path.read_text()==source, path
    else:
        path.write_text(source)
print(len(list(inventory())), 'inputs ready')
