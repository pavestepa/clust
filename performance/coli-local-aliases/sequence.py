"""Same operations, same alias, different lifetimes. One call site per write."""
import argparse
import json
from statistics import median
from corpus import FLAGS, OUT, WORK, compile_one, digest, order, run

code = open('docs/todo/coli-local-aliases.md').read().split('```clust')[1].split('```')[0].strip()
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--build',action='store_true')
build = parser.parse_args().build
src = WORK/'sequence.cl'
obj = WORK/'sequence.o'
prefix = code[:code.index('    counter.increment();')]
alias = '    let alias = relay(counter);\n'
suffix = '    return alias.read();\n}\n'
rows = []
for n in [1,16,64,256,512]:
    body = '    counter.increment();\n'*n
    cases = {'before':prefix+alias+body+suffix,'after':prefix+body+alias+suffix}
    data = {}
    for key in ('after','before'):
        src.write_text(cases[key])
        _, baseline, errors = compile_one(src,None,'old','check')
        assert (baseline[0]==0 if key=='after' else b'E0381' in errors)
        op = 'emit-llvm' if build else 'check'
        stats, observed, err = compile_one(src,None,'new',op,True)
        assert observed[0]==0 and stats[-1]==(n if key=='before' else 0),err
        if key=='after':
            assert stats == compile_one(src,None,'old',op,True)[0]
        data[key] = dict(alloc=stats, samples=[])
    for i in range(-1,20):
        for tag in order(i):
            key = 'before' if tag=='new' else 'after'
            src.write_text(cases[key])
            if build:
                obj.unlink(missing_ok=True)
                metrics, status, _, err = run([WORK/'new/clust','build',src,*FLAGS,'--emit=object','-o',obj])
                assert not status, err
                data[key]['obj'] = digest(obj.read_bytes())
            else:
                metrics, status, err = compile_one(src,None,'new','check')
                assert not status[0],err
            if i>=0:
                data[key]['samples'].append(metrics)
    change = median(b[0]/a[0] for b,a in zip(data['before']['samples'],data['after']['samples']))
    print(n,round(100*(change-1),2),data['before']['alloc'][2]-data['after']['alloc'][2])
    rows.append(dict(writes=n,**data))
dest = 'sequence-build.json' if build else 'sequence.json'
(OUT/dest).write_text(json.dumps(rows,indent=1)+'\n')
