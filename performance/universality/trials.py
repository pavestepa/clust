"""Measure native PURO transformations on unchanged, checked application source."""
import argparse
import json
import os
from pathlib import Path
import random
import re
import subprocess as sp

import build
from corpus import HERE, NAMES, OUT, ROOT, digest, oracle
from measure import cached_build, rotate
from report import paired, summarize, validate

DEFAULT_RULES = 't1,t2,t3,t4'


def emit(compiler, flags, name):
    env = {k: v for k, v in os.environ.items() if not k.startswith('CLUST_')}
    env.update(CLUST_PURO_EXPLAIN='1', CLUST_RUSTC='/missing', CLUST_CARGO='/missing')
    if flags is not None:
        env.update(CLUST_PURO='optimize', CLUST_PURO_TRIALS=flags)
    ir = OUT / (name + '.ll')
    with ir.open('wb') as out:
        p = sp.run([compiler, 'emit-llvm', OUT / 'puro.cl', '--release', '--overflow-checks=on'],
                   env=env, cwd=ROOT, stdout=out, stderr=sp.PIPE, timeout=60)
    explain = p.stderr.decode()
    if p.returncode or 'emission fallback' in explain:
        raise RuntimeError(explain[-2048:])
    (OUT / (name + '.txt')).write_text(explain)
    return ir, [s for s in explain.splitlines() if re.search(r' T[1-5] ', s)]


def compile_trial(info, compiler, flags, name):
    ir, plans = emit(compiler, flags, name)
    if flags is None:
        explicit, requested = emit(compiler, DEFAULT_RULES, 'explicit-default')
        if digest(ir) != digest(explicit) or plans != requested or any(' T5 ' in s for s in plans):
            raise ValueError('The unconfigured compiler must emit exactly the T1–T4 profile')
    expected = (DEFAULT_RULES if flags is None else flags).upper().split(',')
    if not all(any(f' {item} ' in line for line in plans) for item in expected):
        raise ValueError(f'Missing PURO decisions for {flags}. Saw {plans}')
    print(*plans, sep='\n', flush=True)
    obj = OUT / (name + '.o')
    build.run(*build.CLANG, ir, '-o', obj)
    build.run(*build.CLANG[:-1], '-S', ir, '-o', OUT / (name + '.s'))
    probe = OUT / (name + '-probe.ll')
    text = ir.read_text()
    probe.write_text(text.replace('@realloc(', '@probe_realloc(').replace('@free(', '@probe_free('))
    build.run(*build.CLANG, probe, '-o', OUT / (name + '-probe.o'))
    build.verify(info, build.link_flags(), [name], {name: NAMES})
    info['clust'][name] = dict(ir_sha256=digest(ir), plans=plans, bytes=obj.stat().st_size,
                               compiler=digest(compiler), flags=flags)


def plan(info, modes, quick):
    tests = {}

    def add(test, kernel, reps, op='cpu', data=None):
        case = dict(kernel=kernel, op=op, reps=max(1, reps // 32) if quick else reps,
                    modes=modes, rounds=1 if quick else 2 * len(modes))
        if data is not None:
            path = OUT / (test + '.bin')
            path.write_bytes(data)
            info['fixtures'][test] = dict(bytes=len(data), sha256=digest(path),
                                          expected=oracle(kernel, data))
            case['fixture'] = test
        tests[test] = case

    for kernel, reps in zip(NAMES, [24576, 16384, 24, 128, 2048]):
        add(kernel, kernel, reps)
    add('socket', 'kv', 8192, 'socket')
    add('handoff', 'mq', 8192, 'handoff')
    rng = random.Random(57491)
    for n in (7, 255):
        payload = b''.join(bytes([i, n]) + rng.randbytes(n) for i in range(256))
        add(f'mq-{n}', 'mq', 16384 if n == 7 else 4096, data=payload)
    add('world-tail', 'world', 128, data=rng.randbytes(2 * 131073))
    add('kv-large', 'kv', 512, data=rng.randbytes(65536 * 4))
    return tests


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('flags', help='default, one rule or a comma-separated combination')
    parser.add_argument('--compiler', type=Path, default=build.COMPILER)
    parser.add_argument('--quick', action='store_true')
    args = parser.parse_args()
    if not __debug__ or not re.fullmatch('default|t[1-5](,t[1-5])*', args.flags):
        parser.error('use default or t1 through t5 with Python assertions enabled')
    info = cached_build()
    compiler = args.compiler.resolve()
    check, decisions = emit(compiler, '', 'control')
    if digest(check) != info['clust']['puro']['ir_sha256'] or decisions:
        raise RuntimeError('Disabling the new rules must reproduce the frozen IR')
    name = args.flags.replace(',', '-')
    modes = build.MODES + [name]
    compile_trial(info, compiler, None if name == 'default' else args.flags, name)
    if name == 'default':
        compile_trial(info, compiler, DEFAULT_RULES + ',t5', 'with-t5')
        modes.append('with-t5')
    elif 't3' in args.flags.split(','):
        compile_trial(info, compiler, 't1', 'scalar')
        modes.append('scalar')
    info['sources'][str((HERE / 'trials.py').relative_to(ROOT))] = digest(HERE / 'trials.py')
    prefix = 'smoke-' if args.quick else 'trial-'
    path = OUT / (prefix + name + '.json')
    rotate(info, None, plan(info, modes, args.quick), path, args.quick)
    data = json.loads(path.read_text())
    summarize(data, path.with_suffix('.csv'))
    groups = validate(data)
    controls = [m for m in ('puro', 'scalar', 'with-t5') if m in modes]
    for key in data['cases']:
        for old in controls:
            print(key, name, '/', old, *paired(groups[key, old], groups[key, name]))


if __name__ == '__main__':
    main()
