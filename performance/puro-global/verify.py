"""Semantic controls for the native PURO experiments. Run fixtures.py first."""
import argparse
import json
import signal
import subprocess as sp
from compare import OUT, PERF, ENV, run

def emit(stage, src, mode, check='on', rust=False):
    cmd = [OUT / stage / 'clust', 'emit-llvm', src, '--release', '--overflow-checks='+check]
    if rust:
        cmd.append('--by-rust-compile')
    return run(cmd, env=dict(ENV, CLUST_PURO=mode, CLUST_PURO_EXPLAIN='1'))

def link(ir, folder, probe=False):
    path = folder / 'app.ll'
    exe = folder / 'app'
    if probe:
        assert b'@malloc(' not in ir and b'@calloc(' not in ir
        ir = ir.replace(b'@realloc(', b'@probe_realloc(').replace(b'@free(', b'@probe_free(')
    path.write_bytes(ir)
    run(['clang', '-Wno-override-module', '-O3', path,
         *([PERF / 'logquery/probe.c'] if probe else []),
         OUT / 'g0/libclust_runtime.a', '-lpthread', '-ldl', '-lm', '-liconv', '-o', exe])
    return exe

def verify(stage):
    folder = OUT / stage / 'controls'
    folder.mkdir(exist_ok=True, parents=True)
    data = {}
    double = json.loads((PERF / 'results/2026-12-17/puro-compiler/ownership/double-panic.json').read_text())['source']
    panic = double.replace('assert(false);', 'items.set(0, Item.new(2));')
    normal = panic.replace('assert(self.id!=1);', '')
    for name, body in [('normal',normal), ('panic',panic), ('double',double),
                       ('pending', double.replace('assert(false);','items.push(Item.new(2)); assert(false);')),
                       ('cleanup', panic.replace('items.set(0,', 'items.push(Item.new(3)); items.set(0,'))]:
        for check in ('on','off'):
            src = OUT / (name+'.cl')
            src.write_text(body)
            for mode in ('off','optimize'):
                ref = emit('g0',src,mode,check,True)
                test = emit(stage,src,mode,check)
                results = []
                for item in (ref,test):
                    p = sp.run([link(item.stdout,folder)],capture_output=True,timeout=10)
                    results.append(dict(status=p.returncode,output=p.stdout.decode(),error=p.stderr.decode()))
                key = name+'-'+check+'-'+mode
                data[key] = dict(ir_match=ref.stdout==test.stdout, reference=results[0], actual=results[1])
                assert results[0]['status']=={'normal':0, 'panic':101,'cleanup':101}.get(name,-signal.SIGABRT), (key,results)
                if stage!='g0':
                    assert data[key]['ir_match'], key
                    assert results[0]==results[1],(key,results)
                print(key, data[key]['ir_match'], results[0]['status'],results[1]['status'],flush=True)
                (OUT / (stage+'-verify.json')).write_text(json.dumps(data,indent=1)+'\n')

def retention(stage):
    folder = OUT / stage / 'controls'
    folder.mkdir(exist_ok=True, parents=True)
    data = []
    for copies in (1,8,9,16):
        for observer in (False,True):
            source = PERF / 'logquery/retention.cl' if copies==1 else OUT / f'copies{copies}.cl'
            src = folder / 'retain.cl'
            text = source.read_text()
            if observer:
                text = text.replace('// SECOND_USE','assert(original.len() == bytes);')
            src.write_text(text)
            for mode in ('off','optimize'):
                proc = emit(stage,src,mode)
                released = b'release copied source' in proc.stderr
                assert not released or (not observer and mode=='optimize')
                exe = link(proc.stdout,folder,True)
                for i in range(12):
                    p = run([exe],input=bytes([i]),timeout=10)
                    before,after,requests,total,peak,end = map(int,p.stderr.split())
                    size = [4096,1048576,16777216][i%3]
                    assert before==after==peak-(size if released else 0) and end==0 and peak>=size
                    data.append(dict(copies=copies, observer=observer, mode=mode, input=i,
                                     released=released,before=before,after=after,requests=requests,
                                     total=total, peak=peak, end=end))
                print(copies,observer,mode,released,before,flush=True)
                (OUT / (stage+'-retention.json')).write_text(json.dumps(data,indent=1)+'\n')

def layouts(stage):
    folder = OUT/stage/'controls'
    folder.mkdir(exist_ok=True, parents=True)
    data = {}
    for depth in (8,9):
        ty = '(u64,'*depth+'u64'+')'*depth
        expr = '(x,'*depth+'x+1'+')'*depth
        path = ' .1'*depth
        source = OUT/f'depth{depth}.cl'
        source.write_text(f'''fn main():i32 {{
    var rows:Array<{ty}>=[];
    var i:usize=0;
    while i<4096 {{
        let x=i as u64;
        rows.push({expr});
        i+=1;
    }}
    println(rows.at(13){path}+rows.at(18).0);
    return 0;
}}
''')
        for check in ('on','off'):
            for mode in ('off','optimize'):
                r = emit(stage,source,mode,check)
                packed = b'compact row vector' in r.stderr
                assert packed==(depth==8 and mode=='optimize')
                assert run([link(r.stdout,folder)]).stdout==b'32\n'
                data[f'depth{depth}-{check}-{mode}'] = dict(packed=packed,output=32)
    if stage!='g0':
        for check in ('on','off'):
            for mode in ('off','optimize'):
                r = emit(stage,OUT/'forward.cl',mode,check)
                value = run([link(r.stdout,folder)],input=b'Q').stdout
                assert value==b'2251562185916435\n'
                data[f'forward-{check}-{mode}'] = dict(output=int(value))
    (OUT/(stage+'-layouts.json')).write_text(json.dumps(data,indent=1)+'\n')


if __name__=='__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('stage')
    tests = {'weak':verify,'retention':retention,'layouts':layouts}
    parser.add_argument('tests', nargs='+',choices=list(tests))
    args = parser.parse_args()
    for test in args.tests:
        tests[test](args.stage)
