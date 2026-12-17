"""Map LLVM call sites to the exact post-ABI MIR, source spans and cycles."""
from bisect import bisect_right
from pathlib import Path

import c9_measure as c
import lab
import p7_map

ROOT = p7_map.ROOT


def cyclic_blocks(edges):
    """Mark nontrivial strongly connected components and self edges."""
    reverse = [[] for _ in edges]
    for i, targets in enumerate(edges):
        for j in targets:
            reverse[j].append(i)
    order = []
    seen = set()
    for i in range(len(edges)):
        stack = [i]
        while stack:
            x = stack.pop()
            if x < 0:
                order.append(~x)
            elif x not in seen:
                seen.add(x)
                stack.append(~x)
                stack.extend(edges[x])
    cyclic = set()
    for i in reversed(order):
        if i not in seen:
            continue
        group = set()
        stack = [i]
        while stack:
            x = stack.pop()
            if x in seen:
                seen.remove(x)
                group.add(x)
                stack.extend(reverse[x])
        if len(group) > 1 or i in edges[i]:
            cyclic.update(group)
    return cyclic


def resolve():
    meta = c.read(ROOT/"mapping.json")
    info = c.read(ROOT/"sites.json")
    assert meta["map"] == c.digest(ROOT/"mir.tsv")
    assert meta["exporter"] == lab.sha(p7_map.TRACE)
    assert meta["ir"] == info["ir"] == c.digest(c.BOOT/c.ON/"driver.ll")
    assert meta["c8"] == lab.sha(c.BOOT/"build.json")
    sites = {(f,b):(int(i),int(t.split(".")[1][1:])) for i,(f,b,t) in info["sites"].items()}
    assert len(sites) == len(info["sites"])
    files, names, records = {}, {}, {}
    sources, starts = {}, {}
    library = []
    blocks, pending = [], []
    def finish():
        if pending:
            cycles = cyclic_blocks(blocks)
            for rec in pending:
                rec["in_cycle"] = int(rec["block"] in cycles)
    with (ROOT/"mir.tsv").open() as stream:
        for line in stream:
            kind, key, *rest = line.rstrip("\n").split("\t")
            key = int(key)
            if kind == "S":
                name, = rest
                if name.startswith("core."):
                    files[key] = name
                    path = lab.ROOT/"stdlib"/(name[5:]+".cl")
                else:
                    path = Path(name)
                    assert path.parent == c.BOOT/"clust"
                    files[key] = path.name
                if path.exists():
                    data = path.read_bytes()
                    sources[key] = data
                    starts[key] = [0]+[j+1 for j,ch in enumerate(data) if ch==10]
            elif kind == "F":
                finish()
                names[key] = rest[0]
                blocks, pending = [], []
            else:
                assert kind == "B"
                index, source, start, end, target, successors = rest
                index, source, start, end = map(int,(index,source,start,end))
                assert index == len(blocks)
                blocks.append([int(x) for x in successors.split(",") if x])
                if (key,index) not in sites:
                    continue
                site, callee = sites.pop((key,index))
                assert target == str(callee), (key,index,callee,target)
                if files[source].startswith("core."):
                    library.append(site)
                data = sources[source]
                assert 0 <= start <= end <= len(data)
                row = bisect_right(starts[source],start)
                column = len(data[starts[source][row-1]:start].decode())+1
                expr = " ".join(data[start:end].decode().split())
                record = dict(site=site, function=key, block=index, name=names[key], target=callee,
                              file=files[source], line=row, column=column, start=start, end=end,
                              expression=expr[:144])
                records[site] = record
                pending.append(record)
    finish()
    assert not sites
    for rec in records.values():
        rec["callee"] = names[rec["target"]]
    header = "static const unsigned char core[SITES+1] = {\n"
    header += "".join(f"    [{i}] = 1,\n" for i in library)
    (ROOT/"p7_core.h").write_text(header+"};\n")
    return records
