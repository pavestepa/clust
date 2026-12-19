"""Build an untimed allocation probe for the exact specialized bootstrap IR."""
from pathlib import Path
import subprocess
import sys
import hashlib

folder = Path(sys.argv[1])
source = folder / 'driver.ll'
ir = folder / 'alloc.ll'
instrument = folder.name == 'new'
if instrument:
    # f889 is sequential() in this reviewed build only.
    assert hashlib.sha256(source.read_bytes()).hexdigest() == '5bfab783b68785a363bdadbf83bac4e102880de44aea3badf9b1e863f6ac6ae9'
with source.open('rb') as src, ir.open('wb') as out:
    if instrument:
        out.write(b'declare void @alias_attempt()\n')
    for line in src:
        if instrument and line.startswith(b'define internal i1 @clust.f889('):
            out.write(line)
            assert next(src) == b'entry:\n'
            out.write(b'entry:\n  call void @alias_attempt()\n')
            continue
        assert b'@calloc(' not in line and b'@malloc(' not in line
        out.write(line.replace(b'@realloc(', b'@probe_realloc(').replace(b'@free(', b'@probe_free('))
subprocess.run(['clang','-O3','-Wno-override-module','-fPIC','-c',ir,'-o',folder/'alloc.o'],check=True)
subprocess.run(['clang','-O2','compiler/io.c','compiler/bootstrap/share.c','compiler/bootstrap/reuse.c',
                'performance/logquery/probe.c',*([Path(__file__).with_name('trace.c')] if instrument else []),folder/'alloc.o','-o',folder/'probe'],check=True)
ir.unlink()
