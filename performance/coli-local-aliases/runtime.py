"""Build the corpus twice from captured IR, then compare actual runs."""
import argparse
import json
from pathlib import Path
import struct
import subprocess as sp
from corpus import LAB, OUT, WORK, VERSIONS, digest, order, run

CLIENT = LAB/'fixtures/todo_client.c'
BIN = WORK/'programs'


def inputs(name):
    if name.endswith('puro/observers.cl'):
        data = bytes(range(256))*128
        return struct.pack('>HHHB',1,len(data),5,73)+data
    if name.endswith('runtime_dot.cl'):
        return bytes([37,91,37])
    if name == 'performance/logquery/main.cl':
        return b'api\t200\t49\t92\tok\nweb\t503\t1200\t67\tERROR\ninvalid\n'*8192
    if name.endswith('p13/search.cl'):
        return b'1\n0 1 0 20 1\n'
    if name.endswith('p14/postfix.cl'):
        return b'23+'
    if name == 'compiler/main.cl':
        code = Path('examples/classes/main.cl').read_bytes()
        return b'PC01'+struct.pack('<QQ',1,7)+b'main.cl'+struct.pack('<Q',len(code))+code
    if name == 'compiler/graph_probe.cl':
        return b'\x00\x03\x01\x00\x00\x00'
    if name == 'compiler/semantic_probe.cl':
        return b''
    return b'Q'


def peers(name):
    if 'mixed_rust' in name:
        return ['examples/mixed_rust/device.c']
    if name in ('assembled/postgres.cl','performance/todo/clust/main.cl'):
        return [CLIENT]
    if name == 'assembled/native-http.cl':
        return [CLIENT,'-DHTTP_CLIENT']
    if name.endswith('async_pg/codec.cl'):
        codec = BIN/'codec.c'
        body = CLIENT.read_text().replace('nativePuroCodec','todoCodec')
        body = body[:body.index('    input = "GET')] + body[body.index('    input = "{'):]
        body = body[:body.index('    input = "abc')] + body[body.index('    return 0;\n}\n#else'):]
        codec.write_text(body)
        return [codec,'-DHTTP_CLIENT']
    if name.endswith(('logquery/retention.cl','p9/pipeline.cl')):
        return ['performance/logquery/probe.c']
    return []


def build(name, record, tag):
    i = record['id']
    ir = WORK/tag/'ir'/f'{i}.ll'
    obj = BIN/tag/f'{i}.o'
    exe = BIN/tag/str(i)
    assert digest(ir.read_bytes()) == record['emit-llvm'][1]
    sp.run(['clang','-O3','-Wno-override-module','-c',ir,'-o',obj], check=True)
    sp.run(['clang','-O3',obj,*peers(name),WORK/tag/'libclust_runtime.a',
            '-lpthread','-ldl','-lm','-liconv','-o',exe], check=True)
    return digest(obj.read_bytes())


def wrapping(name):
    return name in {
        'performance/bench/puro/reduce.cl', 'performance/bench/runtime_dot.cl',
        'performance/bench/vec_large.cl', 'performance/bench/vec_reuse.cl',
        'performance/logquery/signal.cl',
        'performance/single-active-reference/async/tasks_direct.cl',
        'performance/single-active-reference/pairs_copy.cl',
        'performance/single-active-reference/pairs_direct.cl',
        'performance/single-active-reference/rows_direct.cl',
    }


def build_wrapping(name, i):
    # These benchmark generators deliberately use wrapping arithmetic.
    # Keep the checked objects for the main corpus comparison as well.
    results = {}
    for tag in VERSIONS:
        ir = BIN/tag/f'{i}-wrap.ll'
        obj = ir.with_suffix('.o')
        with ir.open('wb') as stream:
            sp.run([WORK/tag/'clust','emit-llvm',name,'--release','--overflow-checks=off'],
                   stdout=stream,check=True)
        sp.run(['clang','-O3','-Wno-override-module','-c',ir,'-o',obj],check=True)
        sp.run(['clang',obj,WORK/tag/'libclust_runtime.a','-lpthread','-ldl','-lm',
                '-liconv','-o',BIN/tag/f'{i}-wrap'],check=True)
        results[tag] = dict(ir=digest(ir.read_bytes()),obj=digest(obj.read_bytes()))
    assert results['old']==results['new']
    return results


