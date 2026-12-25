"""Validate the rotation, reduce timed observations and print paired contrasts."""
import argparse
import csv
import json
from pathlib import Path
import random
from statistics import median


def paired(a, b):
    """Throughput ratio b/a for the same amount of work in each round."""
    if len(a) != len(b) or not a:
        raise ValueError('Unpaired observations')
    x = [left['ns'] / right['ns'] for left, right in zip(a, b)]
    point = median(x)
    if len(x) == 1:
        return (round(point, 5), '', '')
    rng = random.Random(14791)
    boot = sorted(median(rng.choices(x, k=len(x))) for _ in range(5000))
    return tuple(round(v, 5) for v in (point, boot[125], boot[4874]))


def validate(data):
    if not data['complete'] or not data['cases']:
        raise ValueError('Incomplete run')
    groups = {}
    seen = set()
    for test, case in data['cases'].items():
        modes = case['modes']
        if (len(modes) != len(set(modes)) or not {'off', 'puro'}.issubset(modes)
                or case['reps'] < 1 or case['rounds'] < 1):
            raise ValueError(f'Invalid plan for {test}')
        if not data['quick'] and case['rounds'] % len(modes):
            raise ValueError(f'Incomplete rotation for {test}')
        for mode in modes:
            if mode not in data['build']['binaries']:
                raise ValueError('Missing executable hash')
            groups[test, mode] = []
    for row in data['samples']:
        key = (row['test'], row['mode'])
        case = data['cases'][row['test']]
        i = row['round']
        pos = row['position']
        signature = (key[0], i, pos)
        if (signature in seen or not 0 <= pos < len(case['modes']) or
                i != len(groups[key]) + 1 or row['ns'] <= 0 or row['peak_rss_bytes'] <= 0):
            raise ValueError(f'Invalid measurement {row}')
        seen.add(signature)
        groups[key].append(row)
    for (test, mode), samples in groups.items():
        case = data['cases'][test]
        n = len(case['modes'])
        if len(samples) != case['rounds']:
            raise ValueError(f'Missing samples for {test} {mode}')
        if not data['quick'] and sorted(x['position'] for x in samples) != sorted(
                i % n for i in range(len(samples))):
            raise ValueError(f'Unbalanced rotation for {test} {mode}')
    return groups


def work(data, case):
    fixtures = data['build']['fixtures']
    size = fixtures[case.get('fixture', case['kernel'])]['bytes']
    return {
        'kv': (size / 4e6, 'M commands/s'),
        'mq': (256e-6, 'M frames/s'),
        'logs': (size / 2**30, 'GiB/s'),
        'world': (32 * size / 2e9, 'G updates/s'),
        'graph': (data['build']['graph']['visited_edges'] / 1e6, 'M edges/s'),
    }[case['kernel']]


def summarize(data, path):
    groups = validate(data)
    with path.open('w', newline='') as f:
        writer = csv.writer(f, lineterminator='\n')
        writer.writerow(['case', 'mode', 'rounds', 'calls_per_round', 'median_us_per_call',
                         'rate', 'unit', 'paired_speedup_vs_off', 'low95', 'high95',
                         'paired_speedup_vs_puro', 'low95_vs_puro', 'high95_vs_puro',
                         'process_cpu_ms', 'peak_rss_mib'])
        for (test, mode), rows in groups.items():
            case = data['cases'][test]
            calls = case['reps']
            amount, unit = work(data, case)
            ns = median(r['ns'] for r in rows) / calls
            ratio = paired(groups[test, 'off'], rows)
            vs_puro = paired(groups[test, 'puro'], rows)
            cpu = median(r['cpu_us'] for r in rows) / 1000
            rss = median(r['peak_rss_bytes'] for r in rows) / 2**20
            writer.writerow([test, mode, len(rows), calls, round(ns / 1000, 5),
                             round(amount * 1e9 / ns, 4), unit, *ratio, *vs_puro,
                             round(cpu, 3), round(rss, 3)])
    print('Paired throughput ratios and 95% bootstrap intervals')
    for test in data['cases']:
        print(test, 'PURO / off', *paired(groups[test, 'off'], groups[test, 'puro']))
        for candidate in ('puro', 'direct', 'bounded', 'reserve', 'high-first'):
            if (test, candidate) in groups:
                for reference in ('rust', 'cpp', 'arm64'):
                    if (test, reference) in groups:
                        print(test, candidate, '/', reference,
                              *paired(groups[test, reference], groups[test, candidate]))
        for mode in ('direct', 'bounded', 'reserve', 'high-first'):
            if (test, mode) in groups:
                print(test, mode, '/ PURO', *paired(groups[test, 'puro'], groups[test, mode]))
        if (test, 'puro-wrap') in groups:
            for mode in ['puro', 'rust']:
                print(test, mode, 'wrap / checked',
                      *paired(groups[test, mode], groups[test, mode + '-wrap']))
    for old, new in [('oneshot', 'socket'), ('copy', 'handoff')]:
        if old not in data['cases'] or new not in data['cases']:
            continue
        for mode in data['cases'][new]['modes']:
            print(mode, new, '/', old, *paired(groups[old, mode], groups[new, mode]))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('samples', type=Path)
    parser.add_argument('csv', type=Path)
    args = parser.parse_args()
    summarize(json.loads(args.samples.read_text()), args.csv)
