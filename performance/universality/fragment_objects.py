"""Reproduce the exact graph object hashes, then hold the source path fixed."""
from hashlib import sha256
from pathlib import Path
import re
import subprocess as sp

from fragments import COMPILER, WORK, builds, read, save
from semantic import OUT, digest


def graph(mode, src):
    obj = src.with_suffix('.o')
    ir = src.with_suffix('.ll')
    builds.compile_one(mode, 'cl', False, src, obj, [])
    code = ir.read_bytes()
    # Clust encodes the absolute source name in its panic diagnostic.
    literal = ''.join(f'\\{b:02X}' for b in bytes(src)).encode()
    assert code.count(literal)==1
    text = sp.check_output(['otool','-t',obj]).splitlines()[2:]
    assert len(text)>10
    return dict(ir=digest(ir), object=digest(obj),
                without_path=sha256(code.replace(literal,b'<source>')).hexdigest(),
                instructions=sha256(b'\n'.join(text)).hexdigest())


def main():
    if not __debug__:
        raise RuntimeError('Assertions required')
    build = read(WORK/'layout.json')['build']
    assert build['compiler']==digest(COMPILER)
    data = dict(compiler=build['compiler'], script=digest(Path(__file__)), modules={})
    for mode in ('a7', 'a8'):
        binary = OUT/('first-'+mode)
        assert digest(binary)==build['binaries'][binary.name]
        locations = re.findall(re.escape(bytes(WORK))+rb'/(tmp[a-z0-9_]{8})/graph\.cl',binary.read_bytes())
        name, = set(locations)
        folder = WORK/name.decode('ascii')
        # Refuse to touch an existing path, even if a different run reused it.
        folder.mkdir(exist_ok=False)
        src = folder/'graph.cl'
        try:
            src.write_text(builds.kernel('graph','cl')[1])
            assert digest(src)==read(WORK/'edits.json')['build']['inputs']['graph']['cl'][1]
            row = graph(mode, src)
            assert all(row[k]==v for k,v in build['modules'][mode]['graph'].items())
            data['modules'][mode] = row
            if mode=='a7':
                data['same_path_a8'] = graph('a8', src)
                assert data['same_path_a8']==row
        finally:
            for ext in ('.cl','.ll','.o'):
                src.with_suffix(ext).unlink(missing_ok=True)
            folder.rmdir()
    for key in ('without_path','instructions'):
        assert data['modules']['a7'][key]==data['modules']['a8'][key]
    save(WORK/'objects.json',data)
    print('Graph objects reproduced. Equal instructions and identical IR and objects at a common path.')


if __name__=='__main__':
    main()
