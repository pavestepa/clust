"""Re-run the same binaries together to check for indirect layout effects."""
import argparse
import json

from corpus import OUT, digest
from measure import rotate
from report import paired, summarize, validate


def isolated_trials():
    variants = ['t2', 't4', 't5']
    modes = ['off', 'puro', 'rust', 'cpp', 'arm64', *variants]
    cases = ['mq-255', 'mq', 'kv', 'socket', 'handoff']
    previous = [json.loads((OUT / f'trial-{v}.json').read_text()) for v in variants]
    info = previous[0]['build']
    tests = {k: dict(previous[0]['cases'][k], modes=modes, rounds=3 * len(modes)) for k in cases}
    for v, data in zip(variants, previous):
        validate(data)
        build = data['build']
        for field in ('fixtures', 'sources', 'compiler'):
            if info[field] != build[field]:
                raise ValueError(f'Different {field}')
        for name in modes[:5]:
            if info['binaries'][name] != build['binaries'][name]:
                raise ValueError(f'Different {name} control')
        for field in ('binaries', 'clust', 'vectors'):
            info[field][v] = build[field][v]
    return info, tests, modes, variants


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--default', action='store_true', help='repeat the selected profile and T5')
    args = parser.parse_args()
    if args.default:
        data = json.loads((OUT / 'trial-default.json').read_text())
        validate(data)
        info = data['build']
        variants = ['default', 'with-t5']
        cases = ['mq-255', 'mq-7', 'kv', 'kv-large', 'socket', 'handoff']
        modes = data['cases']['handoff']['modes']
        tests = {k: dict(data['cases'][k], rounds=3 * len(modes)) for k in cases}
        if data['quick'] or any(c['modes'] != modes for c in tests.values()):
            raise ValueError('Expected a complete default comparison with common modes')
    else:
        info, tests, modes, variants = isolated_trials()
    for name in modes:
        if digest(OUT / name) != info['binaries'][name]:
            raise ValueError(f'Stale binary {name}')
    for case in tests.values():
        name = case.get('fixture', case['kernel'])
        if digest(OUT / (name + '.bin')) != info['fixtures'][name]['sha256']:
            raise ValueError(f'Stale fixture {name}')
    path = OUT / ('recheck-default.json' if args.default else 'recheck.json')
    rotate(info, None, tests, path, False)
    data = json.loads(path.read_text())
    summarize(data, path.with_suffix('.csv'))
    groups = validate(data)
    for name in tests:
        if args.default:
            print(name, "T5 / default", *paired(groups[name, "default"], groups[name, "with-t5"]))
        for v in variants:
            print(name, v, *paired(groups[name, 'puro'], groups[name, v]))


if __name__ == '__main__':
    main()
