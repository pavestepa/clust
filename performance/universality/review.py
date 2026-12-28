"""A7 reruns both frozen CPU suites in the same rotation as A4, A5 and A6."""
import json
from pathlib import Path
import platform

import advance
from semantic import OUT, ROOT, digest

WORK = OUT/'review'
ARCHIVE = Path(__file__).resolve().parents[1]/'results/2026-12-27/advance'
COMPILER = ROOT/'target/release/clust'


def check_controls():
    # Keep the original A4-A6 runner and its archived digest intact.
    assert advance.STAGES == ['a4', 'a5', 'a6']
    for prefix in ('', 'alt-'):
        for name in advance.STAGES:
            path = prefix+name+'.json'
            assert digest(OUT/path) == digest(ARCHIVE/path)
    advance.STAGES = [*advance.STAGES, 'a7']


def measure():
    check_controls()
    WORK.mkdir(exist_ok=True)
    for prefix in ('', 'alt-'):
        advance.run(COMPILER, 'a7', prefix)
        stem = prefix+'a7'
        data = json.loads((OUT/(stem+'.json')).read_bytes())
        meta = data['build']
        assert meta['same_object'] and meta['candidate_ir'] == meta['f3_ir']
        assert any('rejected=index32 reason=measured-regression' in s for s in meta['plans'])
        meta['runner'] = digest(Path(__file__))
        meta['object'] = digest(OUT/(stem+'-app.o'))
        meta['a6_object'] = digest(OUT/(prefix+'a6-app.o'))
        assert meta['object'] != meta['a6_object']
        (WORK/(stem+'.json')).write_text(json.dumps(data, separators=(',', ':'))+'\n')
        (WORK/(stem+'.csv')).write_bytes((OUT/(stem+'.csv')).read_bytes())


if __name__ == '__main__':
    if not __debug__ or platform.system() != 'Darwin' or platform.machine() != 'arm64':
        raise RuntimeError('Use Darwin ARM64 with assertions enabled')
    measure()
