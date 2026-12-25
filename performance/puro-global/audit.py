"""Cross-check application emission, rejection diagnostics and host rewrites."""
import json
import subprocess as sp
from compare import ENV, OUT, PERF, digest

ROOT = PERF.parent


def emit(stage, src, mode, check):
    p = sp.run([OUT/stage/'clust','emit-llvm',src,'--release','--overflow-checks='+check],
               capture_output=True,env=dict(ENV, CLUST_PURO=mode,CLUST_CARGO='/missing',
                                           CLUST_RUSTC='/missing'),timeout=90)
    assert p.returncode >= 0
    return (p.returncode,digest(p.stdout),p.stderr.decode().replace(str(ROOT),'$ROOT'))


def main():
    rows = []
    inputs = sorted((ROOT/'examples').glob('*/main.cl')) + sorted((PERF/'bench').glob('*.cl'))
    inputs += [OUT/(n+'.cl') for n in ('forward','relayed','wide33','wide64','wide65','pair','pair64','windows13','late128')]
    for check in ('on','off'):
        for src in inputs:
            name = str(src.relative_to(ROOT))
            off = emit('verified',src,'off',check)
            analysis = emit('verified',src,'analyze',check)
            assert off == analysis, (name,check,'analysis')
            for mode in ('off','optimize'):
                plain = emit('final',src,mode,check)
                reviewed = off if mode=='off' else emit('verified',src,mode,check)
                assert plain == reviewed, (name,check,'host rewrite')
                old = emit('g0',src,mode,check)
                assert old[::2] == reviewed[::2], (name,check,mode,old,reviewed)
                rows.append(dict(input=name, checks=check, mode=mode, status=reviewed[0],
                                 ir=reviewed[1], previous=old[1], error=reviewed[2]))
        print(check,'inputs',len(inputs),'rejections',sum(r['status']!=0 and r['checks']==check for r in rows),flush=True)
    (OUT/'audit.json').write_text(json.dumps(rows,indent=1)+'\n')

if __name__=='__main__':
    main()
