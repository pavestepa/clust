"""Paired native application measurements. Run from the repository root on macOS."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import random
from statistics import median
import subprocess as sp
import sys
import time

PERF = Path(__file__).resolve().parents[1]
OUT = PERF.parent / 'target/puro-global'
sys.path.insert(0, str(PERF / 'logquery'))
import measure as logs

ENV = {k: v for k, v in os.environ.items() if not k.startswith(('CLUST_', 'TODO_'))}
CASES = {s: PERF / d / (s + '.cl') for d, names in [
    ('parity', 'histogram sieve radix distance'), ('puro-db', 'database windows backedge'),
    ('puro-graph', 'growth graph'), ('logquery', 'signal gather')] for s in names.split()}
CASES['logs'] = PERF / 'logquery/main.cl'


def digest(data):
    return hashlib.sha256(data).hexdigest()


def run(args, **kw):
    return sp.run(args, capture_output=True, check=True, **kw)


def timed(args, data, expected, env):
    start = time.perf_counter_ns()
    with sp.Popen(args, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.PIPE, env=env) as proc:
        # Keep the wait4 resource counters for this child only.
        proc.stdin.write(data)
        proc.stdin.close()
        result = proc.stdout.read()
        errors = proc.stderr.read()
        _, status, usage = os.wait4(proc.pid, 0)
        elapsed = (time.perf_counter_ns() - start) / 1e6
        proc.returncode = os.waitstatus_to_exitcode(status)
        if proc.returncode or result != expected:
            raise RuntimeError((args, errors[-500:], result[:100]))
    return [round(elapsed, 5), usage.ru_maxrss]


def interval(values):
    rng = random.Random(14791)
    boot = sorted(median(rng.choices(values, k=len(values))) for _ in range(5000))
    return [round(x, 5) for x in (median(values), boot[124], boot[4874])]


def compare(samples, ref):
    for name, result in samples.items():
        for phase in ('run', 'emit', 'build', 'edit'):
            if not result.get(phase) or not samples[ref].get(phase):
                continue
            for i, metric in enumerate(('ms', 'rss')):
                values = [s[i] for s in result[phase]]
                ratios = [v / b[i] for v, b in zip(values, samples[ref][phase])]
                result[phase + '_' + metric] = median(values)
                result[phase + '_' + metric + '_ratio'] = interval(ratios)


def schedule(modes, rounds):
    for r in range(rounds + 1):
        order = modes[r % len(modes):] + modes[:r % len(modes)]
        for name in (order[::-1] if r % 2 and len(modes) % 2 else order):
            yield r, name


def benchmark(case, args):
    src = CASES.get(case, OUT / (case + '.cl'))
    checks = 'off' if case.startswith(('reduce', 'signal')) else 'on'
    flags = ['--release', '--overflow-checks=' + checks]
    data = b'\x02' if src.parent.name == 'parity' else b'Q'
    if case == 'logs':
        logs.corpus(OUT / 'logs.txt', 120000)
        data = (OUT / 'logs.txt').read_bytes()
    expected = logs.reference(data, False) if case == 'logs' else None
    samples, commands, run_ir = {}, {}, {}
    tmp = OUT / 'work' / args.label
    tmp.mkdir(exist_ok=True, parents=True)
    for name in args.modes:
        exe = tmp / (case + '-' + name)
        rust = name == 'rust'
        if rust and (not src.with_suffix('.rs').exists() or src.parent == OUT):
            continue
        row = samples[name] = dict(run=[], emit=[], build=[], edit=[])
        env = ENV.copy()
        if rust:
            cmd = ['rustc', '--edition=2021', '-Copt-level=3', '-Ccodegen-units=1',
                   '-Coverflow-checks=' + checks, src.with_suffix('.rs'), '-o', exe]
            emit = None
        else:
            tool = OUT / name.split(':')[0] / 'clust'
            mode = 'off' if name.endswith(':off') else 'optimize'
            env.update(CLUST_PURO=mode, CLUST_RUSTC='/missing', CLUST_CARGO='/missing')
            emit = [tool, 'emit-llvm', src, *flags]
            cmd = [tool, 'build', src, *flags, '-o', exe]
            ir = run(emit, env=dict(env, CLUST_PURO_EXPLAIN='1'))
            row['ir'] = digest(ir.stdout)
            run_ir[name] = ir.stdout
            runtime = name.split(':')[0] if args.own_runtime else 'g0'
            env['CLUST_RUNTIME_LIB'] = str(OUT/runtime/'libclust_runtime.a')
            row['plans'] = [s for s in ir.stderr.decode().splitlines() if
                            ('PURO ' in s and ('cost=' in s or 'arena,' in s or 'release copied' in s))
                            or 'fused wrapping' in s or 'fallback' in s or 'rejected physical' in s
                            or 'one atomic word' in s or 'connected field mask' in s]
            if mode == 'off':
                assert ir.stdout == run(emit, env=dict(env, CLUST_PURO='analyze')).stdout
        run(cmd, env=env)
        result = run([exe], input=data, env=ENV).stdout
        if expected is None:
            expected = result
        assert result == expected, (case, name, result, expected)
        if not rust and case not in ('logs', 'backedge', 'shared', 'shared64') and b'@calloc(' not in ir.stdout and b'@clust_runtime_root_' not in ir.stdout:
            assert b'@malloc(' not in ir.stdout
            code = ir.stdout.replace(b'@realloc(', b'@probe_realloc(').replace(b'@free(', b'@probe_free(')
            probe = tmp / 'probe'
            (tmp / 'probe.ll').write_bytes(code)
            run(['clang', '-Wno-override-module', '-O3', tmp / 'probe.ll',
                 PERF / 'logquery/probe.c', '-o', probe])
            stats = run([probe], input=data, env=ENV)
            assert stats.stdout == expected
            row['vectors'] = list(map(int, stats.stderr.split()))
            assert row['vectors'][-1] == 0
        row.update(size=exe.stat().st_size, binary=digest(exe.read_bytes()))
        commands[name] = exe, cmd, emit, env
    for phase in (['run'] if args.run_only else ['run', 'emit', 'build', 'edit']):
        if phase in ('build', 'edit') and case not in args.build:
            continue
        for r, name in schedule(list(samples), args.rounds):
            exe, cmd, emit, env = commands[name]
            if phase == 'run':
                sample = timed([exe], data, expected, ENV)
            elif phase == 'emit':
                if not emit:
                    continue
                sample = timed(emit, b'', run_ir[name], env)
            else:
                if phase == 'build':
                    exe.unlink(missing_ok=True)
                else:
                    source = src.with_suffix('.rs') if name == 'rust' else src
                    edited = tmp / source.name
                    text = source.read_text()
                    before = '300_001' if '300_001' in text else '300001'
                    assert before in text
                    edited.write_text(text.replace(before, '300003'))
                    # Restore the warm output from the same unedited build before every edit.
                    run(cmd, env=env)
                    cmd = [edited if part == source else part for part in cmd]
                sample = timed(cmd, b'', b'' if name == 'rust' else f'built {exe}\n'.encode(), env)
            if r:
                samples[name][phase].append(sample)
    compare(samples, args.reference)
    print(case, [(m, s['run_ms'], s['run_rss'], s.get('vectors', [])[-2:]) for m, s in samples.items()], flush=True)
    return dict(source=digest(src.read_bytes()), input=digest(data), output=digest(expected),
                checks=checks, samples=samples)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('label')
    parser.add_argument('--run-only', action='store_true')
    parser.add_argument('--own-runtime', action='store_true')
    parser.add_argument('--modes', nargs='+', default=['g0:off', 'g0', 'rust'])
    parser.add_argument('--reference', default='g0')
    parser.add_argument('--rounds', type=int, default=12)
    parser.add_argument('--cases', nargs='+', default=list(CASES))
    parser.add_argument('--build', nargs='*', default=[])
    args = parser.parse_args()
    if not __debug__ or args.rounds < 1:
        parser.error('Enable assertions and request positive rounds')
    OUT.mkdir(exist_ok=True, parents=True)
    report = dict(args=vars(args), system=platform.platform(), tools={}, cases={})
    for name in args.modes:
        tool = OUT / name.split(':')[0] / 'clust'
        if name != 'rust':
            report['tools'][name] = [digest(tool.read_bytes()), run([tool, '--version']).stdout.decode().strip()]
    for tool in ('rustc', 'clang'):
        report['tools'][tool] = run([tool, '--version']).stdout.decode().splitlines()[0]
    for case in args.cases:
        report['cases'][case] = benchmark(case, args)
        (OUT / (args.label + '.json')).write_text(json.dumps(report, indent=1) + '\n')
