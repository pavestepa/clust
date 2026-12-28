"""One diagnostic self-emission per stage. Keep separate from paired CPU timings."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess as sp
import sys
import tempfile
import time

from semantic import OUT, ROOT, digest


def main(baseline, compiler, early=False, symbolic=False):
    source = OUT/'self-input'
    sp.run([sys.executable,'-B','compiler/bundle.py','--check','--stage',source],cwd=ROOT,check=True)
    inputs = sorted(source.glob('*.cl'))
    inventory = ''.join(p.name+' '+digest(p)+'\n' for p in inputs)
    result = dict(complete=False, source=hashlib.sha256(inventory.encode()).hexdigest(),
                  files=len(inputs),compiler=digest(compiler),baseline=digest(baseline),
                  script=digest(Path(__file__)),samples={})
    env = {k:v for k,v in os.environ.items() if not k.startswith('CLUST_')}
    env.update(CLUST_CARGO='/missing',CLUST_RUSTC='/missing')
    stages = ['s6','u0','u1','u2','u3'] if early else [f's{i}' for i in range(7)]
    name = 'universal-self.json' if early else 'semantic-self.json'
    if symbolic:
        stages = ['u3','v0','v1','v2','v3']
        name = 'symbolic-self.json'
    for stage in ['baseline','default',*stages]:
        cmd = [baseline if stage=='baseline' else compiler,'emit-llvm',source/'driver.cl',
               '--release','--overflow-checks=on']
        settings = dict(env,CLUST_SEMANTIC=stage) if stage in stages else env
        with tempfile.TemporaryFile(dir=OUT) as dest:
            start = time.monotonic_ns()
            with sp.Popen(cmd,stdout=dest,cwd=ROOT,env=settings) as child:
                _,status,usage = os.wait4(child.pid,0)
                ns = time.monotonic_ns()-start
                child.returncode = os.waitstatus_to_exitcode(status)
                if child.returncode:
                    raise sp.CalledProcessError(child.returncode,cmd)
            size = dest.tell()
            dest.seek(0)
            h = hashlib.sha256()
            if symbolic and stage=='v3':
                with (OUT/'self-v3.ll').open('wb') as copy:
                    for chunk in iter(lambda:dest.read(1<<20),b''):
                        h.update(chunk)
                        copy.write(chunk)
            else:
                for chunk in iter(lambda:dest.read(1<<20),b''):
                    h.update(chunk)
        row = dict(ns=ns,rss_bytes=usage.ru_maxrss,cpu_us=round(1e6*(usage.ru_utime+usage.ru_stime)),
                   ir_bytes=size,ir=h.hexdigest())
        if size==0 or (stage in ('default','s0') and row['ir']!=result['samples']['baseline']['ir']):
            raise RuntimeError(f'Unexpected compiler emission in {stage}')
        print(stage,round(ns/1e9,3),round(row['rss_bytes']/2**20,2),row['ir'][:10],flush=True)
        result['samples'][stage] = row
        result['complete'] = stage==stages[-1]
        (OUT/name).write_text(json.dumps(result,indent=2)+'\n')


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--compiler',type=Path,default=ROOT/'target/release/clust')
    parser.add_argument('--baseline',type=Path,default=OUT/'baseline')
    group = parser.add_mutually_exclusive_group()
    group.add_argument('--early',action='store_true')
    group.add_argument('--symbolic',action='store_true')
    args = parser.parse_args()
    main(args.baseline.resolve(),args.compiler.resolve(),args.early,args.symbolic)
