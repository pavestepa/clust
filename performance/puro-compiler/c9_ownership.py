"""C9 derived ownership and scheduling controls with observable Rust counterparts."""
from pathlib import Path
import subprocess
import tempfile

import lab
import c7_compare
import c9_cases
import c9_measure as c

ORACLE = lab.HERE/"oracle/ownership.rs"
ITEM = """class Item {
    pub id: i32;
    new(id: i32) { self.id = id; }
    drop() { print(self.id); }
}
"""


def controls():
    yield "shared", ITEM+"""fn main(): i32 {
    let a: shared Item = shared Item.new(7);
    let b = a;
    let handle: weak Item = a;
    print(b.read(item => item.id));
    assert(handle.is_alive());
    return 0;
}
"""
    stale = ITEM+"""fn main(): i32 {
    var items: Array<Item> = [];
    let item = Item.new(1);
    let handle: weak Item = item;
    items.push(item);
    items.reserve(200);
    assert(handle.is_alive());
    items.set(0, Item.new(2));
    assert(!handle.is_alive());
    print(0);
    return 0;
}
"""
    yield "stale", stale
    yield "stale-panic", stale.replace("print(self.id);","print(self.id); assert(self.id!=1);")
    links = """fn redirect(var link: usize, next: usize) { link = next; }
fn main(): i32 {
    var links: Array<usize> = [0,0,0];
    var i: usize = 0;
    while i<4 {
        if i<3 { redirect(links[0],1); }
        else { redirect(links[0],2); }
        i += 1;
    }
    let path = links[1];
    print(links[path]);
    return 0;
}
"""
    yield "temporary", links
    yield "links", (links.replace("link: usize, next: usize) { link = next; }",
                                  "link: Array<usize>, next: usize) { link.set(0,next); }")
                         .replace("redirect(links[0],","redirect(links,"))
    yield "loan", next(files["main.cl"] for name,files,_,_ in c9_cases.inputs() if name=="negative/loan")
    for fail in (False,True):
        yield ("panic" if fail else "grow"), ITEM+"""fn main(): i32 {
    var items: Array<Item> = [];
    var i: i32 = 0;
    while i<8 { items.push(Item.new(i)); i+=1; }
    items.reserve(64);
    items.set(2,Item.new(8));
    items[0] = Item.new(9);
    print(99);
    if """ + ("true" if fail else "false") + """ { assert(false); }
    return 0;
}
"""
    yield "partial", ITEM+"""class Pair {
    first: Item;
    second: Item;
    new() { self.first = Item.new(3); assert(false); self.second = Item.new(4); }
    drop() { print(8); }
}
fn main(): i32 {
    let outer = Item.new(7);
    var items: Array<Item> = [];
    items.push(Item.new(1));
    items.push(Item.new(2));
    let pair = Pair.new();
    return 0;
}
"""
    data = (lab.HERE/"clust/driver.cl").read_bytes()[:32]
    assert data[0]==109
    for cancel in (False,True):
        for delay in (0,8):
            finish = ("task.cancel();" if cancel else
                      "gate.edit(n => { n = 2; }); assert(task.join()==109);")
            code = """use core.time.yield_now;
class Guard { new() {} drop() { print(7); } }
fn observe(data: Array<u8>, gate: shared i32): async i32 {
    let guard = Guard.new();
    assert(data.at(0)==109);
    print(1);
    gate.edit(n => { n = 1; });
    while gate.read(n => n)==1 { yield_now(); }
    print(2);
    return data.at(0) as i32;
}
fn main(): async i32 {
    var data: Array<u8> = [BYTES];
    let gate = shared 0;
    let task = spawn(observe(data,gate));
    while gate.read(n => n)==0 { yield_now(); }
    DELAY
    FINISH
    data.set(0,3);
    print(data.at(0) as i32);
    return 0;
}
"""
            code = (code.replace("BYTES",",".join(map(str,data))).replace("DELAY","yield_now();"*delay)
                        .replace("FINISH",finish))
            if not cancel and delay==0:
                yield "borrow", code
            declaration = next(line for line in code.splitlines() if "var data:" in line)
            local = (code.replace("observe(data,gate)", "observe(gate)")
                         .replace("observe(data: Array<u8>, gate:", "observe(gate:")
                         .replace("    let guard", declaration+"\n    let guard"))
            yield ("cancel" if cancel else "join")+str(delay), local


