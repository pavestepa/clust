"""Place stage markers in a separate copy of the reviewed candidate IR."""
import hashlib
from pathlib import Path
import re
import subprocess

# Each key identifies the callee about to start within one caller.
STAGES = {
    5: {1206: 'load', 539: 'link', 806: 'rewrite', 636: 'prepare',
        193: 'entries', 56: 'bodies', 58: 'feedback', 846: 'exports',
        1465: 'graphs', 1468: 'accepted'},
    58: {55: 'repeat_pass', 57: 'learn_views'},
    57: {787: 'infer_views'},
    1465: {787: 'infer', 788: 'storage', 794: 'writes', 887: 'validate'},
}
LABELS = {(caller * 10000 + callee): label
          for caller, calls in STAGES.items() for callee, label in calls.items()}
# Additional brackets around individual operations in returns.visit and
# returns.analyze. The second push in visit belongs to the work queue.
SLOTS = {
    (785, b'%t141'): (1, b'@clust.f1671('),       # next.slots = output.copy()
    (785, b'%p8.block'): (2, b'@realloc('),       # P8 reserve for the merge
    (785, b'%t235'): (2, b'@clust.f1667('),       # next.slots.push(value)
    (786, b'%p8.new'): (3, b'@clust.f1671('),     # states[id].slots.copy()
}


def build(work, exact=False):
    source = work / 'new/driver.ll'
    assert hashlib.sha256(source.read_bytes()).hexdigest() == '5bfab783b68785a363bdadbf83bac4e102880de44aea3badf9b1e863f6ac6ae9'
    path = work / 'rss' / ('exact.ll' if exact else 'stages.ll')
    replaced = 0
    caller = None
    seen = set()
    sites = set()
    with source.open('rb') as src, path.open('wb') as out:
        out.write(b'declare void @rss_phase(i32)\ndeclare void @rss_site(i32)\ndeclare void @alias_attempt()\n')
        for line in src:
            if line.startswith(b'define '):
                match = re.search(rb'@clust\.f(\d+)\(', line)
                caller = int(match[1]) if match else None
            # Only the physical allocation in returns.visit changes. P8 stores
            # the unrounded bound as capacity in both builds.
            if exact and caller == 785 and line == b'  %p8.amount = shl i64 8, %p8.bits\n':
                line = b'  %p8.amount = shl i64 %p8.bound, 3\n'
                replaced += 1
            if caller in STAGES and b'call ' in line:
                match = re.search(rb'@clust\.f(\d+)\(ptr %fault,', line)
                if match and int(match[1]) in STAGES[caller]:
                    key = caller * 10000 + int(match[1])
                    assert key not in seen
                    seen.add(key)
                    out.write(b'  call void @rss_phase(i32 %d)\n' % key)
            site = (caller, line.strip().split(b' ', 1)[0]) if caller in (785, 786) else None
            if site in SLOTS:
                marker, target = SLOTS[site]
                assert target in line and site not in sites
                sites.add(site)
                out.write(b'  call void @rss_site(i32 %d)\n' % marker)
            out.write(line.replace(b'@realloc(', b'@probe_realloc(').replace(b'@free(', b'@probe_free('))
            if site in SLOTS:
                out.write(b'  call void @rss_site(i32 0)\n')
            if caller == 889 and line == b'entry:\n':
                out.write(b'  call void @alias_attempt()\n')
    assert seen == LABELS.keys()
    assert sites == SLOTS.keys()
    assert replaced == int(exact)
    subprocess.run(['clang', '-O3', '-Wno-override-module', '-fPIC', '-c', path, '-o', path.with_suffix('.o')], check=True)
    path.unlink()


if __name__ == '__main__':
    build(Path('target/aliases'))
