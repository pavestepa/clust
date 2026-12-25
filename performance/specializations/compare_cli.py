"""Check whether ordinary programs change when compiling with the new toolchain."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess as sp

ROOT = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('before', type=Path)
    parser.add_argument('after', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    compilers = [args.before.resolve(), args.after.resolve()]
    env = {k:v for k,v in os.environ.items() if not k.startswith('CLUST_')}
    report = dict(compilers=[hashlib.sha256(c.read_bytes()).hexdigest() for c in compilers], cases=[])
    paths = sorted(ROOT.glob('examples/*/main.cl')) + sorted(ROOT.glob('performance/bench/*.cl'))
    for mode in ['optimize', 'off']:
        for path in paths:
            src = str(path.relative_to(ROOT))
            runs = [sp.run([c,'emit-llvm',src,'--release','--overflow-checks=on'],
                           capture_output=True, cwd=ROOT, env=dict(env,CLUST_PURO=mode))
                    for c in compilers]
            def outcome(run):
                return run.returncode,run.stdout,run.stderr
            if outcome(runs[0]) != outcome(runs[1]):
                raise RuntimeError(f'{src} changed in {mode}')
            run = runs[0]
            report['cases'].append(dict(mode=mode, source=src, code=run.returncode,
                                         digest=hashlib.sha256(run.stderr if run.returncode
                                                               else run.stdout).hexdigest()))
    args.output.write_text(json.dumps(report,indent=1)+'\n')
    print(len(report['cases']), 'matches, including', sum(bool(r['code']) for r in report['cases']),
          'matching diagnostics')


if __name__ == '__main__':
    main()
