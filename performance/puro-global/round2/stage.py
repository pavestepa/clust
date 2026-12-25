"""Build and measure one standalone research compiler from a private snapshot."""
import os
import sys
import subprocess as sp
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from compare import OUT, ENV, PERF, run


def build(name):
    d = OUT/name
    d.mkdir(exist_ok=True)
    package = d/'package'
    source = Path(os.environ.get('CLUST_STAGE_SOURCE', PERF.parent))
    run(['python3', source/'compiler/bundle.py','--check','--stage',package])
    with (d/'driver.ll').open('wb') as f:
        sp.run([OUT/'verified/clust','emit-llvm',package/'driver.cl','--release'],env=ENV,stdout=f,check=True)
    sp.run(['clang','-Wno-override-module','-O0',d/'driver.ll',source/'compiler/io.c','-o',d/'clust'],check=True)


if __name__=='__main__':
    name, previous, *cases = sys.argv[1:]
    assert name.startswith('r2') and name.isalnum()
    build(name)
    if cases:
        sp.run([sys.executable,'-B',PERF/'puro-global/compare.py',name,'--reference',previous,
                '--modes','verified:off',previous,name,'--cases',*cases,
                *(['--run-only'] if name in ('r2g5','r2g7') else [])],check=True)
