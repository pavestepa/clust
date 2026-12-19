"""Time the release CLI through native object generation, including external Clang."""
import json
from corpus import OUT, WORK, VERSIONS, FLAGS, digest, inventory, order, run

outputs = json.loads((OUT/'objects-old.json').read_text())
assert outputs == json.loads((OUT/'objects-new.json').read_text())
obj = WORK/'build.o'
with (OUT/'objects.jsonl').open('w') as stream:
    for i, (name, path) in enumerate(inventory()):
        if name not in outputs:
            continue
        samples = {tag: [] for tag in VERSIONS}
        large = name in ('compiler/ir_smoke.cl','compiler/main.cl','compiler/validation_test.cl')
        for n in (range(1) if large else range(4)):
            for tag in order(i+n):
                obj.unlink(missing_ok=True)
                # The CLI forbids --emit=object for async programs. Run the
                # same two release stages explicitly for every corpus member.
                front, code, ir, err = run([WORK/tag/'clust','emit-llvm',path,*FLAGS])
                assert code==0, (tag,name,code,err[:200])
                back, code, _, err = run(['clang','-O3','-Wno-override-module',
                                          '-x','ir','-c','-','-o',obj],ir)
                assert code==0 and digest(obj.read_bytes())==outputs[name], (tag,name,code,err[:200])
                sample = [front[0]+back[0],max(front[1],back[1]),front[2]+back[2]]
                samples[tag].append(sample)
        print(json.dumps(dict(name=name,samples=samples),separators=(',',':')),file=stream,flush=True)
        if i%20 == 0 or large:
            print('built',i,name,flush=True)
