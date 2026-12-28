"""Vary only record boundaries for the two ClustLog passes in compose_focus."""
from hashlib import sha256
from itertools import islice
from pathlib import Path
import re
from statistics import median

import composition as c
from compose_checks import oracle
from corpus import log_block
from semantic import OUT, digest, measure, paired


def datasets():
    original = log_block(0)
    assert b';' not in original
    mixed = bytearray(original)
    for boundary in islice(re.finditer(b'\n', original), 0, None, 2):
        mixed[boundary.start()] = ord(';')
    return {'lines': original, 'mixed': bytes(mixed), 'semicolons': original.replace(b'\n', b';')}


def describe(data):
    return dict(bytes=len(data), sha256=sha256(data).hexdigest(),
                lines=data.count(b'\n'), semicolons=data.count(b';'),
                expected=oracle('logs-logs', data))


def summarize(raw):
    assert raw['complete'] and set(raw['cases']) == {'lines', 'mixed', 'semicolons'}
    result = {}
    for name, plan in raw['cases'].items():
        assert plan['kernel'] == 'logs' and plan['fixture'] == 'composition-'+name
        groups = {}
        for mode in c.MODES:
            group = [s for s in raw['samples'] if s['test'] == name and s['mode'] == 'composed-first-'+mode]
            assert [r['round'] for r in group] == list(range(1, plan['rounds']+1))
            assert sorted(r['position'] for r in group) == sorted(list(range(len(c.MODES)))*3)
            assert all(r['ns'] > 0 and r['peak_rss_bytes'] > 0 for r in group)
            groups[mode] = group
        result[name] = {m:dict(us=round(median(r['ns'] for r in g)/plan['reps']/1000, 5),
                               peak_mib=round(median(r['peak_rss_bytes'] for r in g)/2**20, 3),
                               ratio=list(paired(g, groups[c.STAGE]))) for m, g in groups.items()}
    assert len(raw['samples']) == sum(plan['rounds']*len(c.MODES) for plan in raw['cases'].values())
    return result


def run():
    ref = c.read(c.WORK/'paired.json')
    assert ref['complete']
    plan = ref['cases']['logs']
    binaries = {m:digest(OUT/m) for m in plan['modes']}
    assert all(sha == ref['build']['binaries'][m] for m, sha in binaries.items())
    info = dict(compiler=ref['build']['compiler'], script=digest(Path(__file__)), binaries=binaries, fixtures={})
    tests = {}
    for name, data in datasets().items():
        fixture = 'composition-'+name
        (OUT/(fixture+'.bin')).write_bytes(data)
        info['fixtures'][fixture] = describe(data)
        tests[name] = dict(plan, fixture=fixture)
    for k, v in ref['build']['fixtures']['logs'].items():
        assert info['fixtures']['composition-lines'][k] == v
    path = c.WORK/'separators.json'
    measure.rotate(info, None, tests, path, False)
    data = c.read(path)
    data['comparisons'] = summarize(data)
    c.save(path, data)
    for key, row in data['comparisons'].items():
        print(key, row[c.PRIOR]['ratio'])


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Assertions required')
    c.setup()
    run()
