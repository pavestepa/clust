"""Reproduce the COLI comparison from the repository root on Apple Silicon."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess as sp
import tempfile
import time

WORK = Path('target/aliases').resolve()
HERE = Path('performance/coli-local-aliases')
OUT = Path('performance/results/2026-12-19/coli-local-aliases')
LAB = Path('performance/puro-compiler')
VERSIONS = ('old', 'new')
FLAGS = ['--release', '--overflow-checks=on']


def digest(data):
    return hashlib.sha256(data).hexdigest()


def inventory():
    frozen = json.loads((LAB/'checkpoints/c7/inventory.json').read_text())
    for name in frozen:
        path = Path(name)
        if name.startswith('assembled/'):
            path = Path('target/puro-compiler')/path
            assert digest(path.read_bytes()) == frozen[name]['source']
        yield name, path
    for folder in ('docs/target-examples', 'performance/puro-compiler', 'cli/tests/fixtures'):
        for path in sorted(Path(folder).rglob('*.cl')):
            if path.parent == LAB/'clust':
                continue  # Ignored flat copy of the compiler, staged separately.
            if path.name == 'choose.cl':
                # The selector needs generated coefficients and the P13 Search class.
                src = Path('target/puro-compiler/p14/select.cl')
                assert src.read_text().startswith(path.read_text())
                yield str(path), src
            elif re.search(rb'\bfn main\s*\(', path.read_bytes()):
                yield str(path), path
    yield 'compiler/cursor_test.cl', WORK/'package/cursor_test.cl'
    yield 'compiler/graph_probe.cl', WORK/'package/graph_probe.cl'
    yield 'compiler/semantic_probe.cl', WORK/'package/semantic_probe.cl'
    # Match the module overlay in performance/puro-compiler/c6_smoke.py.
    base = WORK/'package'
    modules = re.findall(r'^mod [a-zA-Z0-9_]+;', (base/'driver.cl').read_text(), re.M)
    body = (base/'ir_smoke.cl').read_text()
    overlay = base/'smoke_overlay.cl'
    overlay.write_text('\n'.join(m for m in modules if m not in body.splitlines())+'\n'+body)
    yield 'compiler/ir_smoke.cl', overlay
    yield 'compiler/validation_test.cl', base/'validation_test.cl'
    yield 'compiler/main.cl', base/'main.cl'


def run(cmd, data=b'', cwd=None):
    # wait4 reports the individual child, including Darwin's byte-valued peak RSS.
    with tempfile.TemporaryFile() as inp, tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        inp.write(data)
        inp.seek(0)
        t = time.perf_counter_ns()
        with sp.Popen(cmd, stdin=inp, stdout=out, stderr=err, cwd=cwd) as child:
            _, status, usage = os.wait4(child.pid, 0)
            elapsed = time.perf_counter_ns() - t
            child.returncode = os.waitstatus_to_exitcode(status)
        out.seek(0)
        err.seek(0)
        return [elapsed, usage.ru_maxrss, round((usage.ru_utime+usage.ru_stime)*1e9)], child.returncode, out.read(), err.read()


def compile_one(path, dest, tag, action='emit-llvm', probe=False):
    cmd = [WORK/tag/('probe' if probe else 'clust'), action, path, *FLAGS]
    sample, status, out, err = run(cmd)
    if probe:
        traces = re.findall(rb'(?m)^alias-attempts=(\d+)\n', err)
        assert len(traces) == int(tag == 'new'), (path, traces)
        err = re.sub(rb'(?m)^alias-attempts=\d+\n', b'', err)
        err, counts = err.rstrip(b'\n').rsplit(b'\n', 1) if b'\n' in err.rstrip(b'\n') else (b'', err)
        sample = list(map(int, counts.split()))
        assert len(sample)==4, (path, sample)
        sample.append(int(traces[0]) if traces else 0)
        if err:
            err += b'\n'
    if dest is not None and not status:
        dest.write_bytes(out)
    return sample, [status, digest(out), digest(err)], err


def scan(versions):
    for tag in versions:
        dest = WORK/tag/'ir'
        dest.mkdir(exist_ok=True)
        rows = {}
        for i, (name, path) in enumerate(inventory()):
            record = {'id': i, 'source': digest(path.read_bytes())}
            for action in ['check','emit-llvm']:
                ir = dest/f'{i}.ll' if action == 'emit-llvm' else None
                _, record[action], err = compile_one(path, ir, tag, action)
                if err:
                    record[action+'-error'] = err.decode().splitlines()[0].replace(str(Path.cwd())+'/', '')
                if record[action][0] == 0:
                    counts, observed, _ = compile_one(path, None, tag, action, True)
                    assert observed == record[action], (path, observed, record[action])
                    record[action+'-alloc'] = counts
            rows[name] = record
            if 'emit-llvm-error' in record:
                print(tag, name, record['emit-llvm-error'][:160], flush=True)
        (OUT/f'{tag}.json').write_text(json.dumps(rows, indent=1)+'\n')
        print(tag, len(rows), 'inputs', flush=True)


def order(i):
    return VERSIONS if i%2 == 0 else VERSIONS[::-1]


def measure(rounds):
    refs = {tag: json.loads((OUT/f'{tag}.json').read_text()) for tag in VERSIONS}
    with (OUT/'compilation.jsonl').open('w') as stream:
        for i, (name, path) in enumerate(inventory()):
            record = {'name': name}
            for action in ('check','emit-llvm'):
                if refs['old'][name][action][0]:
                    continue
                samples = {tag: [] for tag in VERSIONS}
                heavy = name in ('compiler/ir_smoke.cl', 'compiler/main.cl', 'compiler/validation_test.cl')
                for n in (range(2) if heavy else range(-1, rounds)):
                    for tag in order(i+n):
                        sample, result, _ = compile_one(path, None, tag, action)
                        assert result == refs[tag][name][action], (tag,name,action)
                        if n>=0:
                            samples[tag].append(sample)
                record[action]=samples
            print(json.dumps(record,separators=(',',':')),file=stream,flush=True)
            if i%20 == 0:
                print('timed',i,name,flush=True)


def recheck():
    name = 'compiler/ir_smoke.cl'
    path = dict(inventory())[name]
    samples = {tag: [] for tag in VERSIONS}
    for i in range(4):
        for tag in order(i):
            sample, observed, _ = compile_one(path, None, tag, 'check')
            assert observed == json.loads((OUT/f'{tag}.json').read_text())[name]['check']
            samples[tag].append(sample)
    (OUT/'rss-recheck.json').write_text(json.dumps(dict(name=name, samples=samples), indent=1)+'\n')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('action',choices=['scan','measure','recheck'])
    parser.add_argument('--tag',choices=VERSIONS)
    parser.add_argument('--rounds',type=int,default=10)
    args = parser.parse_args()
    OUT.mkdir(parents=True,exist_ok=True)
    if args.action=='scan':
        scan([args.tag] if args.tag else VERSIONS)
    elif args.action=='recheck':
        recheck()
    else:
        measure(args.rounds)
