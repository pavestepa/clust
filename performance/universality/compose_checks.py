"""Run independent models for sequential and conditional A8.3 fragments."""
import ctypes as ct
import os
import subprocess as sp
from hashlib import sha256
from pathlib import Path
import re
import tempfile

import advance_checks as checks
import fragment_checks as old
import review_builds as builds
from semantic import OUT, HERE, digest, emit
from entries import COMPILER, save

WORK = OUT/'composition'
MODES = ('a8.2', 'a8.3')
WORD = (HERE/'composition.cl').read_text()


def parts(case):
    src = builds.kernel(case, 'cl')[0]
    prefix, core = src.split('pub extern "C" fn '+case+'(data: Array<u8>): u64 {')
    return prefix, core.split('    return ')[0]


def source(key):
    if key == 'words':
        return WORD
    if key == 'words-three':
        return WORD.replace('return left + 2 * right', '''var k: usize = 0;
    var last: u64 = 0;
    while k < input.len() {
        last += input.at(k) as u64;
        k += 1;
    }
    return last + (k as u64) + left + 2 * right''')
    if key == 'words-branches':
        return (WORD.replace('var i: usize', 'if input.len() < 17 { var i: usize')
                .replace('if left == 17 { return 61; }', 'return left + (i as u64) + 7; }')
                .replace('left + 2 * right + (i as u64)', '11 + 2 * right'))
    if key == 'words-partial':
        return WORD.replace('left += input.at(i) as u64;', 'left += 1 + (input.at(i) as u64);')
    prefix, scan = parts('logs')
    _, fold = parts('world')
    steps = {'logs':scan, 'world':fold}
    values = {'logs':'count + (start as u64)', 'world':'total + (tick as u64) + (j as u64)'}
    if key == 'alternatives':
        body = ('if data.len() < 17 {'+scan+'    return '+values['logs']+';\n    }'+fold+
                '    return '+values['world']+';')
    else:
        first, second = key.split('-')
        body = steps[first]
        result = values[first]
        more, extra = steps[second], values[second]
        if first == second:
            def rename(text):
                return re.sub(r'\b(n|tick|i|next|x|j|total|start|end|count)\b', r'second_\1', text)
            more = rename(more).replace('second_tick < 32', 'second_tick < 7').replace('second_start, 10)', 'second_start, 59)')
            extra = rename(extra)
        body += '    let prior = '+result+';\n    if prior == 17 { return 61; }\n'
        body += more+'    return prior + 3 * ('+extra+');'
    return prefix+'pub extern "C" fn combined(data: Array<u8>): u64 {\n    '+body.lstrip()+'\n}\n'


