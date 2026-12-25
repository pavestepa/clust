"""Combine paired measurements without pooling controls from different trials."""
import argparse
import csv
import json
from pathlib import Path
from statistics import median

from report import paired, validate

BASES = ('puro', 'rust', 'cpp', 'arm64')
RULES = ('t1', 't2', 't3', 't4', 't5')
RUNS = (*RULES, '-'.join(RULES))


def compare(directory):
    controls = None
    rows = []
    for mode in RUNS:
        data = json.loads((directory / f'trial-{mode}.json').read_text())
        groups = validate(data)
        build = data['build']
        cases = {test: tuple(case.get(k) for k in ('kernel', 'op', 'reps', 'fixture'))
                 for test, case in data['cases'].items()}
        identity = (build['compiler'], build['fixtures'], build['graph'], cases,
                    [build['binaries'][m] for m in BASES])
        if controls is None:
            controls = identity
        if data['quick'] or controls != identity:
            raise ValueError(f'Quick run or changed controls in {mode}')
        for test, case in data['cases'].items():
            def usec(m):
                return round(median(s['ns'] for s in groups[test, m]) / case['reps'] / 1000, 5)

            row = [mode, test, case['rounds'], usec(mode), *map(usec, BASES)]
            for m in (*BASES, 'scalar'):
                row.extend(paired(groups[test, m], groups[test, mode])
                           if m in case['modes'] else ('', '', ''))
            rows.append(row)
    header = ['trial', 'case', 'rounds', 'trial_us', *(m + '_us' for m in BASES)]
    for m in (*BASES, 'scalar'):
        header.extend([f'ratio_vs_{m}', f'low95_vs_{m}', f'high95_vs_{m}'])
    with (directory / 'comparison.csv').open('w', newline='') as f:
        writer = csv.writer(f, lineterminator='\n')
        writer.writerow(header)
        writer.writerows(rows)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    compare(parser.parse_args().directory)
