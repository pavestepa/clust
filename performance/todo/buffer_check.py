"""Instrument checked LLVM modules in a separate process, outside the timing runs."""
import argparse
from hashlib import sha256
from pathlib import Path
import re
import subprocess as sp
import tempfile

from service_bench import OUT, pairs
from semantic_bench import SOURCE


def check(compiler, measured_ir=None, *, stage='f2'):
    OUT.mkdir(exist_ok=True, parents=True)
    tag = {'f2': b'; clust.buffers.v1 ', 'f3': b'; clust.buffers.v2 '}[stage]
    env = dict(pairs.ENV, CLUST_RUSTC='/missing', CLUST_CARGO='/missing',
               CLUST_SEMANTIC=stage, CLUST_PURO='optimize')
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        work = Path(tmp)
        if measured_ir:
            module = measured_ir.resolve().with_suffix('.cl')
        else:
            module = work/'handlers.cl'
            module.write_text('use core.http.{body_length_prefix, find_byte, decimal, response_head};\n'
                              + (SOURCE/'codec.cl').read_text().replace('todo_codec', 'native_puro_codec')
                              + (SOURCE/'http.cl').read_text().replace('todo_http', 'native_puro_http')
                              + (pairs.HERE.parent/'specializations/records.cl').read_text())
        files = []
        hashes = {}
        for name, src in [('service', module), ('relay', pairs.HERE.parent/'specializations/buffers.cl')]:
            code = sp.check_output([compiler, 'emit-llvm', src, '--release', '--overflow-checks=on'],
                                   cwd=SOURCE, env=env)
            if name == 'service' and measured_ir:
                assert code == measured_ir.read_bytes()
            hashes[name] = sha256(code).hexdigest()
            assert code.count(tag) == (3 if name == 'service' else 1)
            raw = code.replace(b'@realloc(', b'@count_alloc(').replace(b'@free(', b'@count_free(')
            raw, n = re.subn(rb'(?m)^(define [^\n]*?) \{$', rb'\1 sanitize_address {', raw)
            assert n and n == code.count(b'\ndefine ')
            path = work/(name+'.ll')
            path.write_bytes(raw)
            files.append(path)
        exe = work/'probe'
        sp.run(['clang', '-Wno-override-module', '-O2', '-fsanitize=address,undefined',
                '-fno-omit-frame-pointer', '-Wall', '-Wextra', '-Werror',
                pairs.HERE/'buffer_probe.c', *files, '-o', exe], check=True)
        counters = sp.check_output([exe])
        return hashes, counters


if __name__ == '__main__':
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument('--ir', type=Path, help='Reproduce the measured module with the same source path')
    args.add_argument('--compiler', type=Path, default=pairs.COMPILER)
    args.add_argument('--stage', choices=('f2', 'f3'), default='f2')
    opt = args.parse_args()
    if not __debug__:
        args.error('Enable assertions')
    _, counts = check(opt.compiler.resolve(), opt.ir, stage=opt.stage)
    (OUT/'bytes.csv').write_bytes(counts)
    print(counts.decode(), end='')
