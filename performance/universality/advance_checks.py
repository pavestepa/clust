"""Differential and isolated checks for relationships, closed calls and representations."""
import argparse
import ctypes as ct
from hashlib import sha256
import json
from pathlib import Path
import random
import re
from statistics import median
import struct
import subprocess as sp
import time

from semantic import HERE, OUT, ROOT, digest, emit, paired

WORK = OUT / 'advance'
PROBE = HERE / 'advance_probe.c'
MODES = ['f3', 'a4', 'a5', 'a6']
APPS = {'relations': 'relation_study', 'effects': 'effect_study'}
SIZES = (0, 1, 7, 15, 16, 17, 31, 32, 33, 63, 64, 257, 4097, 65536, 65537, 65538, 131073)
CLANG = ['clang', '-Wno-override-module', '-O3', '-mcpu=native']


def library(ir, name):
    path = WORK/(name+'.ll')
    path.write_bytes(ir)
    lib = path.with_suffix('.dylib')
    sp.run([*CLANG, '-dynamiclib', path, PROBE, '-o', lib], check=True)
    return ct.CDLL(str(lib))


def expected(app, data):
    n = len(data)
    if app == 'effects':
        return n*n + n + 3*sum(data)
    return sum(data) + sum(data[i] + (data[i+1] if i+1 < n else 17) for i in range(1, n, 2))


def trial(calls, count, result):
    keys = list(calls)
    rows = {k: [] for k in keys}
    for r in range(25):
        offset = r % len(keys)
        for pos, k in enumerate(keys[offset:] + keys[:offset]):
            run = calls[k]
            start = time.monotonic_ns()
            observed = run()
            ns = time.monotonic_ns()-start
            assert observed == result, (observed, result, k)
            if r:
                rows[k].append(dict(round=r, position=pos, ns=ns))
    return dict(calls=count, result=result, samples=rows,
                ns={k:round(median(t['ns'] for t in group)/count, 4) for k, group in rows.items()},
                ratio=paired(rows[keys[0]], rows[keys[-1]]))


def apps(compiler):
    report = {}
    for app, export in APPS.items():
        modules, readers, times = {}, {}, {}
        for stage in MODES:
            src = HERE/(app+'.cl')
            ir, log = emit(compiler, stage, True, src)
            plans = [line for line in log.splitlines() if line.startswith(('SEAL A4 ', 'SEAL A5 ', 'SEM V0 '))]
            sites = log.count('SEM V0 ')
            assert sites == (3 if MODES.index(stage) >= (1 if app == 'relations' else 2) else 0), (app, stage, plans)
            lib = library(ir, app+'-'+stage)
            fn = getattr(lib, export)
            fn.argtypes = [ct.c_char_p, ct.c_size_t]
            fn.restype = ct.c_uint64
            rng = random.Random(543)
            checks = 0
            for n in [*range(257), 511, 512, 513, 1024, 4097, 65535, 65536, 65537, 65538]:
                for data in (bytes(n), b'\xff'*n, rng.randbytes(n)):
                    assert fn(data, n) == expected(app, data), (app, stage, n)
                    checks += 1
            modules[stage] = dict(ir=sha256(ir).hexdigest(), source=digest(src), plans=plans, checks=checks)
            lib.sample_app.argtypes = [ct.c_void_p, ct.c_char_p, ct.c_size_t, ct.c_size_t]
            lib.sample_app.restype = ct.c_uint64
            readers[stage] = (lib.sample_app, fn)
        for n in (31, 4096, 65537):
            reps = 262144//n
            data = random.Random(445).randbytes(n)
            calls = {k:(lambda run=run, fn=fn: run(fn, data, n, reps))
                     for k, (run, fn) in readers.items() if k in (('f3','a4') if app=='relations' else ('a4','a5'))}
            times[n] = trial(calls, reps, reps*expected(app, data))
        report[app] = dict(modules=modules, times=times)
        print(app, checks, 'results per mode', times[4096]['ratio'], flush=True)
    return report