def oracle(key, data):
    n = len(data)
    if key.startswith('words'):
        total = sum(data)
        if key == 'words-branches':
            return total + n + 7 if n < 17 else 11 + 2*total + n
        if key == 'words-three':
            return 61 if total == 17 else 4*total + 3*n
        left = total + (n if key == 'words-partial' else 0)
        return 61 if left == 17 else left + 2*total + 2*n

    def model(case, second=False):
        if case == 'world':
            count = 7 if second else 32
            return count + n//2 + sum((i+1)*((x+count*data[n//2+i]) % 256)
                                      for i, x in enumerate(data[:n//2]))
        delim = b';' if second else b'\n'
        hits = sum(b'ERROR' in line for line in data.split(delim))
        return hits + n + int(n > 0 and not data.endswith(delim))

    if key == 'alternatives':
        return model('logs' if n < 17 else 'world')
    a, b = key.split('-')
    value = model(a)
    return 61 if value == 17 else value + 3*model(b, a == b)


CASES = ('words', 'words-partial', 'words-three', 'words-branches', 'logs-logs', 'world-world', 'logs-world', 'world-logs', 'alternatives')


def fragment_count(key, mode):
    if mode == 'a8.2':
        return 0 if key.startswith('words') else 1
    return {'words-partial': 1, 'words-three': 3}.get(key, 2)


def inputs(key):
    samples = old.corpus()+[b'\x11', b'\x10', b';', b'ERROR;ERROR\n', b'x'*16, b'x'*17, b'ERROR;'*50]
    if key.startswith('words'):
        samples += [b'\xff'*n for n in checks.SIZES]
    return samples


def portable_fold(src):
    # Force the vector template that does not use a target-specific dot product.
    env = {k:v for k,v in os.environ.items() if not k.startswith('CLUST_')}
    env.update(CLUST_SEMANTIC='a8.3', CLUST_SEMANTIC_PORTABLE='1', CLUST_PURO_EXPLAIN='1')
    result = sp.run([COMPILER, 'emit-llvm', src, '--release','--overflow-checks=on'],
                    env=env, check=True, capture_output=True)
    assert result.stderr.count(b'ARCO weighted schedule=portable16') == 2
    assert b'composed fragments=2' in result.stderr and b'@llvm.aarch64.neon.udot.' not in result.stdout
    lib = checks.library(result.stdout, 'portable-world')
    fn = lib.combined
    fn.argtypes = [ct.c_char_p, ct.c_size_t]
    fn.restype = ct.c_uint64
    samples = inputs('world-world')
    for sample in samples:
        assert fn(sample, len(sample)) == oracle('world-world', sample)
    return dict(checked=len(samples), ir=sha256(result.stdout).hexdigest())


def run():
    WORK.mkdir(exist_ok=True, parents=True)
    checks.WORK = WORK
    report = dict(compiler=digest(COMPILER), script=digest(Path(__file__)), cases={})
    for key in CASES:
        src = WORK/(key+'.cl')
        src.write_text(source(key))
        results = dict(source=digest(src), checked=0, plans={}, ir={}, builds={})
        binary = {}
        for mode in MODES:
            ir, log = emit(COMPILER, mode, True, src)
            assert emit(COMPILER, mode, False, src)[0] == ir
            results['ir'][mode] = sha256(ir).hexdigest()
            results['plans'][mode] = [s for s in log.splitlines() if s.startswith(('LIRA A8 ', 'ARCO A8.3 ', 'SEAL A8.3 '))]
            print(key, mode, results['plans'][mode], flush=True)
            count = log.count('LIRA A8 ')
            wanted = fragment_count(key, mode)
            assert count == wanted, (key, mode, count)
            assert ('ARCO A8.3 ' in log) == (wanted > 1)
            if wanted > 1:
                assert 'composed fragments='+str(wanted) in log
            lib = checks.library(ir, key+'-'+mode.replace('.', '_'))
            fn = lib.folded if key.startswith('words') else lib.combined
            fn.argtypes = [ct.c_char_p, ct.c_size_t]
            fn.restype = ct.c_uint64
            for data in inputs(key):
                result = fn(data, len(data))
                assert result == oracle(key, data), (key, mode, len(data), result, oracle(key, data))
                results['checked'] += 1
            lib.sample_app.argtypes = [ct.c_void_p, ct.c_char_p, ct.c_size_t, ct.c_size_t]
            lib.sample_app.restype = ct.c_uint64
            binary[mode] = (lib.sample_app, fn)
        if key in ('words','world-world','logs-logs','world-logs','logs-world'):
            data, reps = ((bytes([255])*65538, 32) if key == 'words' else
                          ((OUT/'world.bin').read_bytes(), 64) if key == 'world-world' else
                          ((OUT/'logs.bin').read_bytes(), 16) if key == 'logs-logs' else
                          ((OUT/'world.bin').read_bytes(), 32))
            calls = {m: (lambda run=run, fn=fn: run(fn, data, len(data), reps))
                     for m, (run, fn) in binary.items()}
            results['input'] = sha256(data).hexdigest()
            results['timing'] = checks.trial(calls, reps, reps*oracle(key, data))
            print(key, results['timing']['ratio'], flush=True)
            for mode in MODES:
                results['builds'][mode] = []
            for r in range(13):
                for mode in MODES[::(-1 if r % 2 else 1)]:
                    with tempfile.TemporaryDirectory(dir=WORK) as tmp:
                        obj = Path(tmp)/'work.o'
                        step = builds.compile_one(mode, 'cl', False, src, obj, [])
                        assert digest(src.with_suffix('.ll')) == results['ir'][mode]
                        if r:
                            results['builds'][mode].append(step)
        report['cases'][key] = results
    report['portable'] = portable_fold(WORK/'world-world.cl')
    print('Portable fold', report['portable']['checked'], 'verified answers', flush=True)
    save(WORK/'cases.json', report)


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Assertions required')
    run()
