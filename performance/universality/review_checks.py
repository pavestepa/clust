"""Release evidence for the A7 selector, with no change to default settings."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import platform
import re
from statistics import median
import subprocess as sp
import sys
import tempfile

import advance_checks as checks
from architecture_checks import compile_once
from semantic import ARCHIVE, OUT, HERE, ROOT, digest, emit, paired
from review import COMPILER, WORK

sys.path[:0] = [str(HERE.parent/'parity'), str(ROOT/'compiler/bootstrap'), str(HERE.parent/'todo')]
import oracles
import specialize
from bench import timed
from semantic_bench import order, save
from service_bench import handler, PRIOR
from service_replay import PROGRAM as TODO

REF = HERE.parent/'results/2026-12-27'
SETTINGS = ['default', 'f3', 'a4', 'a5', 'a6', 'a7']
ENV = {k:v for k,v in os.environ.items() if not k.startswith('CLUST_')}
ENV.update(CLUST_CARGO='/missing', CLUST_RUSTC='/missing')
FLAGS = ['--release', '--overflow-checks=on']


def read(path):
    return json.loads(path.read_bytes())


def identity():
    return dict(compiler=digest(COMPILER), script=digest(Path(__file__)),
                version=sp.check_output([COMPILER, '--version'], text=True).strip())


def inventory(compiler):
    original = read(ARCHIVE/'symbolic/symbolic-parity.json')['inputs']
    baseline = read(REF/'architecture/architecture-parity.json')['programs']
    extra = {str(f.relative_to(ROOT)):dict(source=digest(f))
             for f in sorted((HERE.parent/'var-rebinding').rglob('*.cl'))}
    assert original.keys() == baseline.keys() and not (original.keys() & extra.keys())
    programs, changes = {}, []
    for name, item in {**original, **extra}.items():
        assert digest(ROOT/name) == item['source']
        rows = {}
        for mode in SETTINGS:
            env = dict(ENV, CLUST_SEMANTIC=mode) if mode != 'default' else ENV
            p = sp.run([compiler, 'emit-llvm', name, *FLAGS], cwd=ROOT, env=env,
                       capture_output=True, timeout=90)
            assert p.returncode in (0,1) and b'emission fallback' not in p.stderr
            assert b'PURO rejected physical' not in p.stderr
            row = dict(status=p.returncode, diagnostics=sha256(p.stderr).hexdigest(),
                       ir=sha256(p.stdout).hexdigest())
            ref = item['baseline'] if name in original else rows.get('default', row)
            assert row['status'] == ref['status'] and row['diagnostics'] == ref['diagnostics'], (name, mode)
            if name in original:
                key = 'default' if mode=='default' else 'a3'
                assert row['ir'] == baseline[name][key], (name, mode)
            rows[mode] = row
        if rows['a7'] != rows['f3']:
            changes.append(name)
        programs[name] = dict(source=item['source'], modes=rows)
    return dict(reference=len(original), additional=len(extra), changed=changes,
                rejected=sum(s['modes']['default']['status'] != 0 for s in programs.values()), programs=programs)


def independent(compiler):
    # Separate applications with independent Python models. Verify a real
    # problem-size edit as well as empty, small and full input.
    evidence = {}
    for case, (_, sizes, revised) in oracles.CASES.items():
        src = HERE.parent/'parity'/(case+'.cl')
        original = src.read_text()
        assert original.count(str(sizes[2])) == 1
        expected = [oracles.oracle(case, i) for i in range(4)]
        rows = {}
        callbacks = {}
        for changed in (False, True):
            path = WORK/(case+'.cl')
            path.write_text(original.replace(str(sizes[2]), str(revised)) if changed else original)
            for mode in ('default', 'f3', 'a6', 'a7'):
                ir, _ = emit(compiler, None if mode=='default' else mode, True, path)
                obj = WORK/(case+'-'+mode+'.ll')
                obj.write_bytes(ir)
                exe = obj.with_suffix('')
                sp.run([*checks.CLANG, obj, '-o', exe], check=True)
                for i in ([3] if changed else [0,1,2]):
                    result = sp.run([exe], input=bytes([min(i,2)]), capture_output=True, timeout=60, check=True)
                    assert not result.stderr and result.stdout == expected[i], (case, mode, i)
                key = mode+('-edit' if changed else '')
                rows[key] = digest(obj)
                if not changed:
                    callbacks[mode] = exe
            if not changed:
                times = []
                for r in range(9):
                    for position, mode in enumerate(order(max(r-1,0), len(callbacks), callbacks)):
                        with tempfile.TemporaryFile() as out:
                            with tempfile.TemporaryFile() as src_input:
                                src_input.write(bytes([2]))
                                src_input.seek(0)
                                ms, rss = timed([callbacks[mode]], ENV, src_input, out)
                                out.seek(0)
                                assert out.read() == expected[2]
                                if r:
                                    times.append(dict(mode=mode, round=r, position=position, ms=round(ms,5),
                                                      peak_rss_bytes=rss))
        evidence[case] = dict(source=digest(src), ir=rows, answers=[sha256(v).hexdigest() for v in expected],
                              samples=times)
        print(case, 'independent results verified', flush=True)
    return evidence


def modules(compiler):
    result = {}
    for prefix, src in [('',OUT/'kernels.cl'), ('alt-',OUT/'equivalent.cl')]:
        code, _ = emit(compiler, 'a7', True, src)
        h = sha256(code).hexdigest()
        assert h == read(WORK/(prefix+'a7.json'))['build']['candidate_ir']
        result[prefix+'kernels'] = h
    records, = (ROOT/'target/service/advance/servers/pairs/release/build').rglob('out/nativePuro.cl')
    http, = (PRIOR/'pairs/release/build').rglob('out/nativePuro.cl')
    old = read(REF/'advance/verification.json')['ir']['a6']
    for name, src in [('http', http), ('application', TODO), ('records', records)]:
        key, _ = handler(compiler, src, 'a7')
        assert key == old[name], name
        result[name] = key
    for name in ('relations','effects','observations','planning'):
        code, _ = emit(compiler, 'a7', True, HERE/(name+'.cl'))
        result[name] = sha256(code).hexdigest()
    return result


def eligibility(compiler):
    details = {}
    for name, old, expected in [('relations','f3',3), ('effects','a4',3),
                                ('observations','a5',0), ('planning','a5',0)]:
        path = HERE/(name+'.cl')
        prior, log = emit(compiler, old, True, path)
        nxt, report = emit(compiler, 'a7', True, path)
        diff = report.count('SEM V0 ')-log.count('SEM V0 ')
        assert diff == expected and (prior == nxt) == (expected == 0)
        details[name] = dict(origin=old, additional=diff, ir=sha256(nxt).hexdigest(),
                             plans=[s for s in report.splitlines() if s.startswith(('ARCO A7 ', 'SEAL A5 '))])
    data = {}
    for n in (1, 15, 16, 17, 31, 32, 33):
        fold = 'fn words' + (HERE/'planning.cl').read_text().split('fn words', 1)[1].split('pub extern', 1)[0]
        src = WORK/('direct-'+str(n)+'.cl')
        src.write_text(fold+'pub extern "C" fn small():u64 { var a:Array<u16>=[]; ' +
                       'a.push(123);'*n + ' return words(a); }\n')
        rows = {}
        for stage in ['a5', 'a6', 'a7']:
            ir, log = emit(compiler, stage, True, src)
            skip = (stage == 'a6' and n<32) or (stage == 'a7' and n<16)
            assert ('short callers' in log) == skip and (b'arco.loop:' in ir) != skip
            name = 'direct-'+str(n)+'-'+stage
            image = checks.library(ir, name)
            image.small.restype = checks.ct.c_uint64
            assert image.small() == n*123
            obj = WORK/(name+'.o')
            sp.run([*checks.CLANG, '-c', WORK/(name+'.ll'), '-o', obj], check=True)
            rows[stage] = dict(ir=sha256(ir).hexdigest(), bytes=len(ir), object_bytes=obj.stat().st_size)
        data[n] = rows
    return dict(details=details, short=data)


def process_order():
    """Distinguish short process timings from a change to the instructions."""
    from service_replay import HERE as prior, bench, replay
    service = ROOT/'target/service/review'
    ref = read(service/'replay.json')
    paths = {'a7':service/'replay-a7', 'a6':service/'replay-a6', 'f3':prior/'f3'}
    request, log = WORK/'short.http', WORK/'response.http'
    corpus, expected = bench.corpus(2048)
    request.write_bytes(corpus)
    assert digest(request)==ref['crud']['input_sha256']
    info = dict(corpus=digest(request), requests=len(expected), text={}, binaries={}, samples=[])
    for mode, path in paths.items():
        assert digest(path)==ref['binaries'][mode]
        info['binaries'][mode]=digest(path)
        # Exclude only the filename and section heading from the text dump.
        instructions = sp.check_output(['otool','-t',path]).splitlines()[2:]
        assert len(instructions)>100
        info['text'][mode] = sha256(b'\n'.join(instructions)).hexdigest()
    assert len(set(info['text'].values()))==1
    for r in range(121):
        for pos, mode in enumerate(order(max(r-1,0),len(paths),paths)):
            with request.open('rb') as src, log.open('wb') as out:
                ms, rss = timed([paths[mode]], replay.BATCH, src, out)
            assert digest(log)==ref['crud']['output_sha256'][mode]
            if r:
                info['samples'].append(dict(mode=mode, round=r, position=pos,
                                            ns=round(ms*1e6), peak_rss_bytes=rss))
    samples = {m:[s for s in info['samples'] if s['mode']==m] for m in paths}
    info['ratios'] = {m:paired(group,samples['a7']) for m,group in samples.items()}
    print('Short application repeat', info['ratios'], flush=True)
    return info


def validate():
    info = identity()
    info['modules'] = modules(COMPILER)
    info['eligibility'] = eligibility(COMPILER)
    info['inventory'] = inventory(COMPILER)
    print('Inventory', len(info['inventory']['programs']), info['inventory']['rejected'],
          info['inventory']['changed'], flush=True)
    info['independent'] = independent(COMPILER)
    info['oracles'] = digest(Path(oracles.__file__))
    info['order'] = process_order()
    save(WORK/'validation.json', info)


def variants():
    """Compare the candidate directly with both frozen storage policies."""
    from array import array
    assert sys.byteorder == 'little' and array('I').itemsize == 4
    info = identity()
    info['probe'] = digest(checks.PROBE)
    info['groups'] = {}
    graphs = {}
    shapes = {}
    for case, n, degree in [('chain', 4096, 1), ('tree', 32767, 2), ('wide', 262144, 16),
                            ('star', 1048576, 1048576), ('large-tree', 1048576, 4)]:
        offsets = array('I', (min(degree*i, n-1) for i in range(n+1)))
        data = checks.pack([n, 0]) + offsets.tobytes() + array('I', range(1, n)).tobytes()
        shapes[case] = dict(vertices=n, degree=degree)
        graphs[case] = data, n*(n+1)*(2*n+1)//6, max(1,262144//n)
    for name in ['graph','relations','effects']:
        source = OUT/'kernels.cl' if name == 'graph' else HERE/(name+'.cl')
        modes = {'graph':['a6','a5','a7'], 'relations':['f3','a4','a7'], 'effects':['a4','a5','a7']}[name]
        inputs, readers, modules = {}, {}, {}
        if name == 'graph':
            inputs = graphs
        else:
            for n in (31, 4096, 65537):
                data = checks.random.Random(445).randbytes(n)
                inputs[str(n)] = data, checks.expected(name, data), 262144//n
        for mode in modes:
            ir, _ = emit(COMPILER, mode, True, source)
            modules[mode] = sha256(ir).hexdigest()
            image = checks.library(ir, name+'-'+mode)
            f = image.sample_app
            f.argtypes = [checks.ct.c_void_p, checks.ct.c_char_p, checks.ct.c_size_t, checks.ct.c_size_t]
            f.restype = checks.ct.c_uint64
            readers[mode] = f, getattr(image, checks.APPS.get(name,name))
        assert modules[modes[1]] == modules['a7'] and modules[modes[0]] != modules['a7']
        results = {}
        for case, (data, expected, reps) in inputs.items():
            runs = {m:(lambda func=reader, fn=fn: func(fn, data, len(data), reps))
                    for m, (reader, fn) in readers.items()}
            row = checks.trial(runs, reps, reps*expected)
            row['input'] = sha256(data).hexdigest()
            if name == 'graph':
                row.update(shapes[case])
            row['unchanged_control'] = paired(row['samples'][modes[1]],row['samples']['a7'])
            results[case] = row
            print(name, case, row['ratio'], flush=True)
        info['groups'][name] = dict(modules=modules, modes=modes, results=results)
    save(WORK/'variants.json', info)


def audit():
    # A previous patch can name a different function after a source edit.
    # Inspect the exact bootstrap module and refuse any unreviewed patch.
    candidates = [p for p in (ROOT/'target/release/build/clust-native').glob('*/out/driver.ll')
                  if (p.parent/'package/arco.cl').exists()
                  and digest(p.parent/'package/arco.cl') == digest(WORK/'src/arco.cl')]
    if not candidates:
        raise RuntimeError('No matching release compiler package')
    module = max(candidates, key=lambda p:p.stat().st_mtime_ns)
    for src in (WORK/'src').glob('*.cl'):
        assert digest(src) == digest(module.parent/'package'/src.name), src.name
    ir = module.read_bytes()
    markers = {'rounded_p8':specialize.RESERVE_SITE, 'p10':specialize.SHARE_SITE, 'p11':specialize.REUSE_SITE}
    hits = {key:ir.count(value) for key,value in markers.items()}
    hooks = {key:ir.count(key.encode()) for key in ('@p10_equal(', '@p11_reuse(')}
    signatures = {k:re.findall(b'^define [^\\n]*@clust.f'+k.encode()+b'\\([^\\n]*', ir, re.M)[0].decode()
                  for k in ('3940','1088') if b'@clust.f'+k.encode()+b'(' in ir}
    current = sha256(ir).hexdigest()
    assert current != specialize.INPUT and specialize.specialize(ir) is None
    assert not any(hooks.values())
    src = ROOT/'compiler/bootstrap'
    for name in ('share.c','reuse.c'):
        sp.run(['clang','-std=c11','-fsyntax-only',src/name], check=True)
    return dict(observed=current, reviewed=specialize.INPUT, occurrences=hits, hooks=hooks,
                signatures=signatures, mask_constants=ir.count(b'i64 51188'), decision='keep P8+P9',
                sources={k:digest(src/k) for k in ['layout.h','specialize.py','share.c','reuse.c','build.rs']})


def bootstrap():
    info = identity()
    src = WORK/'src'
    sp.run(['python3','-B',ROOT/'compiler/bundle.py','--check','--stage',src],check=True)
    files = sorted(src.glob('*.cl'))
    inventory = ''.join(p.name+' '+digest(p)+'\n' for p in files)
    info.update(files=len(files), source=sha256(inventory.encode()).hexdigest(),
                support=digest(ROOT/'compiler/io.c'), audit=audit(), samples=[])
    save(WORK/'bootstrap.json', info)
    print('Bootstrap review', info['audit']['occurrences'], flush=True)
    path = WORK/'self.ll'
    modes = ['default','a6','a7']
    keys = {}
    for r in range(len(modes)):
        for pos, stage in enumerate(order(r, len(modes), modes)):
            sample = compile_once(COMPILER, stage, src/'driver.cl', path if stage=='a7' and r==0 else None)
            assert sample['ir'] == keys.setdefault(stage, sample['ir'])
            info['samples'].append(dict(mode=stage, round=r+1, position=pos, **sample))
            save(WORK/'bootstrap.json', info)
            print(stage, r+1, round(sample['ns']/1e9,3), round(sample['rss_bytes']/2**20,1), flush=True)
    exe = WORK/'self'
    sp.run(['clang','-Wno-override-module','-O0','-c',path,'-o',WORK/'self.o'],check=True)
    sp.run(['clang','-O2',ROOT/'compiler/io.c',WORK/'self.o','-o',exe],check=True)
    info['rebuilt'] = digest(exe)
    info['modules'] = modules(exe)
    assert info['modules'] == modules(COMPILER)
    again = compile_once(exe, 'a7', src/'driver.cl')
    assert again['ir'] == digest(path) == keys['a7']
    info['fixed_point'] = dict(ir=again['ir'], ir_bytes=again['ir_bytes'])
    info['summary'] = {}
    for mode in modes:
        rows = [s for s in info['samples'] if s['mode']==mode]
        info['summary'][mode] = dict(seconds=round(median(r['ns'] for r in rows)/1e9,4),
                                     peak_mib=round(median(r['rss_bytes'] for r in rows)/2**20,3),
                                     ir=keys[mode])
    save(WORK/'bootstrap.json',info)
    print('Rebuilt compiler reproduced the entire A7 module', again['ir'], flush=True)


if __name__ == '__main__':
    if not __debug__ or platform.system()!='Darwin' or platform.machine()!='arm64':
        raise RuntimeError('Use Darwin ARM64 with assertions enabled')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action',choices=['validate','variants','bootstrap'])
    WORK.mkdir(exist_ok=True,parents=True)
    checks.WORK = WORK
    checks.PROBE = HERE/'advance_probe.c'
    arguments = parser.parse_args()
    {'validate':validate,'variants':variants,'bootstrap':bootstrap}[arguments.action]()
