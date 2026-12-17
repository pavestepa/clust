"""Untimed C9 allocation diagnostics. No production binaries are modified."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

import lab
import c9_measure as c

OUT=c.ROOT/"alloc"
PROBE=lab.ROOT/"performance/logquery/probe.c"
RUST=lab.HERE/"oracle/allocations.rs"


def build_rust():
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        root=Path(tmp)
        for file in ("Cargo.toml","Cargo.lock"):
            shutil.copyfile(lab.ROOT/file,root/file)
        for folder in ("compiler","stdlib","cli","runtime","lsp"):
            shutil.copytree(lab.ROOT/folder,root/folder,ignore=shutil.ignore_patterns("vscode","target"))
        main=root/"cli/src/main.rs"
        probe=root/"liballocations.rlib"
        subprocess.run(["rustc","--crate-type=rlib","--edition=2021","-O",RUST,"-o",probe],check=True)
        header="fn main() -> ExitCode {"
        src=main.read_text()
        assert src.count(header)==1
        main.write_text(src.replace(header,header+"\n    let _report = allocations::Report;"))
        dest=OUT/"cargo"
        subprocess.run(["cargo","rustc","--offline","--locked","--release","-j","4","-p","clust",
                        "--bin","clust","--","--extern","allocations="+str(probe)],
                       cwd=root,env=dict(os.environ,CARGO_TARGET_DIR=str(dest)),timeout=600,check=True)
    return dest/"release/clust"


def build_clust(label):
    src=c.BOOT/label/"driver.ll"
    rewritten=OUT/"instrumented.ll"
    with src.open("rb") as source,rewritten.open("wb") as target:
        for line in source:
            assert b"@calloc(" not in line and b"@malloc(" not in line
            target.write(line.replace(b"@realloc(",b"@probe_realloc(").replace(b"@free(",b"@probe_free("))
    exe=OUT/label
    obj=OUT/(label+".o")
    subprocess.run(["clang","-O3","-x","ir","-c",rewritten,"-o",obj],timeout=600,check=True)
    subprocess.run(["clang","-O2",c.BOOT/"io.c",PROBE,obj,"-o",exe],check=True)
    rewritten.unlink()
    return exe


def requests():
    for suite in ("focus","scale"):
        for record in c.read(c.OUT/suite/"plan.json")["tasks"]:
            if (record["name"] in ("database","graph","todo-http","todo-pg","compiler/cursor_test",
                                   "router/renamed","router/reordered","invoice/clean","branches/8",
                                   "chain/256","literal/4096","generic/64") and record["expected"]==0):
                yield record


def main():
    OUT.mkdir(exist_ok=True,parents=True)
    result=dict(metadata=c.metadata(),probe=lab.sha(PROBE),allocator=lab.sha(RUST),observations={})
    tasks=list(requests())
    for name in (c.R,c.ON,c.OFF):
        print("profiling",name,flush=True)
        binary=build_rust() if name==c.R else build_clust(name)
        records={}
        for spec in tasks:
            c.verify_source(spec)
            args=[spec["command"],spec["path"],"--release","--overflow-checks=on"]
            expected=lab.run([c.BINS[name],*args])
            measured=lab.run([binary,*args])
            assert (expected.returncode,expected.stdout)==(measured.returncode,measured.stdout)
            assert expected.returncode==0 and not expected.stderr
            count,total,peak,final=map(int,measured.stderr.split())
            assert count and total>=peak>=final
            key=spec["name"]+"/"+spec["command"]
            records[key]=dict(count=count,requested=total,peak=peak,final=final,output=lab.digest(expected.stdout))
        result["observations"][name]=dict(binary=lab.sha(binary),cases=records)
        c.save(c.OUT/"allocations.json",result)
        print(name,len(records),records["todo-pg/check"],flush=True)
    assert c.metadata()==result["metadata"]


if __name__=="__main__":
    with c.lock(wait=True):
        main()
