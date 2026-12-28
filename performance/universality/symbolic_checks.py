"""Reproduce the measured V modules, check emitted code and isolate new costs."""
import argparse
import ctypes
from hashlib import sha256
import json
from pathlib import Path
import random
from statistics import median
import time

import observations
from semantic import OUT, HERE, ROOT, build, cases, digest, emit, obj, measure, paired
from semantic_controls import compilation, failure_probe, instructions, matched_object, measure_schedule
from symbolic import STAGES, load, verify_controls


def recheck(compiler):
    result = {}
    for prefix in ('','alt-'):
        source = OUT/('equivalent.cl' if prefix else 'kernels.cl')
        controls = load(prefix+'symbolic-controls')
        verify_controls(controls,source,prefix)
        for stage in ['default','s6','u3',*STAGES]:
            ir,_ = emit(compiler,None if stage=='default' else stage,source=source)
            if stage in STAGES:
                data = load(prefix+stage)
                assert data['complete'] and len(data['samples'])==1225
                want = data['build']['candidate_ir']
            else:
                role = {'default':'baseline-puro','s6':'frozen-s6-app','u3':'frozen-u3-app'}[stage]
                want = digest(OUT/(prefix+role+'.ll'))
            result[prefix+stage] = sha256(ir).hexdigest()
            if result[prefix+stage]!=want:
                raise ValueError(f'{source.name} {stage} differs from measured IR')
    print('All application hashes match',flush=True)
    return result


def typed(compiler):
    result = {}
    for stage in ['u3',*STAGES]:
        row = observations.check(compiler,stage)
        original = load('observations-'+stage)
        assert row['ir']==original['ir'] and row['plans']==original['plans']
        result[stage] = row
    result['guard'] = observations.check(compiler,'v3',True)
    assert result['guard']['ir']==load('observations-v3')['fallback']['ir']
    return result


def faults(compiler):
    # Reuse the public byte ABI of the allocation probe and its updates symbol.
    path = OUT/'observe-fault.cl'
    path.write_text((HERE/'observations.cl').read_text().replace('fn observe(', 'fn updates('))
    traces = {}
    for mode in ('u3','v3'):
        ir,log = emit(compiler,mode,True,path)
        assert ('SEM V3 m0::amounts ' in log)==(mode=='v3')
        traces[mode] = failure_probe(ir.decode(),'updates')
    if traces['v3']!=traces['u3']:
        raise ValueError('Typed program changed allocator or fault behavior')
    return dict(traces=traces['v3'],source=digest(path),harness=digest(HERE/'semantic_probe.c'))


def timed_observations():
    # Construction, all six readers and cleanup are timed together. Compute
    # expected results separately and rotate the starting mode each round.
    modes = ['u3',*STAGES]
    readers = {}
    for mode in modes:
        reader = ctypes.CDLL(str(OUT/('observe-'+mode+'.dylib'))).observe
        reader.argtypes = [ctypes.c_char_p,ctypes.c_size_t]
        reader.restype = ctypes.c_uint64
        readers[mode] = reader
    payload = random.Random(901).randbytes(4097)
    expected = observations.model(payload)
    reps = 256
    samples = {m:[] for m in modes}
    for r in range(21):
        pos = r%len(modes)
        for i,m in enumerate(modes[pos:]+modes[:pos]):
            f = readers[m]
            start = time.monotonic_ns()
            total = sum(f(payload,len(payload)) for _ in range(reps))
            ns = time.monotonic_ns()-start
            if total!=expected*reps:
                raise ValueError(m+' returned an incorrect aggregate')
            if r:
                samples[m].append(dict(round=r,position=i,ns=ns))
    summary = {}
    for m,rows in samples.items():
        summary[m] = dict(us=round(median(s['ns'] for s in rows)/reps/1000,5),ratio=paired(samples['u3'],rows))
        print('observe',m,summary[m],flush=True)
    return dict(reps=reps,bytes=len(payload),sha256=sha256(payload).hexdigest(),expected=expected,
                samples=samples,summary=summary)


def repeat():
    info = load('v3')['build']
    modes = ['candidate','frozen-u3-app']
    for m in modes:
        assert digest(OUT/m)==info['binaries'][m]
    tests = {k:dict(cases()[k],modes=modes,rounds=30) for k in ('graph','mq','mq-7','mq-255')}
    measure.rotate(info,None,tests,OUT/'symbolic-repeat.json',False)
    data = load('symbolic-repeat')
    assert data['complete'] and len(data['samples'])==240
    for test in tests:
        group = [[s for s in data['samples'] if s['test']==test and s['mode']==m] for m in modes]
        print('repeat',test,paired(group[1],group[0]),flush=True)


def same_algorithm():
    info = load('v3')['build']
    ir = (OUT/'candidate.ll').read_bytes()
    assert info['candidate_ir']==sha256(ir).hexdigest()
    matched_object(ir)
    build.verify(info,build.link_flags(),['same-arm64'],{})
    info.update(assembly=digest(HERE/'semantic_world.s'),controls=digest(HERE/'semantic_controls.py'))
    measure_schedule(info,['candidate','same-arm64'],'symbolic-schedule')


def run(compiler, bootstrap):
    info = dict(compiler=digest(compiler),script=digest(Path(__file__)),applications=recheck(compiler))
    if bootstrap:
        info['typed'] = {}
        for stage in ['u3',*STAGES]:
            ir,_ = emit(compiler,stage,source=HERE/'observations.cl')
            key = sha256(ir).hexdigest()
            assert key==load('observations-'+stage)['ir']
            info['typed'][stage] = key
        (OUT/'symbolic-bootstrap.json').write_text(json.dumps(info,indent=2)+'\n')
        return
    info['typed'] = typed(compiler)
    info['faults'] = faults(compiler)
    info['assembly'] = {}
    for prefix in ('','alt-'):
        for role in ('candidate','frozen-u3-app'):
            name = prefix+role
            assert digest(OUT/(name+'.ll'))==info['applications'][prefix+('v3' if role=='candidate' else 'u3')]
            obj('compare-'+name,(OUT/(name+'.ll')).read_bytes())
        info['assembly'][prefix+'v3'] = instructions('compare-'+prefix+'frozen-u3-app.s',
                                                      'compare-'+prefix+'candidate.s','v3')
    info['observations'] = timed_observations()
    (OUT/'symbolic-checks.json').write_text(json.dumps(info,indent=2)+'\n')
    compilation(OUT/'baseline',compiler,OUT/'frozen-s6',OUT/'frozen-u3')
    repeat()
    same_algorithm()


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--compiler',type=Path,default=ROOT/'target/release/clust')
    parser.add_argument('--bootstrap',action='store_true')
    args = parser.parse_args()
    if not __debug__:
        parser.error('Enable assertions')
    run(args.compiler.resolve(),args.bootstrap)