def run(root):
    oracle = root/"oracle"
    subprocess.run(["rustc","--edition=2021","-O","-Coverflow-checks=yes",ORACLE,"-o",oracle],check=True)
    spec = dict(oracle=lab.sha(ORACLE), sources=dict(controls()), modes=["off","optimize"],
                faults=["partial","panic","stale-panic"],
                refusals=["loan","shared","temporary","borrow"], compiler=c.metadata())
    c.save(c.OUT/"ownership/plan.json",spec)
    records = {}
    for key,text in spec["sources"].items():
        src = root/(key+".cl")
        src.write_text(text)
        row = dict(modes={})
        if key not in ("loan","temporary"):
            ref = lab.run([oracle,key],timeout=10)
            assert ref.returncode==(101 if key in spec["faults"] else 0)
            row["rust"] = dict(stdout=ref.stdout.decode(),status=ref.returncode)
        for mode in spec["modes"]:
            expected = c7_compare.emit(lab.HOST,src,mode,"on",False)
            actual = c7_compare.emit(c.BINS[c.ON],src,mode,"on",False)
            assert (actual[0],actual[2])==(expected[0],expected[2]), (key,mode,actual[2],expected[2])
            identical = actual[1]==expected[1]
            if not identical:
                assert key in ("stale","stale-panic"),key
            result = dict(status=actual[0],error=actual[2].decode().replace(str(root),"$TMP"))
            row["modes"][mode] = result
            if actual[0]!=0:
                result["outcome"]="refusal" if key in spec["refusals"] else "unsupported"
                continue
            assert key not in spec["refusals"],key
            result["ir"] = lab.digest(actual[1])
            result["reference_ir"] = lab.digest(expected[1])
            result["ir_match"] = identical
            if not identical:
                import difflib
                result["diff"] = list(difflib.unified_diff(
                    expected[1].decode().splitlines(),actual[1].decode().splitlines(),
                    fromfile="R",tofile="C-on",n=1,lineterm=""))
            if mode=="optimize":
                rc,ir,plan = c7_compare.emit(c.BINS[c.ON],src,mode,"on",True)
                assert rc==0 and ir==actual[1]
                result["explain"]=plan.decode().replace(str(root),"$TMP").splitlines()
            exe = root/"clust-app"
            cmd = [c.BINS[c.ON],"build",src,"--release","--overflow-checks=on","-o",exe]
            build = lab.run(cmd,mode=mode)
            assert build.returncode==0,(key,build.stderr[:512])
            runs = []
            for _ in range(12 if key.startswith(("join","cancel")) else 1):
                proc = lab.run([exe],timeout=10)
                runs.append(dict(status=proc.returncode,stdout=proc.stdout.decode()))
                assert (b"Clust panic" in proc.stderr if key in spec["faults"] else not proc.stderr)
            if not identical:
                reference = root/"rust-built"
                other = lab.run([lab.HOST,*cmd[1:-1],reference],mode=mode)
                assert other.returncode==0, other.stderr
                comparison = lab.run([reference],timeout=10)
                assert (comparison.returncode,comparison.stdout,comparison.stderr)==(
                    proc.returncode,proc.stdout,proc.stderr),key
                result["reference_run"] = dict(status=comparison.returncode,stdout=comparison.stdout.decode())
            result.update(runs=runs,outcome="match" if all(r==row["rust"] for r in runs) else "mismatch")
        records[key]=row
        c.save(c.OUT/"ownership/observations.json",records)
        print(key, row.get("rust"), [(v["outcome"],v["error"][:105]) for v in row["modes"].values()], flush=True)
    assert c.metadata()==spec["compiler"]


if __name__=="__main__":
    with c.lock(wait=True), tempfile.TemporaryDirectory(dir=c.ROOT) as folder:
        run(Path(folder))
