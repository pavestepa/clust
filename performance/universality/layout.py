"""Cross MQ entry offsets with three binaries that emitted the same loop."""
import json
import re
import subprocess as sp

import build
from corpus import HERE, OUT, digest
from measure import rotate
from report import paired, summarize, validate


def offset(mode):
    symbols = sp.check_output(['nm', '-n', OUT / mode], text=True)
    addr, = re.findall(r'^([0-9a-fA-F]+) T _mq$', symbols, re.M)
    return int(addr, 16) % 64


def body(asm):
    start = asm.index('\n_mq:')
    code = asm[start:asm.index('; -- End function', start)]
    # Clang allocates Mach-O optimization hints and basic-block labels
    # across functions. Preserve references to the same local label.
    ids = {}

    def local(match):
        return ids.setdefault(match[0], f'L{len(ids)}')

    return re.sub(r'L(?:loh|BB)\d+', local, code)


def main():
    data = json.loads((OUT / 'recheck.json').read_text())
    validate(data)
    info = data['build']
    modes = [*build.MODES, 't2', 't4']
    for name in modes:
        if digest(OUT / name) != info['binaries'][name]:
            raise ValueError(f'Changed binary {name}')
    origins = ('puro', 't2', 't4')
    offsets = {m: offset(m) for m in origins}
    print('Original entry offsets modulo 64', offsets, flush=True)
    if len(set(offsets.values())) != 3:
        raise ValueError('This build does not reproduce three different MQ offsets')
    reference = body((OUT / 'puro.s').read_text())
    extra = {}
    for mode in origins:
        asm = (OUT / f'{mode}.s').read_text()
        if body(asm) != reference or asm.count('\n_mq:') != 1:
            raise ValueError('The MQ instructions changed')
        for n in offsets.values():
            name = f'{mode}-at-{n}'
            path = OUT / (name + '.s')
            prefix = '\n\t.p2align\t6\n' + (f'\t.space\t{n}\n' if n else '')
            path.write_text(asm.replace('\n_mq:', prefix + '_mq:'))
            build.run('clang', '-c', '-arch', 'arm64', path, '-o', OUT / (name + '.o'))
            extra[name] = n
    build.verify(info, build.link_flags(), list(extra), {})
    for name, n in extra.items():
        if offset(name) != n:
            raise ValueError(f'Linker changed the requested offset of {name}')
    info['mq_offsets'] = {**offsets, **extra}
    info['sources'][str((HERE / 'layout.py').relative_to(build.ROOT))] = digest(HERE / 'layout.py')
    modes.extend(extra)
    tests = {k: dict(data['cases'][k], modes=modes, rounds=len(modes))
             for k in ('mq-255', 'mq', 'handoff')}
    for k in ('mq-255', 'mq'):
        if digest(OUT / (k + '.bin')) != info['fixtures'][k]['sha256']:
            raise ValueError(f'Changed fixture {k}')
    path = OUT / 'layout.json'
    rotate(info, None, tests, path, False)
    result = json.loads(path.read_text())
    groups = validate(result)
    summarize(result, path.with_suffix('.csv'))
    for mode in origins:
        for n in offsets.values():
            print(mode, n, *paired(groups['mq-255', f'{mode}-at-{offsets["puro"]}'],
                                   groups['mq-255', f'{mode}-at-{n}']))


if __name__ == '__main__':
    main()
