"""Recompute the selection archive or check a fresh F3 release compiler."""
import argparse
import contextlib
import csv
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
import buffer_check
import selection
import selection_bench
import selection_blocked
import selection_order
import selection_pressure
import selection_probe
import selection_replay
import selection_validate
from semantic import ARCHIVE, ROOT, digest, emit
from semantic_bench import pairs, save
from service_bench import PRIOR, handler
from selection_probe import WORK


def read(path):
    return json.loads(path.read_text())


def prices():
    # Calibrate only on the probe. Do not select a threshold on the validation set.
    with (HERE/'pressure.csv').open() as f:
        rows = [r for r in csv.DictReader(f) if r['mode'] == 'direct']
    sizes = {selection_pressure.CASES[r['case']][2]: float(r['low95']) for r in rows
             if selection_pressure.CASES[r['case']][2] is not None}
    single = min(n for n in sizes if all(lb > 0 for k, lb in sizes.items() if k >= n))
    batch, = [r for r in rows if r['case'] == 'batch']
    assert float(batch['low95']) > 0
    return single, 0


def recompute():
    results = {}
    with tempfile.TemporaryDirectory() as work:
        for stem, runner in [('f3', selection), ('alt-f3', selection),
                             ('http', selection_bench), ('paired', selection_bench),
                             ('probe', selection_probe), ('pressure', selection_pressure),
                             ('replay', selection_replay), ('cost', selection_replay),
                             ('validation', selection_validate), ('blocked', selection_blocked),
                             ('order', selection_order)]:
            path = Path(work)/(stem+'.json')
            shutil.copyfile(HERE/path.name, path)
            results[stem] = data = read(path)
            assert (data.get('script') or data['build']['script']) == digest(Path(runner.__file__)), stem
            with contextlib.redirect_stdout(io.StringIO()):
                runner.summarize(path)
            assert path.with_suffix('.csv').read_bytes() == (HERE/(stem+'.csv')).read_bytes(), stem
            print('Checked', stem)
    http = results['http']
    for key in ('binaries', 'sources', 'compiler', 'evidence'):
        assert http[key] == results['paired'][key]
    old = read(HERE.parent/'buffers/f2-http.json')
    # F1 rebuilt for the old F2 study was only used in its paired repeat.
    frozen = set(old['binaries']) - {'f1-rebuilt'}
    assert frozen == set(http['binaries']) - {k for k in http['binaries'] if k.endswith(('-current', 'f3'))}
    for key in frozen:
        assert old['binaries'][key] == http['binaries'][key], key
    assert old['compiler'] == results['probe']['compiler'] == results['pressure']['compiler']
    for stage, key in results['probe']['binaries'].items():
        assert key == http['binaries']['records-'+stage]
    assert http['binaries']['hyper'] == results['probe']['host'] == results['validation']['host']
    assert results['pressure']['client'] == results['validation']['client']
    assert results['blocked']['binaries'] == results['validation']['binaries']
    assert results['blocked']['host'] == results['validation']['host']
    for key, value in results['validation']['binaries'].items():
        assert value == http['binaries'][key]
    assert http['binaries']['f2-current'] == http['binaries']['f3']
    assert http['binaries']['records-f2-current'] != http['binaries']['records-f3']
    for prefix in ('', 'records-'):
        evidence = http['evidence']
        assert evidence[prefix+'f2-current']['object'] == evidence[prefix+'f3']['object']
        assert evidence[prefix+'f2-current']['source'] == evidence[prefix+'f3']['source']
    assert evidence['records-f2-current']['limits'] == '(0, 0)'
    assert evidence['records-f3']['limits'] == str(prices())
    assert all(offer.endswith(' 0 0') for offer in evidence['f3']['offers'])
    info = read(HERE/'verification.json')
    assert all(results[k]['compiler'] == info['compiler'] for k in ('http', 'replay', 'cost', 'validation', 'blocked'))
    assert results['replay']['ir'] == results['cost']['modules']['application']['hashes']['f3']
    order = results['order']
    assert order['corpus'] == results['replay']['crud']['input_sha256']
    assert order['ir'] == results['replay']['ir']
    assert order['requests'] == results['replay']['crud']['requests']
    for name in ('f2', 'f3'):
        assert order['binaries'][name] == results['replay']['binaries'][name]
        assert order['text'][name] == order['text']['f3']
    assert info['probe']['service'] == evidence['records-f3']['ir']
    assert info['counters'] == digest(HERE/'bytes.csv') == digest(HERE.parent/'buffers/bytes.csv')
    for prefix in ('', 'alt-'):
        build = results[prefix+'f3']['build']
        assert build['candidate'] == http['compiler']
        assert build['same_object'] and not build['offers']
        assert build['f2_ir'] == build['candidate_ir'] == info['ir'][prefix+'kernels']
    print('All F3 tables and controls verified. Calibrated minimums', prices())


def check_release(compiler):
    old = read(ARCHIVE/'symbolic/symbolic-parity.json')['inputs']
    baseline = read(HERE.parent/'architecture/architecture-parity.json')['programs']
    assert old.keys() == baseline.keys()
    info = dict(compiler=digest(compiler), programs=len(old), rejected=0, ir={})
    for name, item in old.items():
        assert digest(ROOT/name) == item['source']
        ref = item['baseline']
        info['rejected'] += int(ref['status'] != 0)
        for stage in ['default', 'f2', 'f3']:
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
        build = read(HERE/(prefix+'f3.json'))['build']
        code, _ = emit(compiler, 'f3', source=selection.a.module(prefix))
        info['ir'][prefix+'kernels'] = sha256(code).hexdigest()
        assert info['ir'][prefix+'kernels'] == build['candidate_ir']
    http = read(HERE/'http.json')
    assert info['compiler'] == http['compiler']
    for name, key in http['sources'].items():
        assert digest(ROOT/name) == key, name
    handlers, = (PRIOR/'pairs/release/build').rglob('out/nativePuro.cl')
    measured = read(HERE/'cost.json')['modules']
    for name, source in [('http', handlers), ('application', selection_replay.PROGRAM)]:
        key, _ = handler(compiler, source, 'f3')
        assert key == measured[name]['hashes']['f3']
        info['ir'][name] = key
    ir, = (WORK/'servers/pairs/release/build').rglob('out/nativePuro.ll')
    assert digest(ir.with_suffix('.o')) == http['evidence']['records-f3']['object']
    info['probe'], counters = buffer_check.check(compiler, ir, stage='f3')
    assert info['probe']['service'] == http['evidence']['records-f3']['ir']
    info['counters'] = sha256(counters).hexdigest()
    assert info['counters'] == digest(HERE.parent/'buffers/bytes.csv')
    info['support'] = {name: digest(ROOT/name) for name in
                       ('compiler/src/semantic/seal_buffers.cl', 'compiler/src/llvm/ir_buffers.cl',
                        'performance/specializations/buffers.cl', 'performance/todo/buffer_probe.c',
                        'performance/todo/buffer_check.py')}
    (WORK/'bytes.csv').write_bytes(counters)
    save(WORK/'verification.json', info)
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
