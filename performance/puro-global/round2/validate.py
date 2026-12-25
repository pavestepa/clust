"""Check the frozen native compiler against the CLI after Rust frame alignment."""
import json
import sys
import subprocess as sp
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from compare import ENV, OUT, PERF, digest
from audit import emit
from handlers import main as handlers


def main():
    current = PERF.parent/'target/release/clust'
    assert current.read_bytes()==(OUT/'aligned/clust').read_bytes()
    handlers(['g0','verified','r2','aligned'], 'r2handlers')
    records = []
    for case in read_audit():
        src = PERF.parent/case['name']
        check, mode = case['check'], case['mode']
        status, ir, diagnostic = emit('aligned', src, mode, check)
        assert [status, ir, diagnostic] == [case[k] for k in ('status','ir','diagnostic')], case
    for name in ('frame40','frame56','frame57','frame58','bigframe',
                 'clust_continuations','clust_continuations_resources'):
        example = name.startswith('clust_')
        src = PERF.parent/'examples'/name/'main.cl' if example else OUT/(name+'.cl')
        for checks in ('on','off'):
            result = {}
            flags = [src, '--release','--overflow-checks='+checks]
            for stage in ('verified','r2','aligned','rust'):
                tool = current if stage=='rust' else OUT/stage/'clust'
                args = flags + (['--by-rust-compile'] if stage=='rust' else [])
                runtime = 'verified' if stage=='verified' else 'r2'
                env = dict(ENV, CLUST_PURO='optimize', CLUST_RUNTIME_LIB=str(OUT/runtime/'libclust_runtime.a'))
                emission = sp.run([tool,'emit-llvm',*args],capture_output=True,env=env,check=True)
                output = sp.run([tool,'run',*args],capture_output=True,env=env,timeout=60,check=True)
                result[stage] = dict(ir=digest(emission.stdout),stdout=output.stdout.decode(),stderr=output.stderr.decode())
            assert result['r2']==result['aligned']==result['rust'], (name,checks,result)
            for field in ('stdout','stderr'):
                assert result['verified'][field]==result['r2'][field], (name,checks,result)
            records.append(dict(name=name, checks=checks, results=result))
            print(name, checks, 'ok', flush=True)
    (OUT/'r2parity.json').write_text(json.dumps(dict(compiler=digest(current.read_bytes()),
                                            checked=len(read_audit()),records=records),indent=1)+'\n')


def read_audit():
    return json.loads((OUT/'r2audit.json').read_text())


if __name__=='__main__':
    assert __debug__
    main()
