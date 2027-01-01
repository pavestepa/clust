"""Isolate the first measurements' hypotheses. Requires a verified base build."""
import hashlib
import random
import re

import build
from corpus import HERE, OUT, digest, oracle
from measure import cached_build, rotate


def bounded_sum(info):
    # This is a manual experiment with the one reviewed loop in this benchmark.
    # No production IR is edited. Pin both the callee and its only caller.
    path = OUT / 'puro.ll'
    if digest(path) != info['clust']['puro']['ir_sha256']:
        raise ValueError('PURO IR changed. Rebuild before measuring')
    ir = path.read_text()
    for name, signature in [
            ('f1', '8c732f77535b185324fb567c37cfa910503f5f142c8d4d53059ee1b7a971f6d4'),
            ('f2', '36263a2e79b36e6fd832ec12cd1743c2da8fa336731e9f5298fbfecc7909e15a')]:
        start = ir.index('define internal i64 @clust.' + name + '(')
        body = ir[start:ir.index('\n}', start) + 2]
        if hashlib.sha256(body.encode()).hexdigest() != signature:
            raise ValueError('Review the length bound and the loop after code generation changes')
        if name == 'f1':
            deliver = body
    # mq passes an unsigned byte for n. Starting from zero, at most 255
    # unsigned bytes contribute to total. Every partial sum is <= 65025.
    # Keep index, length, weighted term and outer accumulation checks intact.
    check = 'br i1 %t301, label %b133, label %arith_ok301'
    if len(re.findall(r'@clust\.f1\b', ir)) != 2 or deliver.count(check) != 1:
        raise ValueError('Unexpected deliver call or accumulator guard')
    dest = OUT / 'bounded.ll'
    dest.write_text(ir.replace(deliver, deliver.replace(check, 'br label %arith_ok301')))
    build.run(*build.CLANG, dest, '-o', OUT / 'bounded.o')
    info['clust']['bounded'] = dict(ir_sha256=digest(dest), plans=['manually bounded payload sum'])


def variants(info):
    if digest(OUT / 'puro.cl') != digest(OUT / 'off.cl'):
        raise ValueError('Baseline sources differ')
    source = (OUT / 'puro.cl').read_text()
    call = 'append_range(x, data, 0, n);'
    assert source.count(call) == 1
    reserve = source.replace(call, 'x.reserve(n);\n    ' + call)
    # The validated CSR always contains the entire word. Test whether reading
    # its highest offset first lets the backend merge the following checks.
    a = source.index('    return (data.at(p) as usize)')
    b = source.index('\n}', a)
    high = source[:a] + '''    let high = (data.at(p + 3) as usize) * 16777216;
    return high + (data.at(p + 2) as usize) * 65536 +
        (data.at(p + 1) as usize) * 256 + (data.at(p) as usize);''' + source[b:]
    bounded_sum(info)
    info['clust']['reserve'] = build.compile_clust('reserve', reserve)
    info['clust']['high-first'] = build.compile_clust('high-first', high)
    build.verify(info, build.link_flags(), ['bounded', 'reserve', 'high-first'], {'reserve': ['world']})


def workload(info):
    tests = {}

    def add(name, kernel, reps, extra=None, data=None):
        modes = build.MODES + ([extra] if extra else [])
        case = dict(kernel=kernel, op='cpu', reps=reps, modes=modes, rounds=2 * len(modes))
        if data is not None:
            file = OUT / (name + '.bin')
            file.write_bytes(data)
            info['fixtures'][name] = dict(bytes=len(data), sha256=digest(file),
                                          expected=oracle(kernel, data))
            case['fixture'] = name
        tests[name] = case

    rng = random.Random(75824)
    add('kv-small', 'kv', 131072, data=rng.randbytes(32 * 4))
    add('kv-large', 'kv', 128, data=rng.randbytes(65536 * 4))
    add('mq', 'mq', 24576, 'bounded')
    add('mq-max', 'mq', 4096, 'bounded', b''.join(
        bytes([i, 255]) + b'\xff' * 255 for i in range(256)))
    # Uppercase E becomes a common false positive. Preserve line lengths and hits.
    original = (OUT / 'logs.bin').read_bytes()
    noise = original.replace(b'e', b'E')
    assert oracle('logs', noise) == oracle('logs', original)
    add('logs-noise', 'logs', 16, 'direct', noise)
    add('world', 'world', 128, 'reserve')
    add('world-tail', 'world', 128, 'reserve', rng.randbytes(2 * 131073))
    add('graph', 'graph', 2048, 'high-first')
    return tests


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Use Python assertions')
    build_info = cached_build()
    build_info['sources']['performance/universality/followup.py'] = digest(HERE / 'followup.py')
    variants(build_info)
    rotate(build_info, None, workload(build_info), OUT / 'followup.json', False)
