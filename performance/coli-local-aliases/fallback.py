"""Check the four native lowering gaps (including their documentation copies)."""
import json
from pathlib import Path
from corpus import WORK, OUT, run, digest, order

out = WORK/'fallback'
out.mkdir(exist_ok=True)
(out/'sample.txt').write_bytes(b'Clust\n')
rows = json.loads((OUT/'old.json').read_text())
with (OUT/'fallback.jsonl').open('w') as stream:
    for name,row in rows.items():
        if row['check'][0] or not row['emit-llvm'][0]:
            continue
        result = {}
        for tag in order(row['id']):
            exe = out/f"{row['id']}-{tag}"
            build, status, stdout, stderr = run([WORK/tag/'clust','build',Path(name).resolve(),
                                               '--by-rust-compile','--release','-o',exe])
            if status:
                print(name, tag, status, stderr[:320],flush=True)
                result[tag] = dict(build=status)
                continue
            trace = []
            for n in range(4):
                (out/'output.txt').unlink(missing_ok=True)
                metrics, status, stdout, stderr = run([exe],cwd=out)
                if 'file_write' in name and status==0:
                    assert (out/'output.txt').read_bytes()==b'Clust\n'
                if n:
                    trace.append(metrics)
                if not n:
                    print(name,tag,status,stderr[:120],flush=True)
            result[tag] = dict(build=0,code=status,stdout=digest(stdout),stderr=digest(stderr),samples=trace)
        print(json.dumps({"name":name,**result}), file=stream,flush=True)
