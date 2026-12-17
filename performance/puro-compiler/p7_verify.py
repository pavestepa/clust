"""Independent checks for P7 cycle marking, raw reconciliation and the P8 slot policy."""
import csv
from pathlib import Path
import subprocess
import tempfile

import lab
import c9_measure as c
import p7_measure as m
import p7_sites
import p7_summary
import p8_trial as t


def cycles():
    # Compare SCC membership against transitive closure including self edges.
    for mask in range(512):
        edges = [[j for j in range(3) if mask & (1 << (3*i+j))] for i in range(3)]
        paths = {i:set(row) for i,row in enumerate(edges)}
        for k in range(3):
            for i in range(3):
                if k in paths[i]:
                    paths[i] |= paths[k]
        assert p7_sites.cyclic_blocks(edges)=={i for i in range(3) if i in paths[i]}
    assert not p7_sites.cyclic_blocks([[i+1] for i in range(8192)]+[[]])


CONTROL = """
#include "p8_reuse.c"
static void *take(unsigned id, size_t n) {
    p7_enter(id);
    p7_enter(4);
    void *result = p7_realloc(NULL,n);
    p7_leave(4);
    p7_leave(id);
    return result;
}
int main(void) {
    p7_enter(1);
    void *a = take(2,32);
    void *b = take(2,32);
    assert(a != b && !hits);
    p7_free(a);
    void *c = take(2,32);
    assert(hits == (LIMIT ? 1u : 0u));
    p7_free(c);
    void *d = take(3,32);
    void *e = take(2,16);
    assert(hits == (LIMIT ? 1u : 0u));
    p7_free(d);
    p7_free(e);
    p7_enter(2);
    b = p7_realloc(b,16);
    p7_leave(2);
    p7_free(b);
    assert(held == (LIMIT ? 16u : 0u));
    p7_enter(1);
    void *f = take(2,32);
    p7_free(f);
    assert(held == (LIMIT ? 16u : 0u));
    void *escaped = take(2,16);
    p7_leave(1);
    p7_enter(1);
    p7_free(escaped);
    assert(!stack[depth].spare);
    p7_leave(1);
    void *large = take(2,64);
    p7_free(large);
    assert(held == (LIMIT ? 16u : 0u));
    void *g = take(2,16);
    assert(hits == (LIMIT ? 2u : 0u));
    p7_free(g);
    p7_leave(1);
    assert(!held && !live);
    return 0;
}
"""


def slots():
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        (root/"p7_core.h").write_text("static const unsigned char core[5] = {[4]=1};\n")
        (root/"p8_selection.h").write_text("static const unsigned char selected[5] = {[2]=1,[3]=1};\n")
        (root/"main.c").write_text(CONTROL)
        for limit in (0,32):
            exe = root/"test"
            subprocess.run(["clang","-O2","-std=c11","-Wall","-Wextra","-Werror",
                            "-DSITES=4",f"-DLIMIT={limit}","-I",root,"-I",lab.HERE,
                            root/"main.c","-o",exe],check=True)
            data = subprocess.run([exe],check=True,capture_output=True).stderr
            assert list(map(int,data.splitlines()[0].split()))[4:6] == ([2,48] if limit else [0,0])


def verify():
    sites, groups = p7_summary.read_trace(m.OUT)
    totals = c.read(m.OUT/"totals.json")
    plan = c.read(t.OUT/"plan.json")
    assert plan["sites"]==t.eligible(sites)
    assert plan["probe"]==lab.sha(t.PROBE)
    assert plan["control"]==lab.sha(m.OUT/"plan.json")
    assert plan["totals"]==lab.sha(m.OUT/"totals.json")
    details = c.read(t.OUT/"sites.json")
    assert set(plan["cases"])==set(totals)==set(details)
    seen = set()
    with (t.OUT/"results.csv").open(newline="") as src:
        for record in csv.DictReader(src):
            key = record.pop("case")
            ref = totals[key]
            assert record.pop("output")==ref["output"]
            x = {k:int(v) for k,v in record.items()}
            limit = x["budget"]
            assert (key,limit) not in seen
            seen.add((key,limit))
            assert x["logical_count"]==ref["count"]==x["requests"]+x["hits"]
            assert x["logical_bytes"]==ref["requested"]==x["requested_bytes"]+x["reused_bytes"]
            assert x["peak_live"]==ref["peak"] and x["final"]==ref["final"]==0
            assert x["peak_live"]<=x["peak_with_spares"]<=x["peak_live"]+x["max_held"]
            assert 0<=x["max_held"]<=limit
            by_site = details[key] if limit else {}
            assert x["hits"]==sum(n for n,_ in by_site.values())
            assert x["reused_bytes"]==sum(b for _,b in by_site.values())
            rows = {r["site"]:r for r in groups[key]}
            for site,(n,b) in by_site.items():
                assert int(site) in plan["sites"]
                assert 0<n<=rows[int(site)]["fresh"] and 0<b<=rows[int(site)]["fresh_bytes"]
    assert seen=={(key,limit) for key in totals for limit in (0,t.LIMIT)}
    print("Validated",len(seen),"pilot observations and",len(plan["sites"]),"eligible sites")


if __name__=="__main__":
    cycles()
    slots()
    p7_summary.summarize()
    verify()
