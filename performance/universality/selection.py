"""Measure F3 against F2 and all historical kernels under the same frozen CPU host."""
import csv
from hashlib import sha256
import json
from pathlib import Path
from statistics import median

import architecture as a
from semantic import HERE, ROOT, OUT, build, cases, digest, emit, obj, measure, paired
from buffers import ROLES as OLD_ROLES

ARCHIVE = HERE.parent / 'results/2026-12-27/buffers'
ROLES = [*OLD_ROLES[:7], 'f2-app', *OLD_ROLES[7:]]


def workloads(prefix):
    modes = [prefix+'f3-app', *[prefix+s for s in ROLES[1:8]], *ROLES[8:]]
    return {name: dict(case, modes=modes, rounds=(3 if case['rounds'] == 15 else 2)*len(modes))
            for name, case in cases().items()}


def summarize(path):
    data = json.loads(path.read_text())
    plan = workloads(data['build']['prefix'])
    assert data['complete'] and plan == data['cases']
    assert len(data['samples']) == 3025
    with path.with_suffix('.csv').open('w', newline='') as dest:
        writer = csv.writer(dest, lineterminator='\n')
        writer.writerow(['case', 'mode', 'rounds', 'calls', 'median_us', 'candidate_ratio',
                         'low95', 'high95', 'process_mib'])
        for key, case in plan.items():
            groups = [[s for s in data['samples'] if s['test'] == key and s['mode'] == mode]
                      for mode in case['modes']]
            for name, rows in zip(ROLES, groups):
                assert [s['round'] for s in rows] == list(range(1,case['rounds']+1))
                assert sorted(s['position'] for s in rows) == sorted(
                    list(range(len(ROLES))) * (case['rounds'] // len(ROLES)))
                assert all(s['ns'] > 0 and s['peak_rss_bytes'] > 0 for s in rows)
                us = round(median(s['ns'] for s in rows)/case['reps']/1000, 5)
                mib = round(median(s['peak_rss_bytes'] for s in rows)/2**20, 3)
                writer.writerow([key,name,len(rows),case['reps'],us,*paired(rows,groups[0]),mib])
            print(path.stem, key, paired(groups[7],groups[0]),flush=True)


def run(compiler, prefix):
    info = a.controls(compiler,prefix)
    source = a.module(prefix)
    ref = json.loads((ARCHIVE/(prefix+'f2.json')).read_text())['build']
    for stage in ['a3','f1','f2']:
        key = prefix+stage+'-app'
        ir, _ = emit(compiler,stage,source=source)
        assert sha256(ir).hexdigest() == digest(OUT/(key+'.ll'))
        assert digest(OUT/key) == ref['binaries'][key]
        info['binaries'][key] = digest(OUT/key)
    # Keep the identical rlib used for all control executables. Rebuilding
    # the network runtime here would also change the CPU driver under test.
    lib = 'target/release/libclust_runtime.rlib'
    assert digest(ROOT/lib) == ref['sources'][lib]
    deps = sorted({str(p.parent) for p in (ROOT/'target/release/build').glob('*/*/out/*.rlib')
                   if p.name.startswith(('libbitflags-', 'liberrno-', 'liblibc-', 'librustix-'))})
    links = ['--extern','clust_runtime='+lib,'-Ldependency='+str(ROOT/'target/release'),
             *['-Ldependency='+p for p in deps]]
    ir, log = emit(compiler,'f3',True,source)
    name = prefix+'f3-app'
    h = obj(name,ir)
    build.verify(info,links,[name],{})
    info.update(stage='f3',prefix=prefix,script=digest(Path(__file__)),candidate=digest(compiler),
                candidate_ir=h,f2_ir=ref['candidate_ir'],object_bytes=(OUT/(name+'.o')).stat().st_size,
                same_object=digest(OUT/(name+'.o')) == digest(OUT/(prefix+'f2-app.o')),
                offers=[s for s in ir.decode().splitlines() if s.startswith('; clust.buffers.')],
                plans=[s for s in log.splitlines() if s.startswith(('SEM ', 'LIRA ', 'SEAL ', 'ARCO '))])
    assert info['same_object'] and not info['offers'] and h == info['f2_ir']
    dest = OUT/(prefix+'f3.json')
    measure.rotate(info,None,workloads(prefix),dest,False)
    summarize(dest)


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    for prefix in ('','alt-'):
        run(ROOT/'target/release/clust',prefix)
