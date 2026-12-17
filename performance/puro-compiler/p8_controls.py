"""Check P8 lowerings, conservative refusals, failure and normal/unwind retirement."""
import os
from pathlib import Path
import subprocess
import tempfile

import lab
import c9_measure as c
import p8_build as b


def cases():
    simple=(b.SRC/"cases.cl").read_text()
    yield "positive",simple,"brg",0,None
    yield "reserve-failure",simple,"brg",0,48
    yield "capacity",simple.replace("b.data.len()==6","b.data.capacity()==8"),"br",0,None
    yield "prefilled",simple.replace("var row = Row.new();","var row = Row.new(); row.data.push(1);").replace(
        "b.data.len()==6 && b.data[4]==6","b.data.len()==7 && b.data[5]==6"),"brg",0,None
    yield "conditional",simple.replace("row.data.push(src[i]);","if i<5 { row.data.push(src[i]); }").replace(
        "b.data.len()==6","b.data.len()==5"),"br",0,None
    yield "two-pushes",simple.replace("row.data.push(src[i]);","row.data.push(src[i]); row.data.push(src[i]);").replace(
        "b.data.len()==6 && b.data[4]==6","b.data.len()==12 && b.data[8]==6"),"br",0,None
    yield "stride",simple.replace("i+=1;", "i+=2;",1).replace(
        "b.data.len()==6 && b.data[4]==6","b.data.len()==3 && b.data[2]==6"),"br",0,None
    yield "offset",simple.replace("var i: usize = 0;", "var i: usize = 1;",1).replace(
        "b.data.len()==6 && b.data[4]==6","b.data.len()==5 && b.data[3]==6"),"br",0,None
    yield "panic-live",simple.replace("temp[0] = i;","temp[0] = i; assert(i<3);"),"brg",101,None
    yield "panic-spare",simple.replace("var temp =","assert(i<3); var temp ="),"brg",101,None
    yield "early-return",simple.replace("var temp =","if i==3 { return total; } var temp =").replace(
        "count(a)==15","count(a)==3"),"brg",0,None
    yield "escape","""fn main(): i32 {
        let a: Array<usize> = [2,3,4,5,6,7];
        var sink: Array<Array<usize>> = [];
        while sink.len()<6 {
            var temp = a.copy();
            temp[0] = sink.len();
            sink.push(temp);
        }
        assert(sink[1][0]==1 && sink[5][0]==5 && a[0]==2);
        return 0;
    }""","b",0,None
    yield "different-element","""fn main(): i32 {
        let a: Array<i32> = [2,3,4,5,6,7];
        var i: usize = 0;
        while i<6 {
            var temp = a.copy();
            temp[0] = 9;
            assert(a[0]==2 && temp[0]==9);
            i+=1;
        }
        return 0;
    }""","",0,None
    yield "changing-length","""fn main(): i32 {
        var a: Array<usize> = [];
        var i: usize = 0;
        while i<12 {
            var temp = a.copy();
            assert(temp.len()==i);
            if i>0 { temp[0] = 12; assert(a[0]==0); }
            a.push(i);
            i+=1;
        }
        return 0;
    }""","br",0,None
    prefix=simple.split("fn main")[0]
    for n in (0,1,4,5,4096,4097):
        yield "length-"+str(n),prefix+"""
fn main(): i32 {
    var a: Array<usize> = [];
    while a.len()<COUNT { let x = a.len(); a.push(x); }
    let b = collect(a);
    assert(b.data.len()==COUNT);
    if b.data.len()!=0 { assert(count(a)==15 && a[0]==0); }
    return 0;
}""".replace("COUNT",str(n)),"brg",0,None
    yield "copy-failure",prefix+"""
fn main(): i32 {
    let a: Array<usize> = [2,3,4,5,6,7];
    assert(count(a)==15);
    return 0;
}""","br",101,48


def emit(host,path,mode,checks,policy="optimize"):
    env=dict(c.env(policy),PURO_P8=mode)
    env.pop("PURO_P8_MATRIX",None)
    env.pop("PURO_P8_REPORT",None)
    result=subprocess.run([host,"emit-llvm",path,"--release","--overflow-checks="+checks],
        cwd=c.BOOT,env=env,capture_output=True,timeout=60)
    assert result.returncode==0 and not result.stderr,(path,result.stderr[:700])
    return result.stdout


def execute(root,data,fail):
    ir=root/"test.ll"
    ir.write_bytes(data.replace(b"@realloc(",b"@p8_realloc(").replace(b"@free(",b"@p8_free("))
    exe=root/"test"
    subprocess.run(["clang","-Wno-override-module","-O3",ir,b.SRC/"fail.c","-o",exe],check=True)
    env=os.environ.copy()
    env.pop("P8_FAIL_BYTES",None)
    if fail:
        env["P8_FAIL_BYTES"]=str(fail)
    p=subprocess.run([exe],capture_output=True,env=env,timeout=10)
    other,mark,stats=p.stderr.rpartition(b"P8 lifetime ")
    assert mark,(p.returncode,p.stderr)
    calls,rejected,live=map(int,stats.split())
    assert live==0
    return (p.returncode,p.stdout,other),[calls,rejected,live]


def run(root):
    results={}
    for name,text,expected,code,fail in cases():
        src=root/(name+".cl")
        src.write_text(text)
        for checks in ("on","off"):
            base=emit(lab.HOST,src,"base",checks)
            assert emit(b.HOST,src,"base",checks)==base
            if name=="positive":
                for policy in ("off","analyze"):
                    assert emit(b.HOST,src,"both",checks,policy)==emit(lab.HOST,src,"base",checks,policy)
            opt=emit(b.HOST,src,"both",checks)
            flags="".join(k for k,token in (("b",b"p8.bulk:"),("r",b"p8.reuse:"),("g",b"p8.reserve:")) if token in opt)
            assert flags==expected,(name,flags,expected)
            ref,a=execute(root,base,None if name=="reserve-failure" else fail)
            obs,z=execute(root,opt,fail)
            assert ref==obs and ref[0]==code,(name,ref,obs)
            assert z[1]==int(bool(fail)),(name,z)
            if name=="positive":
                assert z[0]<a[0]
            print(name,checks,flags,a,z,flush=True)
            results[name+"/"+checks]=dict(source=lab.sha(src),plans=flags,status=code,base=a,candidate=z)
    c.save(b.OUT/"controls.json",results)


if __name__=="__main__":
    with tempfile.TemporaryDirectory(dir=b.ROOT) as folder:
        run(Path(folder))
