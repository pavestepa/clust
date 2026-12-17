"""Instrument the rounded P8 IR without changing the compiler source or the frozen C8 tree."""
import csv
import os
from pathlib import Path
import subprocess

import c9_measure as c
import lab
import p7_measure as m
import p7_profile as p
import p8_build as b
import p8_measure as bench
import p8_round as r

ROOT = lab.OUT/"p9"
SRC = lab.HERE/"p9"
OUT = Path(os.environ.get("PURO_P9_DIR", m.BASE/"p9")).resolve()
IR = b.IR/"round.ll"
BASE = b.binary("round")
SITES = m.BASE/"p7/sites.csv"


def freeze():
    info = c.read(r.OUT/"plan.json")
    assert info["parent"] == lab.sha(b.OUT/"plan.json")
    assert info["build"]["ir"] == c.digest(IR)
    assert info["build"]["binary"] == lab.sha(BASE)
    assert bench.suite() == c.read(b.OUT/"plan.json")
    return info["build"]


def sites():
    with SITES.open(newline="") as src:
        return {int(row["site"]):row for row in csv.DictReader(src)}


def instrument(root, ir, ref):
    root.mkdir(exist_ok=True,parents=True)
    assert c.digest(ir)==ref["ir"]
    index = sites()
    assert set(index)==set(range(1,len(index)+1))
    by_block = {(int(x["function"]),int(x["block"])):i for i,x in index.items()}
    assert len(by_block)==len(index)
    pending = set(index)
    result = root/"profile.ll"
    extras = []
    with ir.open("rb") as src, result.open("wb") as out:
        for line in src:
            if line.startswith(b"define "):
                match = p.FN.fullmatch(line.split(b"@",1)[1].split(b"(",1)[0].decode())
                owner = int(match[1]) if match else None
                block = None
            elif line.startswith(b"b") and p.BLOCK.fullmatch(line):
                block = int(line[1:-2])
            elif b"call " in line and owner is not None and block is not None:
                site = by_block.get((owner,block))
                call = p.CALL.search(line)
                if site and call:
                    target = p.FN.fullmatch(call[1].decode())
                    if target and target[1]==index[site]["target"]:
                        pending.remove(site)
                        out.write(f"  call void @p9_enter(i32 {site})\n".encode())
                        out.write(line)
                        out.write(f"  call void @p9_leave(i32 {site})\n".encode())
                        continue
                    if call[1]==b"realloc":
                        assert b"%p8.block =" in line and index[site]["callee"].startswith("$core_vec.push$")
                        line = line.replace(b"@realloc(ptr null,",f"@p9_seed(i32 {site},".encode())
                        extras.append(site)
            out.write(line.replace(b"@realloc(",b"@p9_realloc(").replace(b"@free(",b"@p9_free("))
        out.write(b"\ndeclare void @p9_enter(i32)\ndeclare void @p9_leave(i32)\ndeclare ptr @p9_seed(i32, i64)\n")
    assert not pending and len(extras)==1,(pending,extras)
    core = [k for k,row in index.items() if row["file"].startswith("core.")]
    (root/"sites.h").write_text(f"#define SITES {len(index)}\nstatic const unsigned char core[SITES+1] = {{\n"
        +"".join(f"    [{k}]=1,\n" for k in core)+"};\n")
    print("Matched",len(index),"sites and guarded reservation",extras,flush=True)
    subprocess.run(["clang","-O3","-x","ir","-c",result,"-o",root/"profile.o"],check=True,timeout=900)
    result.unlink()
    c.save(root/"instrument.json",dict(input=ref,sites=lab.sha(SITES),object=lab.sha(root/"profile.o"),
                                    seed=extras[0],header=lab.sha(root/"sites.h")))


def link(root, ref):
    receipt = c.read(root/"instrument.json")
    assert receipt["input"]==ref and receipt["sites"]==lab.sha(SITES)
    assert receipt["object"]==lab.sha(root/"profile.o") and receipt["header"]==lab.sha(root/"sites.h")
    entries = [i for i,row in sites().items() if row["file"]=="driver.cl"]
    (root/"phases.h").write_text("static const unsigned char driver[SITES+1] = {\n"
        +"".join(f"    [{i}]=1,\n" for i in entries)+"};\n")
    subprocess.run(["clang","-O2","-std=c11","-Wall","-Wextra","-Werror","-I",root,
                    SRC/"peak.c",root/"profile.o",c.BOOT/"io.c","-o",root/"profile"],check=True)
    return dict(**receipt,counter=lab.sha(SRC/"peak.c"),profile=lab.sha(root/"profile"))


def trace(root,key,path,ref):
    env = dict(c.env("optimize"),PATH=str(c.BOOT/"no-external-tools"),PURO_P9_PEAK=str(ref["peak"]))
    args = [root/"profile",key.split("/")[-1],path,*b.FLAGS]
    folder = root/"traces"
    folder.mkdir(exist_ok=True)
    log = folder/(key.replace("/","-")+".log")
    with log.open("wb") as stream, (root/"output").open("wb") as out:
        subprocess.run(args,cwd=c.BOOT if key==bench.FULL else lab.REFERENCE,env=env,
                       stdout=out,stderr=stream,timeout=900,check=True)
    assert c.digest(root/"output")==ref["output"]
    (root/"output").unlink()
    return log
