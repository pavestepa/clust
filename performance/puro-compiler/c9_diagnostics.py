"""Diagnostic phase markers in a separate compiler build. Exclude from paired timings."""
from pathlib import Path
import shutil
import subprocess
import tempfile

import lab
import c9_measure as c
import c7_compare

# Each fragment uniquely identifies a boundary in the frozen sources.
MARKS = [
    ("driver", "start", "var package = Package.new();"),
    ("driver", "modules", "rewrite(table, package, result, errors);"),
    ("driver", "preparation", "crate.entries.collect(lowered,queue.types,entries,errors);"),
    ("driver", "bodies", "if errors.len()==0 { crate.bodies.check(lowered,entries,queue,functions,errors); }"),
    ("driver", "feedback", "if writing { crate.suspension.exports(functions,symbols); }"),
    ("validation", "lower", "            graphs.push(graph);\n            i += 1;\n        }"),
    ("validation", "returns", "if issues.len()==0 { crate.returns.check_storage(graphs,summaries,issues); }"),
    ("validation", "writes", "if issues.len()==0 { crate.returns.infer_writes(graphs,types,summaries,writes,issues,true,remaining); }"),
    ("validation", "construction", "crate.construction_state.validate(functions,graphs,summaries,writes,types,items,errors);"),
    ("validation", "moves", "crate.structure.moves(graphs[i],types,items,errors);\n        if errors.len()!=0 { return; }\n        i += 1;\n    }"),
    ("validation", "conflicts", "while i<graphs.len() { conflicts(graphs[i],summaries,writes,types,items,i,evidence,errors); i += 1; }"),
    ("validation", "initialization", "let callers = edges.reverse();"),
    ("validation", "suspension", "crate.suspension.check(functions,graphs,summaries,effects,types,items,evidence,errors);"),
    ("validation", "exits", "self.complete = errors.len()==0;"),
    ("driver", "emission", "checked.emit(output,functions,queue.types,lowered,symbols,package.sources);"),
    ("driver", "finish", "let data = bytes(output.finish());"),
]
CLOCK = """
#include <stdio.h>
#include <time.h>
#include <stdint.h>
static uint64_t stamps[32];
void c9tick(int32_t i) {
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    stamps[i] = time.tv_sec * 1000000000ULL + time.tv_nsec;
}
__attribute__((destructor)) static void report(void) {
    for (int i=0; i<32 && stamps[i]; ++i) fprintf(stderr, "%llu\\n", (unsigned long long)stamps[i]);
}
"""


def mark(root):
    shutil.copytree(c.BOOT/"clust", root/"clust")
    (root/"clust/marker.cl").write_text('extern "C" fn c9tick(i: i32);\n'
                                       'pub fn stamp(i: i32) { unsafe* { c9tick(i); } }\n')
    entry = root/"clust/driver.cl"
    entry.write_text("mod marker;\n" + entry.read_text())
    for i, (module, _, anchor) in enumerate(MARKS):
        path = root/"clust"/(module+".cl")
        text = path.read_text()
        assert text.count(anchor)==1, (module, anchor)
        path.write_text(text.replace(anchor, anchor+f"\n    crate.marker.stamp({i});"))
    (root/"clock.c").write_text(CLOCK)
    return entry


def diagnose(root):
    entry = mark(root)
    ir = root/"instrumented.ll"
    exe = root/"probe"
    result = dict(metadata=c.metadata(), cases={}, unit="ns")
    print("compiling diagnostic driver", flush=True)
    with ir.open("wb") as stream:
        subprocess.run([c.BINS[c.ON],"emit-llvm",entry,"--release","--overflow-checks=on"],
                       cwd=root, env=c.env("optimize"), stdout=stream, timeout=1200, check=True)
    result["instrumented_ir"] = c.digest(ir)
    subprocess.run(["clang","-O3","-c",ir,"-o",root/"probe.o"], timeout=900, check=True)
    subprocess.run(["clang","-O2",root/"probe.o",root/"clock.c",c.BOOT/"io.c","-o",exe],check=True)
    result["instrumented_driver"] = lab.sha(exe)
    for suite in ("focus","scale"):
        for spec in c.read(c.OUT/suite/"plan.json")["tasks"]:
            if spec["name"] not in ("todo-pg","todo-http","router/renamed","router/reordered",
                                    "graph","generic/64","database","compiler/cursor_test","branches/8"):
                continue
            if spec["command"]!="emit-llvm":
                continue
            c.verify_source(spec)
            args = ["emit-llvm", spec["path"], "--release", "--overflow-checks=on"]
            rust = subprocess.run([lab.HOST,*args], cwd=lab.REFERENCE, capture_output=True,
                                  env=dict(c.env("optimize"), CLUST_COMPILER_TIMINGS="1"),check=True)
            native = c7_compare.emit(c.BINS[c.ON], spec["path"], "optimize", "on", True)
            assert native[0]==0 and native[1]==rust.stdout
            row = dict(rust=rust.stderr.decode().splitlines(), explained=lab.digest(native[2]),
                       decisions=len(native[2].splitlines()), output=lab.digest(rust.stdout), phases=[])
            for _ in range(4):
                probe = lab.run([exe,*args])
                assert probe.returncode==0 and probe.stdout==rust.stdout, probe.stderr[:300]
                stamps = list(map(int,probe.stderr.split()))
                assert len(stamps)==len(MARKS) and stamps==sorted(stamps)
                row["phases"].append({m[1]:stamps[i]-stamps[i-1] for i,m in enumerate(MARKS) if i})
            result["cases"][spec["name"]] = row
            print(spec["name"], sorted(row["phases"][-1].items(),key=lambda x:-x[1])[:4],flush=True)
    assert c.metadata()==result["metadata"]
    c.save(c.OUT/"diagnostics.json",result)


if __name__=="__main__":
    with c.lock(wait=True), tempfile.TemporaryDirectory(dir=c.ROOT) as folder:
        diagnose(Path(folder))
