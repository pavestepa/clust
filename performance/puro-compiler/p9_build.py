"""Build the lifetime experiment in a disposable copy of the P8 host."""
import os
import shutil
import subprocess
import tempfile
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor

import lab
import p8_check
from p9_profile import b, c, r, ROOT, SRC, OUT, IR, freeze

HOST = ROOT/"cargo/release/clust"
MODULE = ROOT/"regions.ll"
EXE = ROOT/"driver"
PROBE = ROOT/"probe"


def prepare(root):
    b.prepare(root)
    src = root/"compiler/core/src"
    shutil.copyfile(SRC/"regions.rs", src/"llvm/p9.rs")
    with (src/"mir.rs").open("a") as out:
        out.write("\npub(crate) use borrow_check::check as p9_loans;\n")
    file = src/"llvm.rs"
    text = file.read_text()
    for before, after in (
        ("mod p8;", "mod p8;\nmod p9;"),
        ("        let mut b = Body {\n            constructed: constructed.clone(),", """
        let release = if mode == "both" && region.is_none() && variant.is_none()
            && !resumable && weak_targets.is_empty() && !effects[id] && scratch == 0
            && constructed.is_empty() && moved.is_empty() && p8 == Default::default() {
            p9::select(program, id, &owners)
        } else {
            Default::default()
        };
        let mut b = Body {
            constructed: constructed.clone(),"""),
        ("                    b.end_storage(locals, *next, p8.spare.map(|(_, owner)| owner))?;", """
                    if let Some(extra) = release.get(&n) {
                        let mut shortened = locals.clone();
                        shortened.extend(extra);
                        b.end_storage(&shortened, *next, None)?;
                    } else {
                        b.end_storage(locals, *next, p8.spare.map(|(_, owner)| owner))?;
                    }""")):
        assert text.count(before)==1, before
        text = text.replace(before,after)
    file.write_text(text)


def host():
    ROOT.mkdir(exist_ok=True,parents=True)
    with tempfile.TemporaryDirectory(dir=ROOT) as folder:
        root=Path(folder)
        prepare(root)
        subprocess.run(["cargo","build","--offline","--locked","--release","-j","4","-p","clust"],
                       cwd=root,env=dict(os.environ,CARGO_TARGET_DIR=str(ROOT/"cargo")),check=True)


def emit():
    env=dict(c.env("optimize"),PATH=str(c.BOOT/"no-external-tools"),PURO_P8_REPORT="1",PURO_P8="both")
    env.pop("PURO_P8_MATRIX",None)
    raw=ROOT/"unrounded.ll"
    with raw.open("wb") as stream,(ROOT/"plans.log").open("wb") as log:
        subprocess.run([HOST,"emit-llvm",b.SOURCE,*b.FLAGS],cwd=c.BOOT,env=env,stdout=stream,
                       stderr=log,check=True,timeout=1200)
    source=raw.read_bytes()
    assert source.count(r.OLD)==1 and b"@llvm.ctlz.i64" not in source
    MODULE.write_bytes(r.DECL+source.replace(r.OLD,r.ROUND))
    raw.unlink()


def verify_ir():
    lines=(ROOT/"plans.log").read_text().splitlines()
    assert [s for s in lines if s.startswith("P8 ")]==[
        s for s in (b.IR/"plans.log").read_text().splitlines() if s.startswith("P8 both ")]
    plans=[s for s in lines if not s.startswith("P8 ")]
    assert all(s.startswith(("P9 release ", "P9 refused ")) for s in plans),plans[:5]
    ids={int(s.split()[2][1:]) for s in plans if s.startswith("P9 release ")}
    envelope,base=p8_check.partition(IR)
    header,candidate=p8_check.partition(MODULE)
    assert envelope==header and base.keys()==candidate.keys()
    assert ids and {i for i in base if base[i]!=candidate[i]}==ids,plans[:5]
    return dict(envelope=header,functions=len(base),plans=plans,changes={
        str(i):dict(original=base[i],candidate=candidate[i]) for i in sorted(ids)})


def compile_one(probe):
    path=MODULE
    exe=PROBE if probe else EXE
    if probe:
        path=ROOT/"probe.ll"
        with MODULE.open("rb") as src,path.open("wb") as out:
            for line in src:
                assert b"@calloc(" not in line and b"@malloc(" not in line
                out.write(line.replace(b"@realloc(",b"@probe_realloc(").replace(b"@free(",b"@probe_free("))
    obj=exe.with_suffix(".o")
    with path.open("rb") as stream:
        subprocess.run(["clang","-x","ir","-O3","-c","-","-o",obj],stdin=stream,check=True,timeout=900)
    extra=[b.alloc.PROBE] if probe else []
    subprocess.run(["clang","-O2",c.BOOT/"io.c",*extra,obj,"-o",exe],check=True)
    if probe:
        path.unlink()
    print("assembled",exe,flush=True)


def receipt():
    return dict(input=freeze(),host=lab.sha(HOST),planner=lab.sha(SRC/"regions.rs"),
                recipe=lab.sha(Path(__file__)),ir=c.digest(MODULE),ir_bytes=MODULE.stat().st_size,
                binary=lab.sha(EXE),bytes=EXE.stat().st_size,probe=lab.sha(PROBE),
                object=lab.sha(EXE.with_suffix(".o")),verification=verify_ir())


def build():
    parent=freeze()
    host()
    emit()
    print(verify_ir()["plans"],flush=True)
    with ThreadPoolExecutor(max_workers=2) as pool:
        list(pool.map(compile_one,(False,True)))
    data=receipt()
    assert data["input"]==parent
    c.save(OUT/"build.json",data)


if __name__=="__main__":
    with c.lock():
        build()
