"""Measure standalone object builds and the standalone Todo app on Darwin."""
from hashlib import sha256
from pathlib import Path
import argparse
import csv
import json
import os
import platform
import shutil
from statistics import median
import subprocess as sp
import sys
import tempfile
import time

from semantic import OUT, HERE, ROOT, NAMES, build, digest, paired
sys.path.insert(0, str(HERE.parent/'todo'))
import backend_bench as replay
from service_replay import PROGRAM as TODO, WORK as PRIOR
from semantic_bench import order, save

WORK = OUT/'review'
COMPILER = ROOT/'target/release/clust'
MODES = ['a7', 'a6', 'f3', 'puro', 'coli', 'rust', 'cpp', 'arm64']
CASES = [*NAMES, 'todo']
BASE = {k:v for k,v in os.environ.items() if not k.startswith(('CLUST_', 'TODO_'))}
CLANG = ['clang', '-O3', '-mcpu=native', '-Wno-override-module']
CARGO = PRIOR/'rust/release'


def kernel(case, language):
    # Extract the measured functions without unrelated exports. The log
    # helpers have already been included in the generated primary source.
    file, starts = {
        'cl': (OUT/'kernels.cl', ['pub extern "C" fn kv', 'fn deliver(', 'fn locate(',
                                'pub extern "C" fn world', 'fn word(']),
        'rs': (HERE/'reference.rs', ['kernel!(kv,', 'kernel!(mq,', 'fn find(', 'kernel!(world,', 'kernel!(graph,']),
        'cpp': (HERE/'reference.cpp', ['extern "C" sum '+n+'(' for n in NAMES]),
        's': (HERE/'kernels.s', ['.p2align 4\n.globl _'+n+'\n' for n in NAMES]),
    }[language]
    source = file.read_text()
    boundaries = [source.index(k) for k in starts]+[len(source)]
    assert sorted(boundaries) == boundaries
    i = NAMES.index(case)
    prefix = source[:boundaries[0]] if language != 'cl' else source.splitlines()[0]+'\n'
    base = prefix + source[boundaries[i]:boundaries[i+1]]
    if language == 's' and case == 'world':
        # The world and graph exports share a single allocation-failure exit.
        base += source[source.index('Lfail:'):]
    # The second version increments just the observable final result.
    if language in ('cl', 'cpp'):
        stem, sep, end = base.rpartition('return ')
        assert sep and end.split(';')[0] in ('count', 'total', 'result')
        edit = stem+sep+end.replace(';', ' + 1;', 1)
    elif language == 'rs':
        edit = base.replace('            $body\n', '            ($body) + 1u64\n')
    else:
        edit = base.replace('    ret\n', '    add x0, x0, #1\n    ret\n')
    assert base != edit
    return base, edit


def hyper_flags():
    # Keep the exact prebuilt crates from the timed standalone control.
    deps = sorted({p.parent for p in CARGO.rglob('*') if p.suffix in ('.rlib', '.dylib')})
    flags = ['rustc', '--edition=2021', '-Copt-level=3', '-Coverflow-checks=on']
    evidence = {}
    for folder in deps:
        flags.extend(['-L', 'dependency='+str(folder)])
    for name in ('serde', 'serde_json', 'hyper', 'hyper_util', 'http_body_util', 'tokio'):
        lib, = CARGO.rglob('lib'+name+'-*.rlib')
        flags.extend(['--extern', name+'='+str(lib)])
        evidence[name] = digest(lib)
    return flags, evidence


def todo(language, work):
    base = {'cl':TODO, 's':replay.HERE/'direct.s', 'rs':replay.HERE/'domain.rs'}[language].read_text()
    if language == 'rs':
        src = work/'axum/src'
        src.mkdir(parents=True)
        for file in ('api.rs','hyper_server.rs'):
            shutil.copyfile(replay.HERE/'axum/src'/file, src/file)
    limit = 'cmp x23, #4096' if language == 's' else '== 4096'
    assert base.count(limit) == 1
    return base, base.replace(limit, limit[:-1]+'5')


def timed(cmd, env, target=None):
    with tempfile.TemporaryFile() as err:
        with (target.open('wb') if target else tempfile.TemporaryFile()) as out:
            start = time.monotonic_ns()
            with sp.Popen(cmd, cwd=ROOT, env=env, stdout=out, stderr=err) as p:
                _, status, usage = os.wait4(p.pid, 0)
                ns = time.monotonic_ns()-start
                p.returncode = os.waitstatus_to_exitcode(status)
        err.seek(0)
        log = err.read()
    if p.returncode or b'emission fallback' in log or b'PURO rejected physical' in log:
        raise RuntimeError((cmd, log.decode()[-1500:]))
    return dict(ns=ns, rss_bytes=usage.ru_maxrss)


def compile_one(mode, lang, app, src, dest, depflags):
    steps = {}
    if lang == 'cl':
        ir = src.with_suffix('.ll')
        env = dict(BASE, CLUST_RUSTC='/missing', CLUST_CARGO='/missing',
                   CLUST_PURO='off' if mode=='coli' else 'optimize')
        if mode not in ('puro', 'coli'):
            env['CLUST_SEMANTIC'] = mode
        steps['emit'] = timed([COMPILER, 'emit-llvm', src, '--release','--overflow-checks=on'], env, ir)
        stages = [PRIOR/'transport.o'] if app else ['-c']
        steps['clang'] = timed([*CLANG, ir, *stages, '-o', dest], BASE)
    elif lang == 'rs':
        flags = list(depflags if app else [*build.RUST, '-Coverflow-checks=on','--crate-type=lib','--emit=obj'])
        flags.extend(['-Cincremental='+str(src.parent/'inc')])
        steps['rustc'] = timed([*flags, src.parent/'axum/src/hyper_server.rs' if app else src, '-o', dest], BASE)
    elif lang == 'cpp':
        steps['cpp'] = timed(['clang++','-std=c++20','-O3','-mcpu=native','-c',src,'-o',dest], BASE)
    else:
        steps['asm'] = timed([*CLANG, src, *([] if app else ['-c']), '-o',dest], BASE)
    assert dest.stat().st_size>0
    return dict(steps=steps, ns=sum(r['ns'] for r in steps.values()),
                rss_bytes=max(r['rss_bytes'] for r in steps.values()), size=dest.stat().st_size)


