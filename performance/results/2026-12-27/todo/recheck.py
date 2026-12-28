"""Repeat the two Clust application executables without changing layout or inputs."""
import json
from statistics import median

from semantic_replay import WORK, OUT, bench, pairs, replay, runtime, save, steady

original = json.loads((OUT/'replay.json').read_text())
modes = {m: WORK/m for m in ['a3', 'puro']}
for name, path in modes.items():
    assert pairs.digest(path) == original['binaries'][name]
replay.OUT = WORK
data = {}
for group, generate, rounds in [('crud', lambda: bench.corpus(2048), 60), ('steady', steady, 32)]:
    result = replay.replay(modes, *generate(), rounds)
    assert result['input_sha256'] == original[group]['input_sha256']
    rows = []
    for mode, samples in result['samples'].items():
        assert result['output_sha256'][mode] == original[group]['output_sha256'][mode]
        assert len(samples) == rounds
        for i, observation in enumerate(samples):
            rows.append(dict(mode=mode, round=i+1, rps=result['requests']*1000/observation['ms']))
    result['a3_rps_pct'] = runtime.paired(rows, 'a3', 'puro', 'rps')
    result['median_rps'] = {mode: median(s['rps'] for s in rows if s['mode']==mode) for mode in modes}
    print(group, result['a3_rps_pct'], result['median_rps'])
    data[group] = result
save(OUT/'recheck.json', data)
