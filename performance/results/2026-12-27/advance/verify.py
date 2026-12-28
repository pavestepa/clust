"""Recompute the paired comparisons and optionally check a release compiler."""
import argparse
import contextlib
from hashlib import sha256
import io
import json
from pathlib import Path
import shutil
import subprocess as sp
import sys
import tempfile

HERE = Path(__file__).resolve().parent
BASE = HERE.parents[2]
sys.path[:0] = [str(BASE/'todo'), str(BASE/'universality')]
import advance
import advance_bench
import advance_checks
import advance_replay
from semantic import ARCHIVE, ROOT, digest, emit, paired
from service_bench import PRIOR, handler, pairs, save
from advance import STAGES


def read(path):
    return json.loads(path.read_bytes())


def table(directory, stem, script):
    path = HERE/(stem+'.json')
    tmp = directory/path.name
    shutil.copyfile(path, tmp)
    raw = read(tmp)
    assert raw.get('build', raw)['script'] == digest(Path(script.__file__))
    with contextlib.redirect_stdout(io.StringIO()):
        script.summarize(tmp)
    assert tmp.with_suffix('.csv').read_bytes() == path.with_suffix('.csv').read_bytes(), stem
    return raw


def recompute():
    history = HERE.parent/'selection'
    http = read(history/'http.json')
    total, replies = 0, 0
    servers = {}
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        for stage in STAGES:
            service = table(tmp, stage+'-http', advance_bench)
            assert service['stage'] == stage
            replies += sum(s['requests'] for s in service['samples'])
            for mode in service['binaries'].keys() & http['binaries'].keys():
                assert service['binaries'][mode] == http['binaries'][mode]
            for prefix in ('', 'records-'):
                evidence = service['evidence'][prefix+stage]
                ref = http['evidence'][prefix+'f3']
                assert service['binaries'][prefix+stage] == servers.setdefault(prefix, service['binaries'][prefix+stage])
                assert evidence['same_ir'] and evidence['ir'] == evidence['f3_ir']
                assert evidence['source'] == ref['source'] and evidence['offers'] == ref['offers']
                assert sorted(evidence['tests']) == sorted(ref['tests'])
                assert evidence['limits'] == ref['limits']
            for prefix in ('', 'alt-'):
                raw = table(tmp, prefix+stage, advance)
                total += len(raw['samples'])
                info = raw['build']
                control = read(history/(prefix+'f3.json'))['build']
                assert info['candidate'] == service['compiler']
                assert info['stage'] == stage and info['prefix'] == prefix
                assert info['cases_per_build'] == 1040 and info['fixtures'] == control['fixtures']
                assert info['f3_ir'] == control['candidate_ir']
                for mode, value in control['binaries'].items():
                    assert info['binaries'][mode] == value
                assert info['same_object'] == (stage != 'a6')
                assert (info['candidate_ir'] == info['f3_ir']) == (stage != 'a6')
                assert sum(line.startswith('SEAL A6 ') for line in info['plans']) == int(stage == 'a6')
        replay = table(tmp, 'replay', advance_replay)
        cost = table(tmp, 'cost', advance_replay)
        assert replay['compiler'] == cost['compiler']
        checks = read(HERE/'checks.json')
        assert checks['compiler'] == cost['compiler'] == read(HERE/'verification.json')['compiler']
        assert checks['script'] == digest(Path(advance_checks.__file__))
        assert checks['probe'] == digest(advance_checks.PROBE)
        for module in checks['apps'].values():
            assert all(item['checks'] >= 790 for item in module['modules'].values())
        for n, rows in checks['direct_calls'].items():
            assert any('short callers' in x for x in rows['a6']['plans']) == (int(n) < 32)
        for stage, key in checks['frontiers']['modules'].items():
            assert key == read(HERE/(stage+'.json'))['build']['candidate_ir']
        for data in [*checks['apps'].values(), checks['widths'], checks['frontiers']]:
            tables = [data['times']] if data is not checks['widths'] else list(data['times'].values())
            for group in tables:
                for row in group.values():
                    samples = row['samples']
                    keys = list(samples)
                    assert all(len(s) == 24 for s in samples.values())
                    assert row['ratio'] == list(paired(samples[keys[0]], samples[keys[-1]]))
                    if 'vs_a5' in row:
                        assert row['vs_a5'] == list(paired(samples['a5'], samples['a6']))
                        assert row['vs_trial32'] == list(paired(samples['trial32'], samples['a6']))
        for item in checks['traces'].values():
            for case in item['cases'].values():
                assert len(case['failures']) == len(case['sizes'])
                assert all(s[-1] == 'fault 0' for s in case['failures'])
    print(total, 'CPU samples and', replies, 'network responses verified')


def check_release(compiler):
    old = read(ARCHIVE/'symbolic/symbolic-parity.json')['inputs']
    baseline = read(HERE.parent/'architecture/architecture-parity.json')['programs']
    assert old.keys() == baseline.keys()
    info = dict(compiler=digest(compiler), programs=len(old), rejected=0, changes={}, ir={})
    for name, item in old.items():
        assert digest(ROOT/name) == item['source']
        ref = item['baseline']
        info['rejected'] += int(ref['status'] != 0)
        for stage in ['default', 'f3', *STAGES]:
            env = dict(pairs.ENV, CLUST_RUSTC='/missing', CLUST_CARGO='/missing')
            if stage != 'default':
                env['CLUST_SEMANTIC'] = stage
            p = sp.run([compiler, 'emit-llvm', name, '--release', '--overflow-checks=on'],
                       cwd=ROOT, env=env, timeout=90, capture_output=True)
            assert b'emission fallback' not in p.stderr and b'PURO rejected physical' not in p.stderr
            assert p.returncode == ref['status'] and sha256(p.stderr).hexdigest() == ref['diagnostics'], (name, stage)
            key = 'default' if stage == 'default' else 'a3'
            h = sha256(p.stdout).hexdigest()
            if h != baseline[name][key]:
                assert stage in STAGES
                info['changes'].setdefault(name, {})[stage] = h
    print(info['programs'], 'programs,', info['rejected'], 'rejected, changed IR', list(info['changes']), flush=True)
    records, = (advance_bench.WORK/'servers/pairs/release/build').rglob('out/nativePuro.cl')
    http, = (PRIOR/'pairs/release/build').rglob('out/nativePuro.cl')
    for stage in ['f3', *STAGES]:
        src = HERE.parent/'selection' if stage == 'f3' else HERE
        row = {}
        for prefix in ('', 'alt-'):
            build = read(src/(prefix+stage+'.json'))['build']
            code, _ = emit(compiler, stage, source=advance.a.module(prefix))
            row[prefix+'kernels'] = sha256(code).hexdigest()
            assert row[prefix+'kernels'] == build['candidate_ir']
        for name, source in [('http', http), ('application', advance_replay.PROGRAM), ('records', records)]:
            row[name], _ = handler(compiler, source, stage)
            if stage in STAGES:
                assert row[name] == info['ir']['f3'][name], (stage, name)
        info['ir'][stage] = row
    save(advance_bench.WORK/'verification.json', info)
    print('Release modules verified', flush=True)


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--compiler', type=Path)
    args = parser.parse_args()
    if args.compiler:
        check_release(args.compiler.resolve())
    else:
        recompute()
