"""Profile the frozen, single-threaded Clust driver at its original MIR call sites."""
from collections import defaultdict
import re
import subprocess

import c9_measure as c
import lab
import p7_map
import p7_sites

ROOT = p7_map.ROOT
PROBE = lab.HERE/"p7_probe.c"
DRIVER = ROOT/"profile"
IR = c.BOOT/c.ON/"driver.ll"
CALL = re.compile(rb"\bcall [^@]*@([a-zA-Z0-9._]+)\(")
BLOCK = re.compile(rb"b(\d+):\n")
FN = re.compile(r"clust\.f(\d+)(?:\.[\w.]+)?$")


def scan(path):
    """Read the pre-optimization call graph including Clust's native helpers."""
    calls = defaultdict(set)
    own = set()
    for line in path.open("rb"):
        if line.startswith(b"define "):
            name = line.split(b"@",1)[1].split(b"(",1)[0].decode()
            block = None
        elif line.startswith(b"b") and BLOCK.fullmatch(line):
            block = int(line[1:-2])
        elif b"call " in line:
            m = CALL.search(line)
            if not m:
                assert b"call " not in line.lstrip().split(b";",1)[0] or line.startswith(b"@"), line[:180]
                continue
            target = m[1].decode()
            assert target not in ("malloc","calloc")
            if target == "realloc":
                # These 93 sites belong to native helpers, not source bodies.
                assert block is None
                own.add(name)
            calls[name].add(target)
    reachable = own.copy()
    while True:
        before = len(reachable)
        reachable.update(k for k,v in calls.items() if not v.isdisjoint(reachable))
        if before == len(reachable):
            return reachable, own


def rewrite(path, dest):
    reachable, own = scan(path)
    sites = {}
    with path.open("rb") as src, dest.open("wb") as out:
        for line in src:
            if line.startswith(b"define "):
                name = line.split(b"@",1)[1].split(b"(",1)[0].decode()
                block = None
            elif line.startswith(b"b") and BLOCK.fullmatch(line):
                block = int(line[1:-2])
            elif b"call " in line and block is not None:
                m = CALL.search(line)
                if m and m[1].decode() in reachable:
                    target = m[1].decode()
                    source = FN.fullmatch(name)
                    assert source and FN.fullmatch(target), (name, block, target)
                    site = len(sites)+1
                    sites[str(site)] = [int(source[1]), block, target]
                    out.write(f"  call void @p7_enter(i32 {site})\n".encode())
                    out.write(line)
                    out.write(f"  call void @p7_leave(i32 {site})\n".encode())
                    continue
            out.write(line.replace(b"@realloc(",b"@p7_realloc(").replace(b"@free(",b"@p7_free("))
        out.write(b"\ndeclare void @p7_enter(i32)\ndeclare void @p7_leave(i32)\n")
    return dict(sites=sites, helpers=sorted(own), reachable=len(reachable))


def compile_ir():
    ROOT.mkdir(exist_ok=True, parents=True)
    boot = p7_map.freeze()
    path = ROOT/"instrumented.ll"
    nodes = rewrite(IR,path)
    nodes["ir"] = boot["stages"][c.ON]["ir"]
    print(len(nodes["sites"]), "MIR call sites", len(nodes["helpers"]), "allocation helpers", flush=True)
    c.save(ROOT/"sites.json",nodes)
    subprocess.run(["clang","-O3","-x","ir","-c",path,"-o",ROOT/"profile.o"], check=True, timeout=600)
    path.unlink()


def link():
    mapping = p7_sites.resolve()
    count = len(mapping)
    subprocess.run(["clang","-std=c11","-O2","-Wall","-Wextra","-Werror",f"-DSITES={count}",
                    "-I",ROOT,PROBE,"-c","-o",ROOT/"counter.o"],check=True)
    subprocess.run(["clang","-O2",c.BOOT/"io.c",ROOT/"counter.o",ROOT/"profile.o","-o",DRIVER],check=True)
    return mapping


if __name__ == "__main__":
    compile_ir()
    link()
