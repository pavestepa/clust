"""Check equal-work invariants before publishing compact observations."""
import csv
import hashlib
import json
from pathlib import Path
from statistics import median
import sys

from probes import ORDER
from release import TMP, SOURCE
from stages import LABELS

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from report import OUT, delta

DEST = OUT / 'rss'
NAME = 'compiler/ir_smoke.cl'


def read(path):
    with path.open() as stream:
        return [{k: v if k == 'tag' else int(v) for k, v in x.items()}
                for x in csv.DictReader(stream)]


def save(name, rows):
    with (DEST / name).open('w') as stream:
        writer = csv.DictWriter(stream, rows[0], lineterminator='\n')
        writer.writeheader()
        writer.writerows(rows)


def releases():
    rows = read(TMP / 'release.csv')
    assert len(rows) >= 10 and len(rows) % 2 == 0
    for i, row in enumerate(rows):
        assert row['pair'] == 1 + i // 2 and row['position'] == 1 + i % 2
        assert row['tag'] == ('old', 'new', 'new', 'old')[i % 4]
        assert row['samples'] and min(row['peak_rss'], row['peak_footprint']) > 0
    save('release.csv', rows)
    stats = {}
    for key in ('peak_rss', 'peak_footprint'):
        a, b = ([r[key] for r in rows if r['tag'] == tag] for tag in ('old', 'new'))
        ratios = [y / x for x, y in zip(a, b)]
        by_order = [y[key] / x[key] for x, y in zip(rows[::2], rows[1::2])]
        stats[key] = dict(old_median=median(a), new_median=median(b),
                          old_range=[min(a), max(a)], new_range=[min(b), max(b)],
                          paired_pct=delta(ratios, 20000),
                          excluding_first_pair_pct=delta(ratios[1:], 20000),
                          second_vs_first_pct=delta(by_order, 20000))
    return stats


def trace(tag):
    with (TMP / f'events-{tag}.csv').open() as stream:
        rows = list(csv.reader(stream))
    assert rows[-2][0] == 'end' and rows[-1][0] == 'peak'
    meta = dict(zip(('requests', 'frees', 'bytes', 'peak', 'peak_request', 'end_live', 'attempts'),
                    map(int, rows[-2][1:-1])), sha256=rows[-2][-1])
    stages = [dict(stage='startup', requests=0, live=0, peak=0)]
    for index, key, requests, live, peak in rows[1:-5]:
        assert int(index) == len(stages)
        stages.append(dict(stage=LABELS[int(key)], requests=int(requests), live=int(live), peak=int(peak)))
    assert len(stages) == len(rows[-1]) - 1
    for stage, amount in zip(stages, rows[-1][1:]):
        stage['last_request_at_peak'] = int(amount)
    assert sum(r['last_request_at_peak'] for r in stages) == meta['peak']
    assert meta['end_live'] == meta['attempts'] == 0
    sites = {}
    for i, label in enumerate(('first_visit', 'merge', 'output'), 1):
        prefix, site, count, size = rows[-6 + i]
        assert prefix == 'site' and int(site) == i
        sites[label] = dict(buffers=int(count), bytes=int(size))
    return meta, stages, sites


def check_trace():
    meta, phases, sites = trace('marked')
    for tag in ('old', 'new'):
        assert meta == trace(tag)[0]
        baseline = json.loads((OUT / f'{tag}.json').read_text())[NAME]
        assert hashlib.sha256(SOURCE.read_bytes()).hexdigest() == baseline['source']
        assert [meta[k] for k in ('requests', 'bytes', 'peak', 'end_live', 'attempts')] == baseline['check-alloc']
    marked = read(TMP / 'marked.csv')
    assert marked[-1]['key'] == -3 and marked[-1]['live'] == 0
    markers = [m for m in marked if m['key'] >= 0]
    assert len(markers) == len(phases)
    for row, marker in zip(phases, markers):
        assert row['stage'] == LABELS.get(marker['key'], 'startup')
        assert row['requests'] == marker['requests']
        for field in ('live', 'peak', 'rss', 'maxrss', 'footprint', 'reusable', 'compressed'):
            row['usable_' + field if field in ('live', 'peak') else field] = marker[field]
    save('phases.csv', phases)
    return meta, phases, sites


def exact_control(meta, phases):
    exact, marked, sites = trace('exact')
    assert all(meta[k] == exact[k] for k in ('requests', 'frees', 'attempts', 'end_live'))
    assert [(r['stage'], r['requests']) for r in phases] == [(r['stage'], r['requests']) for r in marked]
    rows = read(TMP / 'resident-exact.csv')
    end = rows[-1]
    assert end['key'] == -3 and not end['blocks'] and not end['live']
    assert all(end[k] == exact[k] for k in ('requests', 'frees', 'bytes', 'attempts'))
    assert [r['requests'] for r in rows if r['key'] >= 0] == [s['requests'] for s in marked]
    save('exact-control.csv', [
        dict(stage=base['stage'], requests=base['requests'], rounded_live=base['live'],
             exact_live=control['live'], rounded_peak=base['peak'], exact_peak=control['peak'])
        for base, control in zip(phases, marked)
    ])
    rounded = read(TMP / 'marked.csv')[-1]
    return dict(events=exact, slot_buffers_at_peak=sites,
                usable_peak=end['peak'], rounded_usable_peak=rounded['peak'],
                marked_rss=end['maxrss'], rounded_marked_rss=rounded['maxrss'])


def residency(meta, phases):
    validation = next(r['requests'] for r in phases if r['stage'] == 'validate')
    rows = []
    for i, tag in enumerate(ORDER, 1):
        data = read(TMP / f'resident-{i}-{tag}.csv')
        end = data[-1]
        assert end['key'] == -3 and not end['blocks'] and not end['live']
        assert all(end[k] == meta[k] for k in ('requests', 'bytes', 'attempts', 'frees'))
        peak = max(data, key=lambda x: x['rss'])
        near = min(data, key=lambda x: abs(x['requests'] - meta['peak_request']))
        check = min(data, key=lambda x: abs(x['requests'] - validation))
        for point, row in [('nearest_payload_peak', near), ('nearest_validation', check),
                           ('largest_sampled_rss', peak), ('end', end)]:
            rows.append(dict(run=i, tag=tag, point=point, **{k: row[k] for k in
                ('requests', 'live', 'peak', 'inuse', 'allocated', 'rss', 'maxrss',
                 'footprint', 'compressed', 'internal', 'reusable')}))
    save('residency.csv', rows)


if __name__ == '__main__':
    DEST.mkdir(exist_ok=True)
    stats = releases()
    meta, phases, sites = check_trace()
    residency(meta, phases)
    stats['events'] = meta
    stats['slot_buffers_at_peak'] = sites
    stats['exact_merge_control'] = exact_control(meta, phases)
    (DEST / 'summary.json').write_text(json.dumps(stats, indent=2) + '\n')