def validate(case, exe, changed, expected):
    if case == 'todo':
        replay.verify_limit(exe, 4095 if changed else 4096)
        return
    # Link only outside the timer. The Rust host checks the same return value
    # from each separately compiled object without sharing an implementation.
    driver = exe.parent/'check.rs'
    driver.write_text('extern "C" { fn '+case+'(p:*const u8, n:usize)->u64; }\n'
                      'fn main(){ let d=std::fs::read(std::env::args().nth(1).unwrap()).unwrap();'
                      'assert_eq!(unsafe{'+case+'(d.as_ptr(),d.len())},'+str(expected+int(changed))+'u64); }\n')
    test = exe.parent/'check'
    sp.run(['rustc','--edition=2021','-Cpanic=abort', driver, '-Clink-arg='+str(exe), '-Clink-arg=-lc++',
            '-o', test], check=True)
    sp.run([test, OUT/(case+'.bin')], check=True)


def modes(case):
    return [m for m in MODES if case!='todo' or m!='cpp']


def collect(path, cases):
    depflags, deps = hyper_flags()
    fixtures = json.loads((OUT/'a6.json').read_bytes())['build']['fixtures']
    versions = {name:sp.check_output([name, '--version'], text=True).splitlines()[0]
                for name in ('clang','clang++','rustc')}
    versions[COMPILER.name] = sp.check_output([COMPILER, '--version'], text=True).strip()
    info = dict(compiler=digest(COMPILER), script=digest(Path(__file__)), host=platform.platform(),
                tools=versions,
                crates=deps, transport=digest(PRIOR/'transport.o'), inputs={}, samples=[])
    for case in cases:
        app = case == 'todo'
        names = modes(case)
        info['inputs'][case] = {}
        for r in range(len(names)+1):
            for position, mode in enumerate(order(max(r-1, 0), len(names), names)):
                lang = {'rust':'rs', 'cpp':'cpp', 'arm64':'s'}.get(mode, 'cl')
                with tempfile.TemporaryDirectory(dir=WORK) as tmp:
                    work = Path(tmp)
                    versions = todo(lang, work) if app else kernel(case, lang)
                    src = work/('domain.'+lang)
                    output = work/('service' if app else 'case.o')
                    hashes = [sha256(t.encode()).hexdigest() for t in versions]
                    assert hashes == info['inputs'][case].setdefault(lang, hashes)
                    for changed, text in enumerate(versions):
                        src.write_text(text)
                        sample = compile_one(mode, lang, app, src, output, depflags)
                        if not r:
                            validate(case, output, changed, None if app else fixtures[case]['expected'])
                        else:
                            info['samples'].append(dict(case=case, mode=mode, round=r, position=position,
                                                        edit=changed, **sample))
        save(path, info)
        print(case, len(info['samples']), flush=True)
    info['complete'] = cases == CASES
    save(path, info)
    if info['complete']:
        summarize(path)


def summarize(path):
    info = json.loads(path.read_bytes())
    assert info['complete'] and len(info['samples']) == sum(2*len(modes(c))**2 for c in CASES)
    with path.with_suffix('.csv').open('w',newline='') as f:
        writer = csv.writer(f, lineterminator='\n')
        writer.writerow(['case','mode','build','rounds','ms','peak_mib','emit_ms','emit_mib',
                         'time_vs_puro','low95','high95'])
        for case in CASES:
            names = modes(case)
            for edit in (0,1):
                group = [s for s in info['samples'] if s['case']==case and s['edit']==edit]
                base = [s for s in group if s['mode']=='puro']
                for mode in names:
                    rows = [s for s in group if s['mode']==mode]
                    assert [s['round'] for s in rows]==list(range(1,len(names)+1))
                    assert sorted(s['position'] for s in rows)==list(range(len(names)))
                    for s in rows:
                        assert s['ns']==sum(v['ns'] for v in s['steps'].values())>0
                        assert s['rss_bytes']==max(v['rss_bytes'] for v in s['steps'].values())>0
                    def stat(key, divisor, values=rows):
                        return round(median(s[key] for s in values)/divisor, 4)
                    emission = [s['steps']['emit'] for s in rows if 'emit' in s['steps']]
                    writer.writerow([case,mode,'edited' if edit else 'clean',len(rows),
                                     stat('ns',1e6),stat('rss_bytes',2**20),
                                     stat('ns',1e6,emission) if emission else '',
                                     stat('rss_bytes',2**20,emission) if emission else '', *paired(rows,base)])


if __name__ == '__main__':
    if not __debug__ or platform.system()!='Darwin' or platform.machine()!='arm64':
        raise RuntimeError('Use Darwin ARM64 with assertions enabled')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--case',choices=CASES)
    args = parser.parse_args()
    WORK.mkdir(exist_ok=True, parents=True)
    collect(WORK/('build-'+args.case+'.json' if args.case else 'builds.json'), [args.case] if args.case else CASES)
