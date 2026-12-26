"""Audit ordinary sources with the release CLI outside the timing runs."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess as sp

from semantic import ARCHIVE, OUT, ROOT, digest


def check(compiler, baseline):
    corpus = ARCHIVE/'puro-trials/default-emission.json'
    suite = json.loads(corpus.read_text())['programs']
    env = {k:v for k,v in os.environ.items() if not k.startswith('CLUST_')}
    env.update(CLUST_CARGO='/missing',CLUST_RUSTC='/missing')
    inputs = {}
    rejected = 0
    changes = []
    for name,old in suite.items():
        if digest(ROOT/name)!=old['source']:
            raise ValueError(f'Updated input {name}')
        def run(binary, stage):
            result = sp.run([binary,'emit-llvm',name,'--release','--overflow-checks=on'],
                            capture_output=True,timeout=60,cwd=ROOT,
                            env=dict(env,CLUST_SEMANTIC=stage) if stage else env)
            if result.returncode not in (0,1):
                raise ValueError(f'Abnormal exit in {name}')
            return dict(status=result.returncode,ir=sha256(result.stdout).hexdigest(),
                        diagnostics=sha256(result.stderr).hexdigest())
        ref = run(baseline,None)
        for stage in (None,'s0'):
            if run(compiler,stage)!=ref:
                raise ValueError(f'Changed default or S0 output in {name}')
        result = run(compiler,'s6')
        if result['status']!=ref['status'] or result['diagnostics']!=ref['diagnostics']:
            raise ValueError(f'Changed acceptance or diagnostics in {name}')
        if ref['status']:
            rejected += 1
        if result!=ref:
            if ref['status']:
                raise ValueError(f'Changed rejection in {name}')
            changes.append(name)
        inputs[name] = dict(source=old['source'],baseline=ref,s6=result)
    data = dict(compiler=digest(compiler),baseline=digest(baseline),script=digest(Path(__file__)),
                inventory=digest(corpus),rejected=rejected,changes=changes,inputs=inputs)
    (OUT/'parity.json').write_text(json.dumps(data,indent=2)+'\n')
    print(len(inputs),'inputs,',rejected,'rejections, changed S6 IR',changes)


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--compiler',type=Path,default=ROOT/'target/release/clust')
    parser.add_argument('--baseline',type=Path,default=OUT/'baseline')
    args = parser.parse_args()
    check(args.compiler.resolve(),args.baseline.resolve())
