"""Execute every changed replay module, including the Todo stdio transport."""
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess as sp

from semantic import OUT, ROOT, digest, emit
from symbolic import STAGES, load


def request(method, path, body=''):
    payload = body.encode()
    return (f'{method} {path} HTTP/1.1\r\nHost: local\r\nContent-Length: {len(payload)}\r\n\r\n'
            .encode()+payload)


def replay():
    compiler = ROOT/'target/release/clust'
    inventory = load('symbolic-parity')
    dot = 'performance/bench/runtime_dot.cl'
    todo = 'performance/todo/clust/main.cl'
    transport = ROOT/'performance/todo/transport.c'
    assert digest(compiler)==inventory['compiler']
    for stage in STAGES:
        assert set(inventory['changes'][stage])=={dot,todo}
    # The original generator overflows before calling sum in checked mode.
    # Preserve the entire sum and both lengths, generate ones and visit once.
    bounded = OUT/'bounded-dot.cl'
    source = (ROOT/dot).read_text()
    assert source.count('6364136223846793005')==2 and source.count('r < 4096')==1
    bounded.write_text(source.replace('6364136223846793005','0').replace('r < 4096','r < 1'))
    batch = b''.join([
        request('GET','/todos'), request('POST','/todos','{"title":"one"}'),
        request('POST','/todos',r'{"title":"a\"b"}'), request('GET','/todos/1'),
        request('PATCH','/todos/1','{ "done" : true }'), request('GET','/todos'),
        request('PATCH','/todos/2','{"title":"two"}'), request('DELETE','/todos/1'),
        request('GET','/todos/1'), request('GET','/todos/2'),
        request('POST','/todos','{"title":"'), request('POST','/todos','{"title":""}'),
        request('PATCH','/todos/2','{"done":null}'), request('GET','/todos'),
    ])
    report = dict(compiler=digest(compiler),script=digest(Path(__file__)),transport=digest(transport),
                  inventory=digest(OUT/'symbolic-parity.json'),programs={})
    for label,src,inputs in [('original',dot,[b'']),('bounded',str(bounded),[b'',bytes([2,4,3]),bytes([1,0,0])]),
                             ('todo',todo,[batch])]:
        group = dict(source=digest(ROOT/src),inputs=[sha256(i).hexdigest() for i in inputs],runs={})
        for stage in ['u3',*STAGES]:
            ir,log = emit(compiler,stage,True,src)
            key = sha256(ir).hexdigest()
            if label!='bounded':
                assert key==inventory['inputs'][src][stage]['ir']
            elif stage!='u3':
                assert 'SEM V0 m0::sum proved read' in log
            binary = OUT/('replay-'+label+'-'+stage)
            module = binary.with_suffix('.ll')
            module.write_bytes(ir)
            extra = [transport] if label=='todo' else []
            sp.run(['clang','-O3','-mcpu=native','-Wno-override-module',module,*extra,'-o',binary],
                   check=True,timeout=60)
            runs = []
            for n,payload in enumerate(inputs):
                result = sp.run([binary],cwd=OUT,input=payload,capture_output=True,timeout=15,env={})
                if label=='todo':
                    assert result.returncode==0
                    statuses = [int(s) for s in re.findall(rb'HTTP/1.1 (\d+)',result.stdout)]
                    assert statuses==[200,201,201,200,200,200,200,200,404,200,400,400,400,200], statuses
                    assert result.stdout.endswith(b'[{"id":2,"title":"two","done":false}]')
                elif label=='bounded' and n<2:
                    assert result.returncode==0 and int(result.stdout)==65535+n*2
                else:
                    assert result.returncode!=0 and result.stderr
                runs.append(dict(status=result.returncode,output=sha256(result.stdout).hexdigest(),
                                 diagnostics=result.stderr.decode().removeprefix(str(ROOT)+"/")))
            if stage!='u3':
                assert runs==group['runs']['u3']['results'], (label,stage,runs)
            else:
                print(label,runs,flush=True)
            group['runs'][stage] = dict(ir=key,results=runs)
        report['programs'][label] = group
    (OUT/'symbolic-replay.json').write_text(json.dumps(report,indent=2)+'\n')


if __name__=='__main__':
    if not __debug__:
        raise RuntimeError('Enable assertions')
    replay()
