"""Recompute the F2 archive, or recheck release emission and run the sanitizer probe."""
import argparse
import csv
from statistics import median
from hashlib import sha256
import json
from pathlib import Path
import shutil
import subprocess as sp
import sys
import tempfile

HERE = Path(__file__).resolve().parent
BASE = HERE.parents[2]
sys.path[:0] = [str(BASE/'todo'), str(BASE/'universality')]
import buffers
import buffer_bench
import buffer_check
import buffer_replay
import buffer_records
from semantic import ARCHIVE, ROOT, digest, emit
from semantic_bench import pairs, save, SOURCE
from service_bench import OUT, PRIOR, handler


def read(path):
    return json.loads(path.read_text())


def kernel(path):
    with path.open() as src:
        rows = list(csv.DictReader(src))
    assert len(rows) == 7*28*2
    table = []
    for size in (0, 7, 16, 29, 63, 128, 511):
        values = []
        for mode in ('ordinary', 'direct'):
            group = [s for s in rows if int(s['bytes']) == size and s['mode'] == mode]
            assert [int(r['round']) for r in group] == list(range(1, 29))
            assert sorted(r['position'] for r in group) == ['0']*14 + ['1']*14
            assert all(int(r['calls']) == 65536 and int(r['ns']) > 0 for r in group)
            values.append(median(int(r['ns'])/int(r['calls']) for r in group))
        table.append([size, *[round(v, 3) for v in values], round(values[0]/values[1], 3)])
    return table


def recompute():
    results = {}
    with tempfile.TemporaryDirectory() as work:
        for stem, runner in [('f2', buffers), ('alt-f2', buffers), ('f2-http', buffer_bench),
                             ('f2-paired', buffer_bench), ('f2-replay', buffer_replay),
                             ('f2-cost', buffer_replay), ('f2-records', buffer_records)]:
            path = Path(work)/(stem+'.json')
            shutil.copyfile(HERE/path.name, path)
            results[stem] = data = read(path)
            assert (data.get('script') or data['build']['script']) == digest(Path(runner.__file__))
            runner.summarize(path)
            assert path.with_suffix('.csv').read_bytes() == (HERE/(stem+'.csv')).read_bytes()
    http = results['f2-http']
    for key in ('binaries', 'sources', 'compiler', 'evidence', 'tests'):
        assert http[key] == results['f2-paired'][key]
    repeat = results['f2-records']
    assert repeat['compiler'] == http['compiler'] and repeat['host'] == http['binaries']['hyper']
    for name in ('records-f1', 'records-f2'):
        assert repeat['binaries'][name] == http['binaries'][name]
    info = read(HERE/'verification.json')
    assert http['compiler'] == results['f2-cost']['compiler'] == results['f2-replay']['compiler'] == info['compiler']
    assert info['counters'] == digest(HERE/'bytes.csv')
    assert info['probe']['service'] == http['evidence']['records-f2']['ir']
    assert http['binaries']['f1'] == read(HERE.parent/'services/f1-http.json')['binaries']['candidate']
    for prefix in ('', 'alt-'):
        build = results[prefix+'f2']['build']
        assert build['candidate'] == http['compiler']
        assert build['same_object'] and not build['offers']
        assert build['f1_ir'] == build['candidate_ir'] == info['ir'][prefix+'kernels']
    assert info['kernel_object'] == http['evidence']['records-f2']['obj']
    for stage, record in info['code_size'].items():
        assert record['ir'] == results['f2-cost']['modules']['http']['hashes'][stage]
        assert 0 < record['text_bytes'] < record['bytes']
    for row in kernel(HERE/'kernel.csv'):
        print('Bytes, ordinary ns, direct ns, ratio', *row)
    print('All F2 tables, paired intervals and shared controls verified')