def direct_calls(compiler):
    """Check the compile-time decision with real Clust callers and no modified IR."""
    fold = 'fn words' + (HERE/'planning.cl').read_text().split('fn words', 1)[1].split('pub extern', 1)[0]
    data = {}
    for n in (1, 15, 16, 17, 31, 32, 33):
        src = WORK/('direct-'+str(n)+'.cl')
        src.write_text(fold+'pub extern "C" fn small():u64 { var a:Array<u16>=[]; ' +
                       'a.push(123);'*n + ' return words(a); }\n')
        rows = {}
        for stage in ('a5', 'a6'):
            ir, log = emit(compiler, stage, True, src)
            skip = stage == 'a6' and n < 32
            assert ('accumulator=u64 short callers' in log) == skip
            assert (b'arco.loop:' in ir) != skip
            name = 'direct-'+str(n)+'-'+stage
            lib = library(ir, name)
            lib.small.restype = ct.c_uint64
            assert lib.small() == n*123
            obj = WORK/(name+'.o')
            sp.run([*CLANG, '-c', WORK/(name+'.ll'), '-o', obj], check=True)
            rows[stage] = dict(ir=sha256(ir).hexdigest(), bytes=len(ir), object_bytes=obj.stat().st_size,
                               plans=[s for s in log.splitlines() if s.startswith('ARCO ')])
        data[n] = rows
    return data


