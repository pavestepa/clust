"""Measure checked IR emission with and without A8.4 proposals left by an edit."""
from hashlib import sha256
from pathlib import Path
import re
from statistics import median
import subprocess as sp
import tempfile

import reuse as bench
from reuse import WORK, OUT, COMPILER, NAMES, STAGE, PRIOR, digest, save, order, builds, checks
from reuse_checks import program
from semantic import paired

CACHE = 'lira-a84-v1.bin'
LANES = (PRIOR,'uncached','empty','edited','identical')


def command(src):
    return [COMPILER,'emit-llvm',src,'--release','--overflow-checks=on']


def env(folder=None, stage=STAGE):
    values = dict(builds.BASE, CLUST_SEMANTIC=stage, CLUST_PURO='optimize',
                  CLUST_RUSTC='/missing', CLUST_CARGO='/missing')
    if folder is not None:
        values['CLUST_SEMANTIC_CACHE'] = str(folder)
    return values


def explain(src, folder=None, **options):
    settings = dict(env(folder), CLUST_PURO_EXPLAIN='1', **options)
    p = sp.run(command(src), env=settings, capture_output=True, check=True, timeout=60)
    assert b'emission fallback' not in p.stderr and b'PURO rejected physical' not in p.stderr
    log = p.stderr.decode()
    events = dict(re.findall(r'^LIRA A8.4 (\S+) cache=(hit|miss)$', log, re.M))
    if folder is not None:
        assert 'LIRA A8.4 reuse hits=' in log
    return dict(ir=sha256(p.stdout).hexdigest(),events=events,
                fragments=log.count('LIRA A8 '), verified=log.count('SEAL A8 '))


def corpus():
    full = (OUT/'kernels.cl').read_text()
    for case in NAMES:
        before, after = [s.split('\n',1)[1] for s in builds.kernel(case,'cl')]
        assert full.count(before)==1
        yield case,full,full.replace(before,after)
    src = builds.TODO.read_text()
    assert src.count('== 4096')==1
    yield 'todo',src,src.replace('== 4096','== 4095')
    src = program(6)
    yield 'caller',src,src.replace('return both(items);','return both(items) + 1;')


def snapshot(path):
    return path.read_bytes() if path.exists() else b''


def restore(path, value):
    if value:
        path.write_bytes(value)
    else:
        path.unlink(missing_ok=True)


def invalidations():
    # Keep one source path for the cached and independent emissions. Each
    # mutation starts from the same unaltered seed to avoid accidental hits.
    word = checks.WORD
    record = checks.source('logs-logs')
    tests = {
        'caller':(word,word.replace('return both(items);','return both(items) + 1;'),'both','hit',{}),
        'control':(word,word.replace('if left == 17','if left != 17'),'both','miss',{}),
        'type':(word,word.replace('u16','u32'),'both','miss',{}),
        'abi':(word,word.replace('fn folded(', 'fn renamed('),'both','miss',{}),
        'helper':(record,record.replace('if match_text(', 'assert(i != 19); if match_text('),'combined','miss',{}),
        'target':(checks.source('world-world'), checks.source('world-world'),'combined','miss',
                  {'CLUST_SEMANTIC_PORTABLE':'1'}),
        'policy':(word,word,'both','miss',{'CLUST_PURO_TRIALS':''}),
        'stride':(word,word.replace('j += 1','j += 2'),'both','miss',{}),
    }
    results = {}
    for key,(original,changed,fn,expected,options) in tests.items():
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            folder = Path(tmp)
            src = folder/'change.cl'
            src.write_text(original)
            cold = explain(src,folder)
            assert cold['events']['m0::'+fn]=='miss'
            src.write_text(changed)
            edited = explain(src,folder,**options)
            assert edited['events']['m0::'+fn]==expected, (key,edited)
            warm = explain(src,folder,**options)
            assert warm['events']['m0::'+fn]=='hit'
            independent = explain(src,None,**options)
            for k in ('ir','fragments','verified'):
                assert independent[k]==warm[k]==edited[k]
            results[key] = dict(before=sha256(original.encode()).hexdigest(), after=digest(src),
                                cold=cold, edited=edited, warm=warm, independent=independent)
    assert results['stride']['warm']['fragments']==1
    assert results['helper']['warm']['fragments']==0
    return results


def summarize(row):
    summary = {}
    for lane, entries in row['samples'].items():
        assert [s['round'] for s in entries]==list(range(1,21))
        assert sorted(s['position'] for s in entries)==sorted(list(range(len(LANES)))*4)
        assert all(s['ns']>0 and s['rss_bytes']>0 for s in entries)
        summary[lane] = dict(ms=round(median(s['ns'] for s in entries)/1e6,4),
                             peak_mib=round(median(s['rss_bytes'] for s in entries)/2**20,4),
                             time_ratio=list(paired(entries,row['samples']['uncached'])))
    return summary


def collect(case, original, changed, folder):
    cache = folder/CACHE
    src = folder/'input.cl'
    ir = folder/'out.ll'
    src.write_text(original)
    before = explain(src,folder)
    seed = snapshot(cache)
    old = digest(src)
    src.write_text(changed)
    edited = explain(src,folder)
    ready = snapshot(cache)
    exact = explain(src,folder)
    off = explain(src)
    assert exact['ir']==edited['ir']==off['ir'] and off['ir']!=before['ir']
    assert all(v=='hit' for v in exact['events'].values())
    if case in NAMES:
        assert edited['events']=={'m0::'+name:('miss' if case==name else 'hit') for name in NAMES}
    if case=='caller':
        assert edited['events']['m0::both']=='hit' and edited['fragments']==6
    row = dict(original=old,source=digest(src),before=before,edited=edited,identical=exact,uncached=off,
               bytes=len(ready),samples={k:[] for k in LANES})
    prepared = {'empty':b'', 'edited':seed, 'identical':ready}
    for r in range(21):
        for pos, lane in enumerate(order(max(0,r-1),len(LANES),LANES)):
            if lane in prepared:
                restore(cache,prepared[lane])
            settings = env(folder if lane in prepared else None, PRIOR if lane==PRIOR else STAGE)
            measured = builds.timed(command(src),settings,ir)
            if lane==PRIOR:
                assert row.setdefault('prior_ir',digest(ir))==digest(ir)
            else:
                assert digest(ir)==off['ir']
            if r:
                row['samples'][lane].append(dict(round=r,position=pos,**measured))
    row['summary'] = summarize(row)
    return row


if __name__ == '__main__':
    if not __debug__:
        raise RuntimeError('Assertions required')
    bench.setup()
    WORK.mkdir(exist_ok=True,parents=True)
    data = dict(compiler=digest(COMPILER), script=digest(Path(__file__)), checks=invalidations(), cases={})
    for key, base, edited in corpus():
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            result = collect(key,base,edited,Path(tmp))
            data['cases'][key] = result
            print(key,result['edited']['events'],result['summary']['edited'],flush=True)
    save(WORK/'cache.json',data)
