"""P10 lab. Keep the port and production compiler frozen at the P8 control."""
from pathlib import Path
import os
import re
import subprocess

import lab
import p7_map
import p8_check
import p9_profile as p
from p9_profile import IR, BASE, SITES, b, bench, c, m, r

ROOT = lab.OUT/"p10"
SRC = lab.HERE/"p10"
OUT = Path(os.environ.get("PURO_P10_DIR",m.BASE/"p10")).resolve()
V = "{ ptr, i64, i64 }"
S = "{ ptr, i64 }"
TYPES = {name:"%class."+name.encode().hex() for name in
         ("m126::Span","m38::Builder","m38::Block","m38::Lifetime","m38::LoopState","m43::Node")}
SPAN,GRAPH,BLOCK,LIFETIME,LOOP,NODE = TYPES.values()
LAYOUTS = {
    SPAN: ["i64"]*3,
    GRAPH: ["i64","i8",S,"i64"]+[V]*7+["i64"]*3+[V,V,"i64"],
    BLOCK: ["i8",SPAN,"i64","i64",V,NODE,V,"i8","i64",S,"i64"],
    LIFETIME: [V,"i64"],
    LOOP: ["i64"]*4,
    NODE: ["i8","i8",SPAN]+["i64"]*4+["i128",S,S,V,"i64"],
}


def frozen():
    p7_map.freeze()
    ref=p.freeze()
    assert lab.sha(BASE.with_suffix(".o"))==ref["object"]
    assert lab.sha(b.ROOT/"round/probe")==ref["probe"]
    assert lab.sha(SITES)=="1b3d2f99821a12efe1a0450315a7299188ca9b308e8e0d46ae9b60b18d6d5bc4"
    return ref


def validate_layout(ir):
    for name,fields in LAYOUTS.items():
        line=(name+" = type { "+", ".join(fields)+" }\n").encode()
        assert ir.count(line)==1,name


def call_sites():
    calls=[x for x in p.sites().values() if x["file"]=="ir_emit.cl" and x["name"].endswith("::emit")
           and x["callee"].endswith("::generate")]
    calls.sort(key=lambda x:int(x["line"]))
    assert len(calls)==2 and "functions,graphs," in calls[0]["expression"]
    assert "functions,physical," in calls[1]["expression"]
    assert len({(x["function"],x["target"]) for x in calls})==1
    return calls


def hook(ir):
    validate_layout(ir)
    calls=call_sites()
    start=ir.index(("define internal i8 @clust.f"+calls[0]["function"]+"(").encode())
    stop=ir.index(b"\n}",start)
    body=ir[start:stop]
    assert body.startswith(b"define internal i8 @clust.f376(ptr noalias %fault, ptr %a0, ptr %a2, ptr %a4,")
    for pos,row in enumerate(calls):
        pc=body.index(("\nb"+row["block"]+":\n").encode())
        match=re.search(rb"^  %t\d+ = call i8 @clust\.f"+row["target"].encode()+
                        rb"\(ptr %fault, ptr %t\d+, i64 %t\d+, ptr %t\d+, ptr (%t\d+),",body[pc:],re.M)
        assert match and not re.search(rb"^\w+:",body[pc+2+len(row["block"]):pc+match.start()],re.M)
        at=pc+match.start()
        call=b"  call void @p10_scan(ptr %a4, ptr "+match[1]+b", i32 "+str(pos).encode()+b")\n"
        body=body[:at]+call+body[at:]
    assert b"@p10_scan(" not in ir
    return ir[:start]+body+ir[stop:]+b"\ndeclare void @p10_scan(ptr, ptr, i32)\n"


def assemble(ir,obj):
    with ir.open("rb") as stream:
        subprocess.run(["clang","-x","ir","-O3","-c","-","-o",obj],stdin=stream,check=True,timeout=900)


def link(obj,exe,*sources):
    subprocess.run(["clang","-O2","-std=c11","-Wall","-Wextra","-Werror",
                    c.BOOT/"io.c",*sources,obj,"-o",exe],check=True,timeout=120)


def scan_object():
    ROOT.mkdir(exist_ok=True,parents=True)
    ref=frozen()
    path=ROOT/"scan.ll"
    path.write_bytes(hook(IR.read_bytes()))
    print("Validated graph layouts and both emission call sites",flush=True)
    assemble(path,ROOT/"scan.o")
    c.save(ROOT/"scan.json",dict(parent=ref,sites=lab.sha(SITES),ir=c.digest(path),
                                 object=lab.sha(ROOT/"scan.o")))
    path.unlink()


if __name__=="__main__":
    with c.lock():
        scan_object()
