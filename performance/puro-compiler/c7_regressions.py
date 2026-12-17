"""Regression cases for local folds and writes through a mutable packed row."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import tempfile

import c7_compare
import lab


def examples():
    # Keep these loops in sync with cli/tests/commands/puro_regions.rs.
    local = """fn process(n: usize): u32 {
    var samples: Array<u32> = [];
    var i: usize = 0;
    while i<n {
        if i%3==1 { samples.push((i as u32)*19); }
        i+=1;
    }
    var total: u32 = 17;
    var j: usize = 0;
    while j<samples.len() { total+=samples.at(j); j+=1; }
    return total;
}
fn main(): i32 {
    var n: usize = 0;
    while n<99 { println(process(n)); n+=1; }
    return 0;
}
"""
    for name, body in (
        ("fold", local),
        ("index", local.replace("return total;", "return total+(j as u32);")),
        ("effect", local.replace("j+=1;", "print(2); j+=1;")),
        ("stride", local.replace("j+=1;", "j+=2;")),
    ):
        result = bytearray()
        for n in range(99):
            values = [i*19 for i in range(1, n, 3)]
            total = 17 + sum(values[::2] if name == "stride" else values)
            if name == "index":
                total += len(values)
            if name == "effect":
                result.extend(b"2" * len(values))
            result.extend(f"{total}\n".encode())
        yield name, body, 0, bytes(result)

    ring = """class Data {
    pub cost: u64;
    pub tag: u64;
    new(c: u64) { cost=c; tag=c+3; }
}
class Node {
    pub next: usize;
    pub data: Data;
    pub parent: usize;
    new(i: usize,c: u64) { next=i; data=Data.new(c); parent=0; }
    pub link(self): usize { return next; }
}
fn weight(n: Node): u64 { return n.data.cost+2; }
fn relay(n: Node,k: usize): u64 {
    if k==0 { return weight(n); }
    return relay(n,k-1);
}
fn update(var n: Node) { n.data.cost+=1; }
fn edit(var n: Node) { update(n); }
fn main(): i32 {
    var nodes: Array<Node> = [];
    var i: usize = 0;
    while i<10 { nodes.push(Node.new((i+1)%10,i as u64)); i+=1; }
    var first=nodes.at_mut(1);
    edit(first);
    var total: u64 = 0;
    var j: usize = 0;
    i=0;
    while i<20 { let n=nodes.at(j); total+=relay(n,2); j=n.link(); i+=1; }
    println(total);
    return 0;
}
"""
    yield "helper", ring, 0, b"132\n"
    yield "direct", ring.replace("edit(first);", "first.data.cost+=1;"), 0, b"132\n"
    yield "fault", ring.replace("cost+=1;", "cost+=1; assert(false);"), 101, b""
    yield "two", ring.replace("edit(first);", "edit(first); edit(first);"), 0, b"134\n"
    yield "read", ring.replace("var first=nodes.at_mut(1);", "").replace("edit(first);", ""), 0, b"130\n"


def compare(drivers):
    def check(case):
        name, text, status, stdout = case
        records = {}
        with tempfile.TemporaryDirectory(dir=lab.OUT) as directory:
            path = Path(directory) / (name + ".cl")
            path.write_text(text)
            for flag in ("on", "off"):
                command = ["run", path, "--release", "--overflow-checks=" + flag]
                expected = c7_compare.emit(lab.HOST, path, "optimize", flag, True)
                code, ir, log = expected
                assert not code and ir and b"fallback" not in log, (name, log[-500:])
                streaming = b"streaming reduction" in log
                scatter = b"write back field mask 0x2" in log
                assert streaming == (name == "fold" and flag == "off"), (name, flag)
                assert scatter == (name in {"helper", "direct", "fault"}), (name, flag)
                control = lab.run([lab.HOST, *command])
                assert (control.returncode, control.stdout) == (status, stdout), (name, flag)
                assert (b"Clust panic" in control.stderr) if status == 101 else not control.stderr
                for driver in drivers:
                    assert c7_compare.emit(driver, path, "optimize", flag, True) == expected, (
                        name, driver, flag)
                    run = lab.run([driver, *command])
                    assert (run.returncode, run.stdout, run.stderr) == (
                        status, stdout, control.stderr), (name, driver, flag)
                records[name + "-" + flag] = dict(source=lab.sha(path), status=status,
                    stdout=lab.digest(stdout), ir=lab.digest(ir), explanation=lab.digest(log),
                    streaming=streaming, scatter=scatter)
        return records

    results = {}
    with ThreadPoolExecutor(max_workers=4) as pool:
        for records in pool.map(check, examples()):
            results.update(records)
    return results
