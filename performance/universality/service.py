"""Re-run the checked architecture controls for an opt-in service plan."""
import argparse
import csv
from hashlib import sha256
import json
from pathlib import Path
from statistics import median

import architecture as a
from semantic import OUT, ROOT, HERE, build, cases, digest, emit, obj, measure, paired

ARCHIVE = HERE.parent / 'results/2026-12-27/architecture'
ROLES = [*a.ROLES[:5], 'a3-app', *a.ROLES[5:]]


def workloads(stage, prefix):
    modes = [prefix + stage + '-app', *[prefix + role for role in ROLES[1:6]], *ROLES[6:]]
    return {k: dict(v, modes=modes, rounds=(3 if v['rounds'] == 15 else 2) * len(modes))
            for k, v in cases().items()}


def summarize(path):
    data = json.loads(path.read_text())
    info = data['build']
    plan = workloads(info['stage'], info['prefix'])
    assert data['complete'] and data['cases'] == plan
    assert len(data['samples']) == sum(c['rounds'] * len(ROLES) for c in plan.values())
    with path.with_suffix('.csv').open('w', newline='') as f:
        writer = csv.writer(f, lineterminator='\n')
        writer.writerow(['case', 'mode', 'rounds', 'calls', 'median_us', 'candidate_ratio',
                         'low95', 'high95', 'process_mib'])
        for key, case in plan.items():
            groups = [[s for s in data['samples'] if s['test'] == key and s['mode'] == m]
                      for m in case['modes']]
            for name, rows in zip(ROLES, groups):
                assert [s['round'] for s in rows] == list(range(1, case['rounds'] + 1))
                assert sorted(s['position'] for s in rows) == sorted(
                    i % len(ROLES) for i in range(case['rounds']))
                assert all(s['ns'] > 0 and s['peak_rss_bytes'] > 0 for s in rows)
                us = round(median(s['ns'] for s in rows) / case['reps'] / 1000, 5)
                mib = round(median(s['peak_rss_bytes'] for s in rows) / 2**20, 3)
                writer.writerow([key, name, len(rows), case['reps'], us, *paired(rows, groups[0]), mib])
            print(path.stem, key, paired(groups[5], groups[0]), flush=True)


def run(compiler, stage, prefix):
    info = a.controls(compiler, prefix)
    frozen = json.loads((ARCHIVE / (prefix + 'a3.json')).read_text())['build']
    src = a.module(prefix)
    ref = prefix + 'a3-app'
    ir, _ = emit(compiler, 'a3', source=src)
    assert sha256(ir).hexdigest() == frozen['candidate_ir']
    if not (OUT / ref).exists():
        obj(ref, ir)
        build.verify(info, build.link_flags(), [ref], {})
    assert digest(OUT / ref) == frozen['binaries'][ref]
    info['binaries'][ref] = frozen['binaries'][ref]
    generated, log = emit(compiler, stage, True, src)
    name = prefix + stage + '-app'
    key = obj(name, generated)
    build.verify(info, build.link_flags(), [name], {})
    info.update(stage=stage, prefix=prefix, script=digest(Path(__file__)), candidate=digest(compiler),
                candidate_ir=key, a3_ir=frozen['candidate_ir'], object_bytes=(OUT / (name+'.o')).stat().st_size,
                same_object=digest(OUT / (name+'.o')) == digest(OUT / (ref+'.o')),
                offers=[s for s in generated.decode().splitlines() if s.startswith('; clust.service.')],
                plans=[s for s in log.splitlines() if s.startswith(('SEM ', 'LIRA ', 'SEAL ', 'ARCO '))])
    dest = OUT / (prefix + stage + '.json')
    measure.rotate(info, None, workloads(stage, prefix), dest, False)
    summarize(dest)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage', choices=['f0', 'f1'])
    parser.add_argument('--compiler', type=Path, default=ROOT / 'target/release/clust')
    args = parser.parse_args()
    if not __debug__:
        parser.error('Enable assertions')
    for prefix in ('', 'alt-'):
        run(args.compiler.resolve(), args.stage, prefix)
