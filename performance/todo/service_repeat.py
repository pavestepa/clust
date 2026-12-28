"""Recheck the short batch using unchanged Clust executables from the service study."""
from hashlib import sha256
import json
from pathlib import Path
import subprocess as sp
from statistics import median

from service_replay import HERE, OUT, WORK, bench, pairs, replay, runtime, save


def summarize(run):
    rows = [dict(mode=name, round=i+1, rps=run['requests']*1000/s['ms'])
            for name, group in run['samples'].items() for i, s in enumerate(group)]
    assert len(rows) == 72 * 3 and all(len(group) == 72 for group in run['samples'].values())
    return {name: dict(rps=median(s['rps'] for s in rows if s['mode'] == name),
                       relative_to_a3=runtime.paired(rows, name, 'a3', 'rps'))
            for name in run['samples']}


def measure():
    exes = {'a3': WORK / 'a3', 'f0': HERE / 'f0', 'f1': HERE / 'f1'}
    refs = {s: json.loads((OUT / (s+'-replay.json')).read_text()) for s in ('f0', 'f1')}
    binaries = {s: pairs.digest(p) for s, p in exes.items()}
    text = {}
    for s, p in exes.items():
        raw = sp.check_output(['otool', '-s', '__TEXT', '__text', p]).splitlines()
        assert len(raw) > 10
        text[s] = sha256(b'\n'.join(raw[2:]) + b'\n').hexdigest()
    assert len(set(text.values())) == 1
    for s, ref in refs.items():
        assert ref['binaries']['candidate'] == binaries[s]
        assert ref['binaries']['a3'] == binaries['a3']
    replay.OUT = HERE
    run = replay.replay(exes, *bench.corpus(2048), 72)
    assert run['input_sha256'] == refs['f0']['crud']['input_sha256']
    assert run['output_sha256']['a3'] == refs['f0']['crud']['output_sha256']['a3']
    result = summarize(run)
    save(OUT / 'repeat.json', dict(script=pairs.digest(Path(__file__)), binaries=binaries,
                                   text_dump=text, run=run, summary=result))
    print(result)


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    measure()
