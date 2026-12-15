"""Measure standalone Clust/LLVM and Rust release executables on macOS."""
import csv
import hashlib
import os
from pathlib import Path
import platform
import shutil
import subprocess as sp
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = Path(sys.argv[1]).resolve()
OUT.mkdir(parents=True, exist_ok=True)
if (OUT / 'samples.csv').exists():
    sys.exit('Use a new output directory to avoid overwriting previous measurements.')
CASES = sys.argv[2:] or ['collatz', 'vec_reuse', 'vec_axpy', 'array_sum', 'point_step', 'fib', 'lcg', 'class_alloc', 'array_axpy', 'runtime_dot']
if sys.platform != 'darwin':
    sys.exit('This runner reports Darwin wait4 RSS in bytes.')


def run(binary, case):
    with tempfile.TemporaryFile() as output, tempfile.TemporaryFile() as source:
        actions = [(os.POSIX_SPAWN_DUP2, output.fileno(), 1)]
        if case == 'runtime_dot':
            source.write(b'A9Z')
            source.seek(0)
            actions.append((os.POSIX_SPAWN_DUP2, source.fileno(), 0))
        start = time.perf_counter_ns()
        pid = os.posix_spawn(str(binary), [str(binary)], os.environ, file_actions=actions)
        _, status, usage = os.wait4(pid, 0)
        ms = (time.perf_counter_ns() - start) / 1e6
        if not os.WIFEXITED(status):
            raise RuntimeError((binary, status))
        output.seek(0)
        return ms, usage.ru_maxrss, (os.WEXITSTATUS(status), output.read().decode())


def measure(case, directory, writer, stream):
    languages = ['Clust', 'Rust']
    expected = None
    for stage, rounds in [('build', 8), ('run', 12)]:
        for iteration in range(rounds + 1):
            order = languages if iteration % 2 else languages[::-1]
            for position, lang in enumerate(order, 1):
                binary = directory / (case + '-' + lang)
                rss = code = stdout = ''
                if stage == 'build':
                    if lang == 'Clust':
                        cmd = [ROOT / 'target/release/clust', 'build', HERE / (case + '.cl'),
                               '--release', '--overflow-checks=off']
                    else:
                        cmd = [shutil.which('rustc'), '-C', 'opt-level=3', '-C', 'overflow-checks=off',
                               HERE / (case + '.rs')]
                    env = dict(os.environ, CLUST_RUSTC=str(directory / 'missing-rustc'),
                               CLUST_CARGO=str(directory / 'missing-cargo'))
                    binary.unlink(missing_ok=True)
                    args = list(map(str, cmd + ['-o', binary]))
                    actions = [(os.POSIX_SPAWN_OPEN, 1, os.devnull, os.O_WRONLY, 0)]
                    start = time.perf_counter_ns()
                    pid = os.posix_spawn(args[0], args, env, file_actions=actions)
                    _, status, usage = os.wait4(pid, 0)
                    ms = (time.perf_counter_ns() - start) / 1e6
                    if status:
                        raise RuntimeError((args, status))
                    rss = usage.ru_maxrss
                else:
                    ms, rss, result = run(binary, case)
                    if expected is None:
                        expected = result
                    if result != expected:
                        raise RuntimeError((case, lang, result, expected))
                    code, stdout = result
                writer.writerow([case, stage, iteration, position, lang, ms, rss,
                                 binary.stat().st_size, code, stdout.strip()])
                stream.flush()
    print(case, expected, flush=True)


with (OUT / 'environment.txt').open('w') as log:
    print(platform.platform(), platform.python_version(), file=log)
    for cmd in [['git', 'rev-parse', 'HEAD'], ['clang', '--version'], ['rustc', '-vV']]:
        print(sp.check_output(cmd, cwd=ROOT, text=True).strip(), file=log)
    for name in CASES:
        for suffix in ['.cl', '.rs']:
            path = HERE / (name + suffix)
            print(hashlib.sha256(path.read_bytes()).hexdigest(), path.name, file=log)
with tempfile.TemporaryDirectory() as temp, (OUT / 'samples.csv').open('x') as stream:
    writer = csv.writer(stream, lineterminator='\n')
    writer.writerow(['case', 'phase', 'round', 'position', 'language', 'wall_ms',
                     'maxrss_bytes', 'binary_bytes', 'exit', 'stdout'])
    for case in CASES:
        measure(case, Path(temp), writer, stream)