def widths(compiler):
    # The static probe constructs a descriptor with a literal size in LLVM.
    # Inline precisely the same proven reduction. The dynamic probe retains
    # the caller's descriptor. Never call a static entry at a different size.
    modules, libs, times = {}, {}, {}
    for stage in ('a2', 'a5', 'trial32', 'a6'):
        ir, log = emit(compiler, 'a6' if stage == 'trial32' else stage, True, HERE/'planning.cl')
        if stage == 'trial32':
            # Reconstruct the rejected threshold on a separate diagnostic
            # copy without changing the critical upper bound or the loop.
            assert ir.count(b'%arco.distance = sub i64 %typed.n, 16') == 1
            assert ir.count(b'icmp ule i64 %arco.distance, 65521') == 1
            ir = ir.replace(b'sub i64 %typed.n, 16', b'sub i64 %typed.n, 32')
            ir = ir.replace(b'icmp ule i64 %arco.distance, 65521', b'icmp ule i64 %arco.distance, 65505')
            log = 'ARCO diagnostic only, dispatch interval 32 through 65537'
        code = ir.decode()
        signature = r'^define internal i64 (@clust\.f\d+)\(ptr noalias %fault, ptr readonly %a0\) \{(.*?)^\}'
        symbol, = [name for name, body in re.findall(signature, code, re.M | re.S)
                   if '%typed.ptr = getelementptr i16' in body and '%typed.lp = getelementptr' in body]
        code = code.replace('define internal i64 '+symbol+'(', 'define i64 '+symbol+'(', 1)
        code = code.replace(symbol+'(', '@reduce_words(')
        assert ('%arco.distance =' in code) == (stage in ('trial32', 'a6'))
        assert ('%arco.fits =' in code) == (stage == 'a5')
        for n in SIZES:
            code += f"""
define i64 @fixed{n}(ptr noalias %fault, ptr readonly %arg) {{
  %src = load ptr, ptr %arg
  %d = alloca {{ptr,i64,i64}}
  store ptr %src, ptr %d
  %l = getelementptr {{ptr,i64,i64}}, ptr %d, i32 0, i32 1
  store i64 {n}, ptr %l
  %c = getelementptr {{ptr,i64,i64}}, ptr %d, i32 0, i32 2
  store i64 {n}, ptr %c
  %r = call i64 @reduce_words(ptr %fault, ptr %d) alwaysinline
  ret i64 %r
}}
"""
        name = 'widths-'+stage
        lib = library(code.encode(), name)
        lib.sample_words.argtypes = [ct.c_void_p, ct.c_void_p, ct.c_void_p, ct.c_size_t, ct.c_size_t]
        lib.sample_words.restype = ct.c_uint64
        libs[stage] = lib
        assembly = sp.check_output([*CLANG, '-S', WORK/(name+'.ll'), '-o', '-']).decode()
        body = assembly.split('_reduce_words:', 1)[1].split('; -- End function', 1)[0]
        modules[stage] = dict(ir=sha256(ir).hexdigest(), probe=digest(WORK/(name+'.ll')),
                              instructions=len(re.findall(r'^\t[a-z]', body, re.M)),
                              plans=[s for s in log.splitlines() if s.startswith('ARCO ')])
    words = (ct.c_uint16 * max(SIZES))(*([65535]*max(SIZES)))
    for mode in ('static', 'dynamic', 'mixed', 'short'):
        times[mode] = {}
        for n in (SIZES if mode in ('static', 'dynamic') else ['all']):
            lengths = [n]
            if mode == 'mixed':
                lengths = random.Random(127).sample(SIZES, len(SIZES))
            if mode == 'short':
                lengths = random.Random(127).sample(range(16, 32), 16)
            reps = min(262144, max(16, 4194304//max(1, sum(lengths))))
            sizes = (ct.c_size_t*len(lengths))(*lengths)
            name = 'fixed'+str(n) if mode=='static' else 'reduce_words'
            calls = {k:(lambda run=lib.sample_words, fn=getattr(lib, name):
                        run(fn, words, sizes, len(lengths), reps)) for k, lib in libs.items()}
            row = trial(calls, len(lengths)*reps, sum(lengths)*65535*reps)
            row.update(lengths=lengths, vs_trial32=paired(row['samples']['trial32'], row['samples']['a6']),
                       vs_a5=paired(row['samples']['a5'], row['samples']['a6']))
            times[mode][n] = row
        print(mode, times[mode][n]['vs_a5'], flush=True)
    return dict(modules=modules, times=times)


def frontiers(compiler):
    """Measure the exact graph module on generated CSR graphs with known FIFO order."""
    from array import array
    from sys import byteorder
    assert byteorder == 'little' and array('I').itemsize == 4
    modules, readers, times, instructions = {}, {}, {}, {}
    for stage in ('a5', 'a6'):
        ir, log = emit(compiler, stage, True, OUT/'kernels.cl')
        assert ('ARCO A6 m0::graph stride=4' in log) == (stage == 'a6')
        lib = library(ir, 'frontier-'+stage)
        lib.sample_app.argtypes = [ct.c_void_p, ct.c_char_p, ct.c_size_t, ct.c_size_t]
        lib.sample_app.restype = ct.c_uint64
        readers[stage] = (lib.sample_app, lib.graph)
        modules[stage] = sha256(ir).hexdigest()
        assembly = sp.check_output([*CLANG, '-S', WORK/('frontier-'+stage+'.ll'), '-o', '-']).decode()
        body = assembly.split('_graph:', 1)[1].split('; -- End function', 1)[0]
        instructions[stage] = len(re.findall(r'^\t[a-z]', body, re.M))
    for name, n, degree in [('chain', 4096, 1), ('tree', 32767, 2), ('wide', 262144, 16),
                            ('star', 1048576, 1048576), ('large-tree', 1048576, 4)]:
        # Row i contains successive children degree*i+1 through degree*(i+1).
        # Every non-root vertex is enqueued exactly once in numeric order.
        offsets = array('I', (min(degree*i, n-1) for i in range(n+1)))
        data = pack([n, 0]) + offsets.tobytes() + array('I', range(1, n)).tobytes()
        expected = n*(n+1)*(2*n+1)//6
        reps = max(1, 262144//n)
        calls = {k:(lambda run=run, fn=fn: run(fn, data, len(data), reps))
                 for k, (run, fn) in readers.items()}
        row = trial(calls, reps, reps*expected)
        row.update(nodes=n, degree=degree, source=sha256(data).hexdigest())
        times[name] = row
        print(name, n, row['ratio'], flush=True)
    return dict(modules=modules, times=times, instructions=instructions)


def pack(values):
    return struct.pack('<'+'I'*len(values), *values)


def graphs():
    def encode(edges, root=0):
        offsets, targets = [0], []
        for children in edges:
            targets.extend(children)
            offsets.append(len(targets))
        return pack([len(edges), root, *offsets, *targets])

    for name, edges, start in [
        ('singleton', [[]], 0),
        ('sparse', [[i+1] if i<256 else [] for i in range(257)], 0),
        ('dense', [list(reversed(range(64))) for _ in range(64)], 9),
        ('cycle', [[1, 0, 3], [2, 2], [1], [4, 0], [1]], 3),
        ('disconnected', [[1], [0], [3, 5], [4], [2], []], 2),
    ]:
        order, seen = [start], {start}
        for v in order:
            for w in edges[v]:
                if w not in seen:
                    order.append(w)
                    seen.add(w)
        yield name, encode(edges, start), order
    yield 'empty', b'', None
    yield 'zero-vertices', encode([]), None
    yield 'bad-root', encode([[]], 1), None
    yield 'truncated', encode([[1], [0]])[:-1], None
    yield 'bad-target', encode([[1], [4294967295]]), None
    yield 'bad-offset', pack([1, 0, 20, 21]), None


def instrument(compiler, source, export, stage):
    ir, log = emit(compiler, stage, True, source)
    if export == 'graph':
        assert (b'.index32(' in ir) == (stage == 'a6'), log[-800:]
    else:
        assert log.count('SEM V0 ') == (3 if stage != 'f3' else 0)
    for symbol in (b'realloc', b'free', b'abort'):
        assert b'@'+symbol+b'(' in ir
        ir = ir.replace(b'@'+symbol+b'(', b'@watch_'+symbol+b'(')
    exe = WORK/('trace-'+export+'-'+stage)
    path = exe.with_suffix('.ll')
    path.write_bytes(ir)
    sp.run([*CLANG, '-DTRACE', '-DENTRY='+export, path, PROBE, '-o', exe], check=True)
    return exe


def traces(compiler):
    source = (HERE/'kernels.cl').read_text().split('fn word', 1)[1]
    fixture = WORK/'observed.cl'
    fixture.write_text('use core.bytes.append_zeros;\nextern "C" fn visit(v:i32):i32;\nfn word' +
                       source.replace('total += ((i + 1)', 'unsafe* { visit(node as i32); } total += ((i + 1)'))
    report = {}
    for app, export in {**APPS, 'graph':'graph'}.items():
        src = fixture if app == 'graph' else HERE/(app+'.cl')
        stage = dict(relations='a4', effects='a5', graph='a6')[app]
        binaries = [instrument(compiler, src, export, mode) for mode in ('f3', stage)]
        cases = {}
        trials = list(graphs()) if app == 'graph' else [('grow', bytes(range(37)), [])]
        for name, data, order in trials:
            def observe(fail):
                runs = [sp.run([exe, str(fail)], input=data, capture_output=True, timeout=5) for exe in binaries]
                a, b = runs
                assert (a.returncode, a.stdout, a.stderr) == (b.returncode, b.stdout, b.stderr), (app, name, fail, runs)
                assert a.returncode == (101 if order is None or fail else 0), (name, fail, a)
                assert a.stdout.endswith(b' 0\n') and not a.stderr, (name, fail, a)
                return a.stdout.decode().splitlines()

            normal = observe(0)
            if order is not None:
                visits = [int(s.split()[1]) for s in normal if s.startswith('visit ')]
                assert visits == order
                total = (sum((i+1)*(v+1) for i, v in enumerate(order)) if app == 'graph'
                         else expected(app, data))
                assert normal[-1] == f'result {total} 0'
            allocations = [int(s.split()[3]) for s in normal if s.startswith('request ')]
            failures = [observe(i+1) for i in range(len(allocations))]
            cases[name] = dict(input=sha256(data).hexdigest(), trace=normal, sizes=allocations, failures=failures)
        report[app] = dict(source=digest(src), modes=['f3', stage], cases=cases)
        print(app, len(cases), 'traces', sum(len(s['failures']) for s in cases.values()), 'forced failures', flush=True)
    return report


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--compiler', type=Path, default=ROOT/'target/release/clust')
    parser.add_argument('--only', choices=['apps', 'widths', 'traces', 'frontiers', 'direct_calls'])
    args = parser.parse_args()
    WORK.mkdir(parents=True, exist_ok=True)
    compiler = args.compiler.resolve()
    data = dict(compiler=digest(compiler), script=digest(Path(__file__)), probe=digest(PROBE))
    for fn in (traces, apps, widths, frontiers, direct_calls):
        if not args.only or args.only == fn.__name__:
            data[fn.__name__] = fn(compiler)
            (WORK/((args.only or 'checks')+'.json')).write_text(json.dumps(data, separators=(',', ':'))+'\n')
