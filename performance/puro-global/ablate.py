"""Remove one change at a time from the final source and check its actual IR."""
import json
from concurrent.futures import ThreadPoolExecutor
import subprocess as sp
import sys
from compare import ENV, OUT, PERF, digest, run
from verify import emit, retention


def check(pair):
    group, case = pair
    stage = 'without'+str(group)
    sp.run([sys.executable, PERF/'puro-global/stages.py',stage,'--disable',str(group)],check=True)
    src = OUT / (case+'.cl')
    row = {}
    for mode in ('off','optimize'):
        full = emit('verified',src,mode).stdout
        partial = emit(stage,src,mode).stdout
        assert (full == partial) == (mode=='off'), (group,mode)
        row[mode] = dict(full=digest(full), disabled=digest(partial))
    previous = 'fixed' if group==2 else 'g0'
    row['same_as_previous'] = partial==emit(previous,src,'optimize').stdout
    if group==7:
        retention(stage)
    else:
        # Use the same input and observable output in each paired round.
        sp.run([sys.executable, PERF/'puro-global/compare.py',stage,'--cases', case,
                '--modes',stage,'verified','--reference',stage,'--run-only'],check=True)
    print(group,case,row['same_as_previous'],flush=True)
    return case,row


if __name__ == '__main__':
    cases = [(2,'forward'),(4,'wide64'),(5,'windows16'),(6,'late128'),(7,'copies9'),(8,'pair')]
    with ThreadPoolExecutor(max_workers=2) as workers:
        data = dict(workers.map(check,cases))
    (OUT/'ablation.json').write_text(json.dumps(data,indent=1)+'\n')