def execute(name, i, rounds):
    seed = inputs(name)
    binary = f'{i}-wrap' if wrapping(name) else str(i)
    samples = {tag: [] for tag in VERSIONS}
    expected = None
    for n in range(-1, rounds):
        for tag in order(i+n):
            sample, code, out, err = run([BIN/tag/binary], seed, BIN)
            result = [code, digest(out), digest(err)]
            if expected is None:
                expected = result
                if code < 0 or err:
                    print('inspect', name, code, err[:140], flush=True)
            assert result == expected, (name,tag,n,expected,result)
            if n >= 0:
                samples[tag].append(sample)
    if expected[0] < 0 or (expected[0] == 101 and expected[2] != digest(b'')):
        raise RuntimeError(f'unexpected failure for {name}')
    return dict(name=name,id=i,wrapping=wrapping(name),stdin=digest(seed),output=expected,samples=samples)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('action',choices=['build','run','wrap','verify'])
    parser.add_argument('--tag',choices=VERSIONS)
    parser.add_argument('--rounds',type=int,default=6)
    parser.add_argument('--ids',type=int,nargs='+')
    args = parser.parse_args()
    for tag in VERSIONS:
        (BIN/tag).mkdir(parents=True,exist_ok=True)
    if args.action == 'verify':
        refs = json.loads((OUT/'old.json').read_text())
        checked = {}
        for name,row in refs.items():
            if not wrapping(name):
                continue
            results = {}
            for tag in VERSIONS:
                exe = BIN/tag/str(row['id'])
                _, code, out, err = run([exe],inputs(name),BIN)
                assert code == 101 and b'Clust panic' in err, (name,code,err[:200])
                results[tag] = [code,digest(out),digest(err)]
                _, code, out, err = run([str(exe)+'-wrap'],inputs(name),BIN)
                assert code >= 0 and not err, (name,code,err[:200])
                results[tag].extend([code,digest(out)])
            assert results['old']==results['new']
            checked[name] = results
            print('verified',name,flush=True)
        (OUT/'checked-faults.json').write_text(json.dumps(checked,indent=1)+'\n')
    elif args.action == 'wrap':
        refs = json.loads((OUT/'old.json').read_text())
        results = {name:build_wrapping(name,row['id']) for name,row in refs.items() if wrapping(name)}
        (OUT/'wrapping.json').write_text(json.dumps(results,indent=1)+'\n')
    elif args.action == 'build':
        for tag in ([args.tag] if args.tag else VERSIONS):
            refs = json.loads((OUT/f'{tag}.json').read_text())
            hashes = {}
            for name, row in refs.items():
                if row['emit-llvm'][0] or (args.ids and row['id'] not in args.ids):
                    continue
                try:
                    hashes[name] = build(name,row,tag)
                except sp.CalledProcessError:
                    print('failed',name,flush=True)
                if row['id']%25==0:
                    print(tag,row['id'],flush=True)
            if not args.ids:
                (OUT/f'objects-{tag}.json').write_text(json.dumps(hashes,indent=1)+'\n')
                assert len(hashes)==sum(v['emit-llvm'][0]==0 for v in refs.values())
    else:
        refs = json.loads((OUT/'old.json').read_text())
        with (OUT/('runtime.jsonl' if not args.ids else 'subset.jsonl')).open('w') as stream:
            for name,row in refs.items():
                if row['emit-llvm'][0] or (args.ids and row['id'] not in args.ids):
                    continue
                print('running',row['id'],name,flush=True)
                data = execute(name,row['id'],args.rounds)
                print(json.dumps(data,separators=(',',':')),file=stream,flush=True)
