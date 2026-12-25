"""Cross-check full compiler emission separately from the graph microbenchmark."""
import hashlib
import json
import os
import platform
import subprocess as sp
import sys
import tempfile
import time

from build import COMPILER
from corpus import HERE, OUT, ROOT, digest


def main():
    if platform.system() != 'Darwin' or platform.machine() != 'arm64':
        raise RuntimeError('This measurement reports Darwin arm64 RSS in bytes')
    stage = OUT / 'self-input'
    sp.run([sys.executable, '-B', 'compiler/bundle.py', '--check', '--stage', stage],
           check=True, cwd=ROOT)
    files = sorted(stage.glob('*.cl'))
    identity = ''.join(p.name + ' ' + digest(p) + '\n' for p in files)
    data = dict(compiler=digest(COMPILER), host=platform.platform(), runner=digest(HERE / 'self_emit.py'),
                source=hashlib.sha256(identity.encode()).hexdigest(), files=len(files),
                bytes=sum(p.stat().st_size for p in files), samples=[], complete=False)
    env = {k: v for k, v in os.environ.items() if not k.startswith('CLUST_')}
    env.update(CLUST_RUSTC='/missing', CLUST_CARGO='/missing')
    modes = [('native', 'off'), ('rust', 'off'), ('rust', 'optimize'), ('native', 'optimize')]
    hashes = {}
    out = OUT / 'self.json'
    for i, order in enumerate([modes, reversed(modes)], 1):
        for driver, opt in order:
            cmd = [COMPILER, 'emit-llvm', (stage / 'driver.cl').relative_to(ROOT),
                   '--release', '--overflow-checks=on']
            if driver == 'rust':
                cmd.append('--by-rust-compile')
            with tempfile.TemporaryFile(dir=OUT) as dest:
                start = time.monotonic_ns()
                with sp.Popen(cmd, cwd=ROOT, env=dict(env, CLUST_PURO=opt), stdout=dest) as p:
                    _, status, usage = os.wait4(p.pid, 0)
                    ns = time.monotonic_ns() - start
                    p.returncode = os.waitstatus_to_exitcode(status)
                    if p.returncode:
                        raise sp.CalledProcessError(p.returncode, cmd)
                size = dest.tell()
                dest.seek(0)
                h = hashlib.sha256()
                for part in iter(lambda: dest.read(1 << 20), b''):
                    h.update(part)
            sha = h.hexdigest()
            if size == 0 or hashes.setdefault(opt, sha) != sha:
                raise ValueError(f'IR mismatch for {driver} {opt} in round {i}: {sha}')
            row = dict(round=i, driver=driver, optimizer=opt, ns=ns,
                       peak_rss_bytes=usage.ru_maxrss,
                       cpu_us=round(1e6 * (usage.ru_utime + usage.ru_stime)),
                       ir_bytes=size, ir_sha256=sha)
            print(row, flush=True)
            data['samples'].append(row)
            out.write_text(json.dumps(data, indent=2) + '\n')
    data['complete'] = True
    out.write_text(json.dumps(data, indent=2) + '\n')


if __name__ == '__main__':
    main()