def measure_code(compiler, source, hashes):
    results = {}
    with tempfile.TemporaryDirectory() as work:
        for stage in ('f1', 'f2'):
            env = dict(pairs.ENV, CLUST_RUSTC='/missing', CLUST_CARGO='/missing',
                       CLUST_PURO='optimize', CLUST_SEMANTIC=stage)
            code = sp.check_output([compiler, 'emit-llvm', source, '--release', '--overflow-checks=on'],
                                   cwd=SOURCE, env=env)
            key = sha256(code).hexdigest()
            assert key == hashes[stage]
            ir = Path(work)/'nativePuro.ll'
            obj = ir.with_suffix('.o')
            ir.write_bytes(code)
            sp.run(['clang', '-O3', '-Wno-override-module', '-c', ir, '-o', obj], check=True)
            sizes = sp.check_output(['size', '-m', obj], text=True)
            text, = [int(s.split(':')[1]) for s in sizes.splitlines() if '(__TEXT, __text):' in s]
            results[stage] = dict(ir=key, object=digest(obj), bytes=obj.stat().st_size, text_bytes=text)
    return results


def check_release(compiler):
    old = read(ARCHIVE/'symbolic/symbolic-parity.json')['inputs']
    baseline = read(HERE.parent/'architecture/architecture-parity.json')['programs']
    assert old.keys() == baseline.keys()
    info = dict(compiler=digest(compiler), programs=len(old), rejected=0, ir={})
    for name, item in old.items():
        assert digest(ROOT/name) == item['source']
        ref = item['baseline']
        info['rejected'] += int(ref['status'] != 0)
        for stage in ['default', 'f1', 'f2']:
            env = dict(pairs.ENV, CLUST_RUSTC='/missing', CLUST_CARGO='/missing')
            if stage != 'default':
                env['CLUST_SEMANTIC'] = stage
            p = sp.run([compiler, 'emit-llvm', name, '--release', '--overflow-checks=on'],
                       cwd=ROOT, env=env, timeout=90, capture_output=True)
            assert b'emission fallback' not in p.stderr and b'PURO rejected physical' not in p.stderr
            assert p.returncode == ref['status'] and sha256(p.stderr).hexdigest() == ref['diagnostics'], (name, stage)
            key = 'default' if stage == 'default' else 'a3'
            assert sha256(p.stdout).hexdigest() == baseline[name][key], (name, stage)
    print('Unchanged programs and diagnostics', info['programs'], info['rejected'], flush=True)
    for prefix in ('', 'alt-'):
        build = read(HERE/(prefix+'f2.json'))['build']
        code, _ = emit(compiler, 'f2', source=buffers.a.module(prefix))
        info['ir'][prefix+'kernels'] = sha256(code).hexdigest()
        assert info['ir'][prefix+'kernels'] == build['candidate_ir']
    http = read(HERE/'f2-http.json')
    for name, key in http['sources'].items():
        assert digest(ROOT/name) == key, name
    handlers, = (PRIOR/'pairs/release/build').rglob('out/nativePuro.cl')
    measured = read(HERE/'f2-cost.json')['modules']
    for name, source in [('http', handlers), ('application', buffer_replay.PROGRAM)]:
        key, _ = handler(compiler, source, 'f2')
        assert key == measured[name]['hashes']['f2']
        info['ir'][name] = key
    info['code_size'] = measure_code(compiler, handlers, measured['http']['hashes'])
    ir, = (OUT/'f2-service/pairs/release/build').rglob('out/nativePuro.ll')
    info['kernel_object'] = digest(ir.with_suffix('.o'))
    assert info['kernel_object'] == http['evidence']['records-f2']['obj']
    info['probe'], counters = buffer_check.check(compiler, ir)
    assert info['probe']['service'] == http['evidence']['records-f2']['ir']
    info['counters'] = sha256(counters).hexdigest()
    info['support'] = {name: digest(ROOT/name) for name in
                       ('compiler/src/semantic/seal_buffers.cl', 'compiler/src/llvm/ir_buffers.cl',
                        'performance/specializations/buffers.cl', 'performance/todo/buffer_probe.c',
                        'performance/todo/buffer_check.py', 'performance/todo/buffer_kernel.c')}
    (OUT/'bytes.csv').write_bytes(counters)
    save(OUT/'f2-verification.json', info)
    print(counters.decode(), end='')


if __name__ == '__main__':
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument('--compiler', type=Path)
    opt = args.parse_args()
    if not __debug__:
        args.error('Enable assertions')
    if opt.compiler:
        check_release(opt.compiler.resolve())
    else:
        recompute()
