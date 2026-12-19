"""Link and run the isolated, untimed frontends after the CLI comparison."""
import hashlib
from pathlib import Path
import subprocess as sp

from release import ARGS, TMP, WORK
import stages

HERE = Path(__file__).parent
ORDER = ('old', 'new', 'new', 'old', 'new', 'old', 'old', 'new')


def probe(kind, tag):
    obj = {'marked': TMP / 'stages.o', 'exact': TMP / 'exact.o'}.get(tag, WORK / tag / 'alloc.o')
    exe = TMP / f'{kind}-{tag}'
    sp.run(['clang', '-O2', '-Wall', '-Wextra', 'compiler/io.c',
            'compiler/bootstrap/share.c', 'compiler/bootstrap/reuse.c',
            HERE / f'{kind}.c', obj, '-o', exe], check=True)
    return exe


def run(exe, name):
    with (TMP / f'{name}.csv').open('wb') as log:
        proc = sp.run([exe, *ARGS], stdout=sp.PIPE, stderr=log, check=True)
    assert proc.stdout == b'type check passed\n'


def exact_control():
    stages.build(WORK, exact=True)
    for kind in ('events', 'resident'):
        run(probe(kind, 'exact'), f'{kind}-exact')


if __name__ == '__main__':
    TMP.mkdir(exist_ok=True)
    assert hashlib.sha256((WORK / 'old/driver.ll').read_bytes()).hexdigest() == 'dbe523cfbd12f18270be2ce49534d9257fcd24be3807f4601278a4dbfd95ba4e'
    stages.build(WORK)
    for tag in ('marked', 'old', 'new'):
        run(probe('events', tag), f'events-{tag}')
    run(probe('resident', 'marked'), 'marked')
    probes = {tag: probe('resident', tag) for tag in ('old', 'new')}
    for i, tag in enumerate(ORDER, 1):
        run(probes[tag], f'resident-{i}-{tag}')
    exact_control()
