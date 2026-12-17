"""Build the experimental post-ABI plans in an isolated copy of the matched host."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

import lab
import c9_measure as c
import c9_allocations as alloc
import p7_map
import p7_measure as m

SRC = lab.HERE/"p8"
ROOT = lab.OUT/"p8"
IR = ROOT/"ir"
HOST = ROOT/"cargo/release/clust"
OUT = Path(os.environ.get("PURO_P8_STATIC_DIR", m.BASE/"p8")).resolve()
MODES = ("base", "bulk", "reuse", "reserve", "both")
FLAGS = ["--release", "--overflow-checks=on"]
SOURCE = c.BOOT/"clust/driver.cl"


def inputs():
    return {f:lab.sha(SRC/f) for f in ("plan.rs","emit.rs","host.patch")}


def prepare(root):
    for name in ("Cargo.toml","Cargo.lock"):
        shutil.copyfile(lab.ROOT/name,root/name)
    for folder in ("compiler","cli","stdlib","runtime","lsp"):
        shutil.copytree(lab.ROOT/folder,root/folder,ignore=shutil.ignore_patterns("vscode","target"))
    subprocess.run(["git","apply","--directory="+str(root.relative_to(lab.ROOT)),SRC/"host.patch"],
                   cwd=lab.ROOT,check=True)
    for src,path in (("plan.rs","puro/regions/p8.rs"),("emit.rs","llvm/p8.rs")):
        shutil.copyfile(SRC/src,root/"compiler/core/src"/path)


def host():
    ROOT.mkdir(exist_ok=True,parents=True)
    with tempfile.TemporaryDirectory(dir=ROOT) as folder:
        root=Path(folder)
        prepare(root)
        subprocess.run(["cargo","build","--offline","--locked","--release","-j","4","-p","clust"],
                       cwd=root,env=dict(os.environ,CARGO_TARGET_DIR=str(ROOT/"cargo")),check=True)


def matrix():
    IR.mkdir(exist_ok=True,parents=True)
    env=dict(c.env("optimize"),PATH=str(c.BOOT/"no-external-tools"),PURO_P8_REPORT="1",PURO_P8_MATRIX=str(IR))
    env.pop("PURO_P8",None)
    with (IR/"base.ll").open("wb") as stream,(IR/"plans.log").open("wb") as log:
        subprocess.run([HOST,"emit-llvm",SOURCE,*FLAGS],cwd=c.BOOT,env=env,stdout=stream,
                       stderr=log,check=True,timeout=1200)


def binary(mode):
    return c.BINS[c.ON] if mode=="base" else ROOT/mode/"driver"


def assemble(mode):
    directory=ROOT/mode
    directory.mkdir(exist_ok=True)
    ir=IR/(mode+".ll")
    assert ir.is_file()
    if mode!="base":
        with ir.open("rb") as stream:
            subprocess.run(["clang","-x","ir","-O3","-c","-","-o","driver.o"],
                           stdin=stream,cwd=directory,check=True,timeout=900)
        subprocess.run(["clang","-O2","-Wall","-Wextra","-Werror",c.BOOT/"io.c","driver.o","-o","driver"],
                       cwd=directory,check=True,timeout=300)
    obj=binary(mode).with_suffix(".o")
    print("assembled",mode,flush=True)
    return dict(binary=lab.sha(binary(mode)),object=lab.sha(obj),ir=c.digest(ir),
                ir_bytes=ir.stat().st_size,bytes=binary(mode).stat().st_size)


def probe(mode):
    # Match the C9 allocation probe before LLVM optimization. Keep these
    # objects and executables separate from the timed compiler variants.
    folder=ROOT/mode
    src=IR/(mode+".ll")
    path=folder/"probe.ll"
    with src.open("rb") as source,path.open("wb") as out:
        for line in source:
            assert b"@calloc(" not in line and b"@malloc(" not in line
            out.write(line.replace(b"@realloc(",b"@probe_realloc(").replace(b"@free(",b"@probe_free("))
    subprocess.run(["clang","-O3","-x","ir","-c","probe.ll","-o","probe.o"],cwd=folder,check=True)
    subprocess.run(["clang","-O2",c.BOOT/"io.c",alloc.PROBE,"probe.o","-o","probe"],cwd=folder,check=True)
    path.unlink()
    print("built probe",mode,flush=True)
    return lab.sha(folder/"probe")


def build():
    boot=p7_map.freeze()
    assert c.digest(IR/"base.ll")==boot["stages"][c.ON]["ir"]
    lines=(IR/"plans.log").read_text().splitlines()
    assert lines and all(line.startswith("P8 ") for line in lines),lines[:6]
    print(*lines,sep="\n",flush=True)
    with ThreadPoolExecutor(max_workers=2) as pool:
        variants=dict(zip(MODES,pool.map(assemble,MODES)))
        assert len({v["ir"] for v in variants.values()})==len(MODES)
        probes=dict(zip(MODES[1:],pool.map(probe,MODES[1:])))
    assert p7_map.freeze()==boot
    c.save(OUT/"build.json",dict(host=lab.sha(HOST),inputs=inputs(),c8=lab.sha(c.BOOT/"build.json"),
        compiler=boot["tools"],flags=FLAGS,variants=variants,plans=lines,probes=probes,probe=lab.sha(alloc.PROBE)))


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--assemble",action="store_true",help="Use the already emitted module matrix")
    args=parser.parse_args()
    with c.lock():
        if not args.assemble:
            p7_map.freeze()
            host()
            matrix()
        build()
