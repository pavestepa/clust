"""Measure one emission of the same compiler package per host."""
import json
import os
from pathlib import Path
import subprocess as sp
import sys
import time
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from compare import OUT, ENV, digest

LAB = OUT/'round2'


def sample(stage, suffix=''):
    ir = LAB/(stage+'.ll')
    cmd = [OUT/stage/'clust','emit-llvm','target/puro-global/round2/self-src/driver.cl','--release']
    with ir.open('wb') as output:
        start = time.perf_counter_ns()
        with sp.Popen(cmd,stdout=output,env=ENV) as p:
            _,status,rusage = os.wait4(p.pid,0)
            p.returncode = os.waitstatus_to_exitcode(status)
            elapsed = time.perf_counter_ns()-start
            assert p.returncode==0
    data = dict(stage=stage, wall_ms=elapsed/1e6, peak_rss_bytes=rusage.ru_maxrss,
                user_s=rusage.ru_utime, bytes=ir.stat().st_size, sha256=digest(ir.read_bytes()))
    print(data,flush=True)
    (OUT/('r2self-'+stage+suffix+'.json')).write_text(json.dumps(data,indent=2)+'\n')


if __name__=='__main__':
    for arg in sys.argv[1:]:
        name, _, suffix = arg.partition('-')
        assert name in ('verified','r2') and suffix in ('','2','3')
        sample(name, '-'+suffix if suffix else '')
