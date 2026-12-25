"""Compare the actual Cargo-generated HTTP and codec inputs across research stages."""
import json
from compare import OUT, ENV, run, digest


def main(stages=None, label='handlers'):
    report = {}
    if stages is None:
        stages = ['g0','fixed','g2','g3','g4','g5','g6','g7','g8','final','verified']
    for name in ['nativePuro','nativeColi','puro','coli']:
        [src] = (OUT/'pairs/release/build').rglob('out/'+name+'.cl')
        mode = 'optimize' if name.lower().endswith('puro') else 'off'
        env = dict(ENV, CLUST_PURO=mode, CLUST_RUSTC='/missing', CLUST_CARGO='/missing')
        ir = src.with_suffix('.ll').read_bytes()
        hashes = {}
        for stage in stages:
            cmd = [OUT/stage/'clust','emit-llvm',src,'--release','--overflow-checks=on']
            result = run(cmd,env=env)
            assert result.stdout==ir, (stage,name)
            hashes[stage] = digest(result.stdout)
        print(name, digest(ir), flush=True)
        report[name] = dict(source=digest(src.read_bytes()), mode=mode, hashes=hashes)
    (OUT/(label+'.json')).write_text(json.dumps(report,indent=1)+'\n')


if __name__=='__main__':
    main()
