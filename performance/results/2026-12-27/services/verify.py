"""Regenerate summaries in scratch space. Optionally compare release code generation."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import shutil
import subprocess as sp
import sys
import tempfile

HERE = Path(__file__).resolve().parent
BASE = HERE.parents[2]
sys.path[:0] = [str(BASE / 'todo'), str(BASE / 'universality')]
import service
import service_bench
import service_compare
import service_cost
import service_replay
import service_repeat
from semantic import ARCHIVE, ROOT, digest, emit
from semantic_bench import pairs, save, SOURCE

STAGES = ['f0', 'f1']


def read(path):
    return json.loads(path.read_text())


def recompute():
    with tempfile.TemporaryDirectory() as work:
        for stage in STAGES:
            for name, runner in [(stage, service), ('alt-'+stage, service),
                                 (stage+'-http', service_bench), (stage+'-replay', service_replay)]:
                path = Path(work) / (name + '.json')
                shutil.copyfile(HERE / path.name, path)
                data = read(path)
                script = data.get('script') or data['build']['script']
                assert digest(Path(runner.__file__)) == script
                runner.summarize(path)
                assert path.with_suffix('.csv').read_bytes() == (HERE / (name+'.csv')).read_bytes()
        path = Path(work) / 'cost.json'
        shutil.copyfile(HERE / path.name, path)
        assert read(path)['script'] == digest(Path(service_cost.__file__))
        service_cost.summarize(path)
        assert path.with_suffix('.csv').read_bytes() == (HERE / 'cost.csv').read_bytes()
    repeat = read(HERE / 'repeat.json')
    assert repeat['script'] == digest(Path(service_repeat.__file__))
    assert len(set(repeat['text_dump'].values())) == 1
    assert repeat['summary'] == json.loads(json.dumps(service_repeat.summarize(repeat['run'])))
    for stage in STAGES:
        run = read(HERE / (stage+'-replay.json'))
        assert run['binaries']['candidate'] == repeat['binaries'][stage]
        assert run['binaries']['a3'] == repeat['binaries']['a3']
        assert run['crud']['input_sha256'] == repeat['run']['input_sha256']
        assert run['crud']['output_sha256']['candidate'] == repeat['run']['output_sha256'][stage]
    assert read(HERE / 'cost.json')['compiler'] == read(HERE / 'verification.json')['compiler']
    direct = read(HERE / 'paired.json')
    assert direct['script'] == digest(Path(service_compare.__file__))
    assert direct['summary'] == json.loads(json.dumps(service_compare.report(direct)))
    for stage in STAGES:
        run = read(HERE / (stage+'-http.json'))
        assert run['binaries']['candidate'] == direct['binaries'][stage]
        assert run['binaries']['hyper'] == direct['host']
    print('All CSV files and paired intervals reproduced')


def strip_offers(code):
    return b''.join(line for line in code.splitlines(keepends=True)
                    if not line.startswith((b'; clust.service.', b'; clust.points.')))


def compile_ir(compiler, cwd, source, stage):
    env = dict(pairs.ENV, CLUST_RUSTC='/missing', CLUST_CARGO='/missing')
    if stage != 'default':
        env.update(CLUST_SEMANTIC=stage)
    p = sp.run([compiler, 'emit-llvm', source, '--release', '--overflow-checks=on'],
               env=env, cwd=cwd, timeout=90, capture_output=True)
    assert b'emission fallback' not in p.stderr and b'PURO rejected physical' not in p.stderr
    return p


def check_release(compiler):
    old = read(ARCHIVE / 'symbolic/symbolic-parity.json')['inputs']
    baseline = read(HERE.parent / 'architecture/architecture-parity.json')['programs']
    assert old.keys() == baseline.keys()
    info = dict(compiler=digest(compiler), programs=len(old), rejected=0, offers={}, modules={})
    for name, item in old.items():
        assert digest(ROOT / name) == item['source']
        ref = item['baseline']
        info['rejected'] += int(ref['status'] != 0)
        for stage in ['default', 'a3', *STAGES]:
            p = compile_ir(compiler, ROOT, name, stage)
            assert p.returncode == ref['status'] and sha256(p.stderr).hexdigest() == ref['diagnostics'], (name, stage)
            code = strip_offers(p.stdout) if stage in STAGES else p.stdout
            key = 'default' if stage == 'default' else 'a3'
            assert sha256(code).hexdigest() == baseline[name][key], (name, stage)
            if code != p.stdout:
                info['offers'].setdefault(name, []).append(stage)
    print('Checked programs and diagnostics', info['programs'], info['rejected'], flush=True)
    for stage in STAGES:
        info['modules'][stage] = checks = {}
        for prefix in ('', 'alt-'):
            build = read(HERE / (prefix + stage + '.json'))['build']
            code, _ = emit(compiler, stage, source=service.a.module(prefix))
            checks[prefix + 'kernels'] = sha256(code).hexdigest()
            assert checks[prefix + 'kernels'] == build['candidate_ir']
            assert sha256(strip_offers(code)).hexdigest() == build['a3_ir']
        evidence = read(HERE / (stage+'-http.json'))['evidence']
        # The source path is embedded in panic messages. Use the private
        # generated input from this run, restoring the record extension.
        work = service_bench.OUT / (stage+'-service/pairs/release/build')
        src, = work.rglob('out/nativePuro.cl')
        original = src.read_bytes()
        suffix = (BASE / 'specializations/records.cl').read_bytes()
        assert original.endswith(suffix)
        assert digest(src) == evidence['records']['source']
        try:
            for role, raw in [('records', original), ('candidate', original[:-len(suffix)])]:
                assert sha256(raw).hexdigest() == evidence[role]['source']
                if role == 'candidate':
                    src.write_bytes(raw)
                p = compile_ir(compiler, SOURCE, src, stage)
                assert p.returncode == 0, p.stderr[-500:]
                checks[role] = sha256(p.stdout).hexdigest()
                assert checks[role] == evidence[role]['ir'], (role, stage)
                control = compile_ir(compiler, SOURCE, src, 'a3')
                assert control.returncode == 0 and strip_offers(p.stdout) == control.stdout
                if role == 'candidate':
                    checks['directives'] = [s for s in p.stdout.decode().splitlines()
                                            if s.startswith(('; clust.service.', '; clust.points.'))]
        finally:
            if src.read_bytes() != original:
                src.write_bytes(original)
        print('Reproduced', stage, flush=True)
    info['support'] = {name: digest(ROOT / name) for name in
                       ('runtime/service/src/lib.rs', 'runtime/service/Cargo.toml',
                        'compiler/service_plan.rs', 'performance/todo/async_pg/build.rs')}
    save(service_bench.OUT / 'verification.json', info)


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
