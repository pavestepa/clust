"""Audit the code generation delta separately from self-emission timings."""
import itertools
import json
import os
from pathlib import Path
import re
import subprocess as sp
import tempfile

from build import COMPILER
from corpus import HERE, OUT, ROOT, digest


def main():
    data = json.loads((OUT / 'self.json').read_text())
    if not data['complete'] or digest(COMPILER) != data['compiler']:
        raise ValueError('Run self_emit.py with this compiler first')
    expected = {r['optimizer']: r['ir_sha256'] for r in data['samples']}
    env = {k: v for k, v in os.environ.items() if not k.startswith('CLUST_')}
    env.update(CLUST_RUSTC='/missing', CLUST_CARGO='/missing')
    entry = (OUT / 'self-input/driver.cl').relative_to(ROOT)
    result = dict(compiler=data['compiler'], runner=digest(HERE / 'self_diff.py'),
                  source=data['source'], outputs=expected, differing_lines=0, examples=[])
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        paths = []
        for mode in ('off', 'optimize'):
            ir = Path(tmp) / (mode + '.ll')
            paths.append(ir)
            with ir.open('wb') as f:
                p = sp.run([COMPILER, 'emit-llvm', entry, '--release', '--overflow-checks=on'],
                           env=dict(env, CLUST_PURO=mode, CLUST_PURO_EXPLAIN='1'),
                           check=True, stdout=f, stderr=sp.PIPE, cwd=ROOT)
            if digest(ir) != expected[mode]:
                raise ValueError(f'Explanatory run differs from timed output for {mode}')
            if mode == 'optimize':
                lines = [s for s in p.stderr.decode().splitlines() if s.startswith('PURO ')]
                result['explanation_headers'] = sum(
                    bool(re.fullmatch(r'PURO .+ at \d+\.\.\d+', s)) for s in lines)
                result['inline'] = [s for s in lines if 'inline=' in s][:32]
        with paths[0].open('rb') as a, paths[1].open('rb') as b:
            for i, (off, on) in enumerate(itertools.zip_longest(a, b, fillvalue=b''), 1):
                if off == on:
                    continue
                result['differing_lines'] += 1
                if len(result['examples']) < 10:
                    result['examples'].append(dict(line=i, off=off[:256].decode().strip(),
                                                   puro=on[:256].decode().strip()))
    (OUT / 'self-diff.json').write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
