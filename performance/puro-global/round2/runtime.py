"""Measure an independent two-lane shared cell prototype in a private runtime."""
import json
from pathlib import Path
import subprocess as sp
import sys
import shutil
import tempfile
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from compare import OUT, ENV, PERF, run, schedule, timed, compare, digest

LAB = OUT/'round2'


def measure(name, previous, trial):
    result = {}
    for stem in ('pair64','pair','triple'):
        src = OUT/(stem+'.cl')
        if stem=='triple':
            code = (OUT/'pair64.cl').read_text().replace('b:u64','b:u64,c:u64').replace('b:0u64','b:0u64,c:0u64')
            src.write_text(code)
        programs = {}
        for variant,lib in [('before',previous),('after',trial)]:
            exe = LAB/(stem+variant)
            run([OUT/'verified/clust','build',src,'--release','--overflow-checks=on','-o',exe],
                env=dict(ENV, CLUST_PURO='optimize',CLUST_RUNTIME_LIB=str(lib)))
            programs[variant]=exe
        for workers in (1,2,4):
            env = dict(ENV,CLUST_WORKERS=str(workers))
            samples = {k:dict(run=[], binary=digest(exe.read_bytes())) for k,exe in programs.items()}
            for i,stage in schedule(list(programs),24):
                row=timed([programs[stage]],b'',b'1000000\n',env)
                if i:
                    samples[stage]['run'].append(row)
            compare(samples,'before')
            result[stem+'-'+str(workers)]=samples
            print(stem,workers,samples['after']['run_ms_ratio'],flush=True)
    (OUT/(name+'.json')).write_text(json.dumps(result,indent=1)+'\n')


if __name__=='__main__':
    LAB.mkdir(exist_ok=True,parents=True)
    with tempfile.TemporaryDirectory(dir=LAB) as d:
        folder = Path(d)
        archive = run(['git','archive','151c450']).stdout
        run(['tar','-xf','-','-C',folder],input=archive)
        cmd = ['cargo','build','--locked','--offline','--release','-p','clust-runtime']
        lib = folder/'target/release/libclust_runtime.a'
        sp.run(cmd,cwd=folder,env=ENV,check=True)
        prior = LAB/'base-runtime.a'
        shutil.copy2(lib,prior)
        shutil.copy2(PERF.parent/'runtime/src/shared.rs',folder/'runtime/src/shared.rs')
        sp.run(['cargo','test','--locked','--offline','--release','-p','clust-runtime','--lib','shared::'],
               cwd=folder,env=ENV,check=True)
        sp.run(cmd,cwd=folder,env=ENV,check=True)
        measure('r2g8',prior,lib)
