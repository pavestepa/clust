"""Positive and refusal cases for shortening cleanup on a later call path."""
from pathlib import Path
import os
import subprocess
import tempfile

import lab
from p9_build import HOST, ROOT, SRC, OUT, b, c


def cases():
    simple=(SRC/"pipeline.cl").read_text()
    # Meet the pipeline profitability threshold independently of the test logic.
    names=[f"helper{i}" for i in range(10)]
    text="".join(f"fn {name}() {{}}\n" for name in names)+simple.replace(
        "    stage();","    "+" ".join(f"{name}();" for name in names)+"\n    stage();")
    yield "short",simple,False,0
    yield "last-use",text,True,0
    yield "later-read",text.replace("stage();","stage(); consume(values);"),False,0
    yield "later-write",text.replace("stage();","stage(); values[2]=4;"),False,0
    yield "reassign",text.replace("stage();","stage(); let empty: Array<usize> = []; values=empty;"),False,0
    yield "copied-element",text.replace("consume(values);","consume(values); let v = values.at(5);").replace(
        "stage();","stage(); assert(v==5);"),True,0
    yield "back-edge",text.replace("consume(values);","var i: usize=0; while i<2 { consume(values);").replace(
        "stage();","stage(); i+=1; }"),False,0
    yield "fallback",text.replace("stage();","if values.len()>0 { stage(); consume(values); }"),False,0
    yield "panic-before",text.replace("consume(values);","assert(values.len()==0); consume(values);"),True,101
    yield "panic-after",text.replace("assert(scratch[10]==10);","assert(scratch[10]==11);"),True,101
    yield "return",text.replace("consume(values);","if values.len()==128 { return 7; } consume(values);"),True,7
    custom="""class Item {
    pub number: usize
    new(n: usize) { self.number=n; }
    drop() { unsafe* { snapshot(); } }
}
"""
    owning=custom+text.replace("values: Array<usize>","values: Array<Item>").replace(
        "values[127]==127","values[127].number==127").replace("values.push(n);","values.push(Item.new(n));")
    yield "user-drop",owning,False,0
    borrowed=owning.replace("    drop() { unsafe* { snapshot(); } }","").replace(
        "consume(values);","consume(values); let v=values.at(5);")
    yield "loan",borrowed.replace("stage();","stage(); assert(v.number==5);"),False,0


def emit(host,path,checks,policy="optimize"):
    env=dict(c.env(policy),PURO_P8="both")
    env.pop("PURO_P8_REPORT",None)
    env.pop("PURO_P8_MATRIX",None)
    result=subprocess.run([host,"emit-llvm",path,"--release","--overflow-checks="+checks],
        cwd=c.BOOT,env=env,capture_output=True,timeout=60)
    assert result.returncode==0,(path,result.stderr[:700])
    logs=result.stderr.decode().splitlines()
    assert all(x.startswith(("P9 refused ","P9 release ")) for x in logs),logs
    return result.stdout,logs


def run(root,ir):
    path=root/"module.ll"
    exe=root/"test"
    path.write_bytes(ir.replace(b"@realloc(",b"@probe_realloc(").replace(b"@free(",b"@probe_free("))
    subprocess.run(["clang","-Wno-override-module","-O3",path,b.alloc.PROBE,"-o",exe],check=True)
    env=dict(os.environ,MallocScribble="1")
    proc=subprocess.run([exe],env=env,capture_output=True,timeout=10)
    assert not proc.stdout
    # The independent probe emits a final line of four totals. Earlier
    # snapshot calls print space-separated bytes, including before a fault.
    rest,requests,total,peak,final=(b"probe "+proc.stderr).rsplit(None,4)
    assert int(final)==0 and int(requests)>0
    return proc.returncode,rest[5:].strip(),[int(x) for x in (requests,total,peak,final)]


def controls(root):
    results={}
    for name,text,admit,code in cases():
        src=root/(name+".cl")
        src.write_text(text)
        for checks in ("on","off"):
            base,empty=emit(b.HOST,src,checks)
            opt,plans=emit(HOST,src,checks)
            release=[x for x in plans if x.startswith("P9 release ")]
            assert not empty and bool(release)==admit and (base!=opt)==admit,(name,plans)
            if name=="last-use":
                for mode in ("off","analyze"):
                    assert emit(b.HOST,src,checks,mode)==emit(HOST,src,checks,mode)
            a,pre,left=run(root,base)
            z,post,right=run(root,opt)
            assert a==z==code and left[:2]==right[:2] and left[2]>=right[2],(name,a,z,left,right)
            if name in ("last-use","copied-element","panic-after"):
                a_prefix,b_prefix=(b"1024 ",b"0 ") if code else (b"1024 3072",b"0 2048")
                assert pre.startswith(a_prefix) and post.startswith(b_prefix)
                assert pre[len(a_prefix):]==post[len(b_prefix):] and left[2]==3072 and right[2]==2048
            else:
                assert pre==post and left==right,(name,pre,post)
            if name=="loan":
                assert len(plans)==1 and plans[0].startswith("P9 refused ")
            if name=="user-drop":
                assert len(pre.split())==130
            results[name+"/"+checks]=dict(source=lab.sha(src),plans=plans,status=code,
                before=pre.decode().replace(str(root),"<test>"),after=post.decode().replace(str(root),"<test>"),
                base=left,candidate=right)
        print(name,plans,flush=True)
    c.save(OUT/"controls.json",results)


if __name__=="__main__":
    with tempfile.TemporaryDirectory(dir=ROOT) as folder:
        controls(Path(folder))
