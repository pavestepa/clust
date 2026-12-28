"""Recheck the short process replay with only two executables and balanced order."""
import csv
from hashlib import sha256
import json
from pathlib import Path
from statistics import median
import subprocess as sp

from selection_probe import WORK, order, pairs, runtime, save
from service_replay import HERE, bench, replay

MODES = ['f3', 'f2']
ROUNDS = 128


def summarize(path):
    data = json.loads(path.read_text())
    rows = data['samples']
    assert len(rows) == 2*ROUNDS
    assert len(set(data['text'].values())) == 1
    with path.with_suffix('.csv').open('w', newline='') as dest:
        writer = csv.writer(dest, lineterminator='\n')
        writer.writerow(['mode', 'rounds', 'rps', 'first_ms', 'second_ms', 'f3_pct', 'low95', 'high95'])
        for mode in MODES:
            group = [s for s in rows if s['mode'] == mode]
            assert [s['round'] for s in group] == list(range(1, ROUNDS+1))
            assert sorted(s['position'] for s in group) == [0]*(ROUNDS//2)+[1]*(ROUNDS//2)
            assert all(s['rps'] == round(data['requests']*1000/s['ms']) for s in group)
            change = runtime.paired(rows, 'f3', mode, 'rps')
            writer.writerow([mode, ROUNDS, median(s['rps'] for s in group),
                             *[round(median(s['ms'] for s in group if s['position'] == i), 4) for i in (0, 1)],
                             *(round(v, 4) for v in change)])
    print(path.with_suffix('.csv').read_text())


def measure():
    ref = json.loads((WORK/'replay.json').read_text())
    source, output = WORK/'short.http', WORK/'response.http'
    corpus, expected = bench.corpus(2048)
    source.write_bytes(corpus)
    assert pairs.digest(source) == ref['crud']['input_sha256']
    info = dict(script=pairs.digest(Path(__file__)), requests=len(expected), ir=ref['ir'],
                corpus=pairs.digest(source), text={}, binaries={}, samples=[])
    for mode in MODES:
        executable = HERE/mode
        assert pairs.digest(executable.with_suffix('.ll')) == ref['ir']
        assert pairs.digest(executable) == ref['binaries'][mode]
        info['binaries'][mode] = ref['binaries'][mode]
        # The leading line names the file. Keep only the address and bytes.
        text = sp.check_output(['otool', '-t', executable]).splitlines()[2:]
        assert len(text) > 100
        info['text'][mode] = sha256(b'\n'.join(text)).hexdigest()
    for r in range(ROUNDS+1):
        for pos, mode in enumerate(order(max(r-1, 0), len(MODES), MODES)):
            with source.open('rb') as src, output.open('wb') as dst:
                ms, _ = bench.timed([HERE/mode], replay.BATCH, src, dst)
            assert pairs.digest(output) == ref['crud']['output_sha256'][mode]
            if r:
                info['samples'].append(dict(mode=mode, round=r, position=pos, ms=ms,
                                            rps=round(len(expected)*1000/ms)))
    path = WORK/'order.json'
    save(path, info)
    summarize(path)


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    measure()
