"""Build the same Rust process around five implementations and three diagnostics."""
import argparse
import json
import os
from pathlib import Path
import platform
import subprocess as sp

from corpus import HERE, OUT, ROOT, NAMES, digest, prepare, verify_file

COMPILER = ROOT / 'target/release/clust'
MODES = ['off', 'puro', 'rust', 'cpp', 'arm64']
EXTRA = ['puro-wrap', 'rust-wrap', 'direct']
RUST = ['rustc', '--edition=2021', '-Copt-level=3', '-Ctarget-cpu=native',
        '-Cpanic=abort', '-Ccodegen-units=1']
CLANG = ['clang', '-O3', '-mcpu=native', '-Wno-override-module', '-c']


def run(*cmd, **kw):
    sp.run(cmd, check=True, cwd=ROOT, **kw)


def link_flags():
    msgs = sp.check_output(['cargo', 'build', '--offline', '--locked', '--release',
                            '-p', 'clust-runtime', '--message-format=json'], cwd=ROOT)
    dirs = set()
    for message in map(json.loads, msgs.splitlines()):
        for filename in message.get('filenames', []):
            if filename.endswith('.rlib'):
                dirs.add('-Ldependency=' + os.path.dirname(filename))
    return ['--extern', 'clust_runtime=target/release/libclust_runtime.rlib', *sorted(dirs)]


def compile_clust(mode, source):
    src = OUT / (mode + '.cl')
    if mode == 'direct':
        a = source.index('pub extern "C" fn logs(')
        b = source.index('// Packed component', a)
        source = source[:a] + (HERE / 'direct.cl').read_text() + '\n' + source[b:]
    src.write_text(source)
    env = {k: v for k, v in os.environ.items() if not k.startswith('CLUST_')}
    # Keep the original control for the paired trials and the pinned IR follow-up.
    # trials.py default measures the shipping policy with both selectors unset.
    env.update(CLUST_PURO='off' if mode == 'off' else 'optimize', CLUST_PURO_TRIALS='',
               CLUST_RUSTC='/missing', CLUST_CARGO='/missing', CLUST_PURO_EXPLAIN='1')
    ir = OUT / (mode + '.ll')
    with ir.open('wb') as out:
        p = sp.run([COMPILER, 'emit-llvm', src, '--release',
                    '--overflow-checks=' + ('off' if mode == 'puro-wrap' else 'on')],
                   cwd=ROOT, env=env, stdout=out, stderr=sp.PIPE)
    if p.returncode:
        raise RuntimeError(p.stderr.decode())
    explanation = p.stderr.decode()
    (OUT / (mode + '.txt')).write_text(explanation)
    run(*CLANG, ir, '-o', OUT / (mode + '.o'))
    if mode in ('off', 'puro', 'direct', 'reserve'):
        # Redirect only Clust's vector calls in the separate diagnostic build.
        text = ir.read_text()
        assert 'declare ptr @realloc(' in text and 'declare void @free(' in text
        probe = OUT / (mode + '-probe.ll')
        probe.write_text(text.replace('@realloc(', '@probe_realloc(').replace('@free(', '@probe_free('))
        run(*CLANG, probe, '-o', OUT / (mode + '-probe.o'))
    return dict(ir_sha256=digest(ir), plans=[line for line in explanation.splitlines()
                if line.startswith('PURO m0::') and ('borrowed byte range' in line or 'forwarding readonly' in line)])


def verify(data, links, modes, probes):
    count = data['cases_per_build']
    fixtures = data['fixtures']

    def link(mode, *extra):
        run(*RUST, '-Coverflow-checks=yes', *links, HERE / 'driver.rs',
            '-Clink-arg=' + str(OUT / (mode + '.o')), *extra, '-Clink-arg=-lc++', '-o', OUT / mode)

    for mode in modes:
        link(mode)
        verified = sp.check_output([OUT / mode, 'verify', OUT / 'cases.bin'], timeout=30)
        assert int(verified) == count
        data['binaries'][mode] = digest(OUT / mode)
        print(mode, count, 'oracle matches', flush=True)
    for mode, names in probes.items():
        link(mode + '-probe', '-Clink-arg=' + str(OUT / 'probe.o'))
        data['vectors'][mode] = {}
        for name in names:
            i = NAMES.index(name)
            probe = sp.run([OUT / (mode + '-probe'), 'probe', OUT / (name + '.bin'), str(i),
                            '1', str(fixtures[name]['expected'])], capture_output=True, timeout=30)
            if probe.returncode:
                raise RuntimeError(probe.stderr)
            calls, requested, peak, live = map(int, probe.stderr.split())
            assert live == 0
            data['vectors'][mode][name] = dict(calls=calls, requested=requested, peak=peak, live=live)


def build(graph_from=None):
    if not __debug__ or platform.system() != 'Darwin' or platform.machine() != 'arm64':
        raise RuntimeError('Use Darwin arm64 with Python assertions enabled')
    OUT.mkdir(exist_ok=True, parents=True)
    links = link_flags()
    fixtures, graph = prepare(graph_from)
    count = verify_file()
    data = dict(compiler=digest(COMPILER), host=platform.platform(),
                compiler_version=sp.check_output([COMPILER, '--version'], text=True).strip(),
                clang=sp.check_output(['clang++', '--version'], text=True).splitlines()[0],
                rust=sp.check_output(['rustc', '-V'], text=True).strip(),
                graph=graph, fixtures=fixtures, cases_per_build=count, binaries={}, clust={}, vectors={})
    log = (HERE.parent / 'logquery/main.cl').read_text()
    shared = log[log.index('fn locate('):log.index('// A value above')]
    source = (HERE / 'kernels.cl').read_text().replace('// LOGQUERY_FUNCTIONS', shared)
    for mode in ('off', 'puro', 'puro-wrap', 'direct'):
        data['clust'][mode] = compile_clust(mode, source)
    run(*CLANG, HERE.parent / 'logquery/probe.c', '-o', OUT / 'probe.o')
    for mode in ('rust', 'rust-wrap'):
        run(*RUST, '-Coverflow-checks=' + ('yes' if mode == 'rust' else 'no'),
            '--crate-type=lib', '--emit=obj', HERE / 'reference.rs', '-o', OUT / (mode + '.o'))
    run('clang++', '-c', '-std=c++20', '-O3', '-mcpu=native', '-Wall', '-Wextra', '-Werror',
        HERE / 'reference.cpp', '-o', OUT / 'cpp.o')
    run('clang', '-c', '-arch', 'arm64', HERE / 'kernels.s', '-o', OUT / 'arm64.o')

    verify(data, links, MODES + EXTRA, {'off': NAMES, 'puro': NAMES, 'direct': ['logs']})
    sources = [*HERE.glob('*.rs'), *HERE.glob('*.cl'), HERE / 'reference.cpp', HERE / 'kernels.s',
               HERE / 'corpus.py', HERE / 'build.py', HERE.parent / 'logquery/main.cl',
               HERE.parent / 'logquery/probe.c', ROOT / 'target/release/libclust_runtime.rlib']
    data['sources'] = {str(p.relative_to(ROOT)): digest(p) for p in sorted(sources)}
    (OUT / 'build.json').write_text(json.dumps(data, indent=2) + '\n')
    print(data['vectors'], flush=True)
    return data


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--graph-from', type=Path, help='trial directory with the original CSR input')
    build(parser.parse_args().graph_from)
