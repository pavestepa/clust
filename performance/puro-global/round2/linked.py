"""Measure the linked build ceilings for all new cases and application controls."""
from pathlib import Path
import json
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from compare import OUT, PERF, CASES
from builds import benchmark, edit
from check import EXTRA


if __name__=='__main__':
    data = {}
    # Reuse only source/input/output hashes and control availability.
    # This lets linked builds run before the release timing matrix.
    first = PERF/'results/2026-12-25/puro-global/raw'
    main = json.loads((first/'combined.json').read_text())['cases']
    cases = {}
    for batch in ('r2g2','r2g3','r2g4','r2g6','r2g5','r2g7','r2shared'):
        for name, info in json.loads((OUT/(batch+'.json')).read_text())['cases'].items():
            if name in EXTRA:
                cases[name]=info
    assert set(main)==set(CASES) and set(cases)==set(EXTRA)
    for name in [*main,*cases]:
        edit(name, CASES.get(name, OUT/(name+'.cl')).read_text())
    for name, info in {**main,**cases}.items():
        data[name] = benchmark(name,info,stage='r2',runtime='r2')
        print(name, max(g['ratio'] for g in data[name]['gates'].values()),flush=True)
        (OUT/'r2builds.json').write_text(json.dumps(data,indent=1)+'\n')
