"""Verify the C9 release records without running any measured process."""
import json
from collections import Counter

import c9_measure as c
import c9_summary as summary
import c9_ceiling as ceiling
import lab


def verify():
    read = c.read
    out = c.OUT
    base = read(out/"focus/plan.json")["metadata"]
    outputs = {}
    counts = Counter()
    inventory = set()
    for suite in ("focus","sweep","inventory","scale"):
        plan = read(out/suite/"plan.json")
        assert plan["metadata"]==base and plan["rounds"]==12
        summary_rows = list(summary.summarize(suite))
        assert len(summary_rows)==len(plan["tasks"])
        for line in (out/suite/"samples.jsonl").read_text().splitlines():
            record = json.loads(line)
            t = record["task"]
            if suite in ("inventory","focus") and not t["name"].startswith("compiler/"):
                inventory.add((t["name"],t["command"]))
            key = t["name"], t["command"], t["mode"], t["overflow"]
            assert key not in outputs
            outputs[key] = record["output"]
            for row in [record["warm"],*[r["metrics"] for r in record["samples"]]]:
                assert set(row)==set(c.NAMES)
                for runs in row.values():
                    for wall, rss, user, system in runs:
                        assert wall>0 and rss>0 and user>=0 and system>=0
                        counts["processes"]+=1
        counts["cases"]+=len(summary_rows)
    assert len(inventory)==109*3 and all((n,a) in inventory for n,_ in inventory for a in c.ACTIONS)
    print("commands",dict(counts))
    assert read(out/"projects/plan.json")["tools"]==base
    assert len(list(summary.projects()))==4
    for task in read(out/"projects/plan.json")["tasks"]:
        key = task["name"]+("-edit" if task["edit"] else "-clean")
        record = read(out/"projects"/(key+".json"))
        expected = [0,lab.digest(task["stdout"].encode()),lab.digest(b"")]
        assert record["observations"]["execution"]==expected
    assert read(out/"ceiling/plan.json")["metadata"]==base
    assert len(list(ceiling.tabulate()))==4
    print("project and budget controls verified")
    golden = read(lab.HERE/"checkpoints/c8/tests.json")["applications"]
    for suite in ("scale","sweep"):
        checks = read(out/suite/"execution.json")
        assert checks["driver"]==base["binaries"][c.ON]["sha256"]
        if suite=="scale":
            for task in read(out/suite/"plan.json")["tasks"]:
                if task["command"]=="emit-llvm" and task["expected"]==0:
                    row = checks["cases"][task["name"]]
                    assert row["source"]==task["source"] and row["status"]==0
                    if task["printed"] is not None:
                        assert row["stdout"]==str(task["printed"])+"\n"
                    else:
                        assert task["name"].startswith("router/")
                        assert row["stdout"]==golden["todo"]["postgres"]["output"]
        else:
            assert len(checks["cases"])==12
            from c9_execute import graph
            answers = {"graph":graph(81), "database":golden["database"]["database-on"]["answers"]["81"],
                       "todo-http":golden["todo"]["native-http"]["output"]}
            for key, row in checks["cases"].items():
                name,mode,overflow = key.split("/")
                assert row["ir"]==outputs[name,"emit-llvm",mode,overflow][1]
                assert row["stdout"]==answers[name]
    folder = out/"self/emit-llvm"
    spec = read(folder/"plan.json")
    assert spec["metadata"]==base
    bootstrap = read(lab.HERE/"checkpoints/c8/build.json")
    assert spec["tree"]==bootstrap["sources"]
    assert spec["expected"]==[0,bootstrap["stages"]["S2"]["ir"],lab.digest(b"")]
    warm = read(folder/"warmup.json")
    assert set(warm)==set(c.NAMES)
    assert all(r["output"]==spec["expected"] for r in warm.values())
    print("application execution and self warm-up verified")
    probes = read(out/"allocations.json")
    assert probes["metadata"]==base
    assert set(probes["observations"])=={c.R,c.ON,c.OFF}
    assert probes["allocator"]==lab.sha(lab.HERE/"oracle/allocations.rs")
    assert probes["probe"]==lab.sha(lab.ROOT/"performance/logquery/probe.c")
    for group in probes["observations"].values():
        assert len(group["cases"])==36
        for key,row in group["cases"].items():
            name,cmd = key.rsplit("/",1)
            assert row["output"]==outputs[name,cmd,"optimize","on"][1]
            assert row["count"]>0 and row["requested"]>=row["peak"]>=row["final"]>=0
    trace = read(out/"diagnostics.json")
    assert trace["metadata"]==base and len(trace["cases"])==9
    for name,row in trace["cases"].items():
        assert row["output"]==outputs[name,"emit-llvm","optimize","on"][1]
    ownership = read(out/"ownership/plan.json")
    controls = read(out/"ownership/observations.json")
    assert ownership["compiler"]==base and set(controls)==set(ownership["sources"])
    assert ownership["oracle"]==lab.sha(lab.HERE/"oracle/ownership.rs")
    for key,control in controls.items():
        modes = control["modes"]
        assert set(modes)==set(ownership["modes"])
        assert modes["optimize"]["outcome"]==modes["off"]["outcome"]
        for result in modes.values():
            if result["outcome"]=="match":
                assert len(result["runs"])==(12 if key.startswith(("join","cancel")) else 1)
                assert all(row==control["rust"] for row in result["runs"])
            elif result["outcome"]=="refusal":
                assert key in ownership["refusals"] and result["status"]==1 and result["error"]
            else:
                assert result["outcome"]=="unsupported" and result["status"]==1 and result["error"]
        print(key, modes["optimize"]["outcome"])
    nested = read(out/"ownership/double-panic.json")
    assert set(nested["runs"])=={a+"/"+b for a in ("off","optimize") for b in (c.R,c.ON)}
    assert all(r["status"]==nested["expected"]==86 for r in nested["runs"].values())
    for name in ("stale","stale-panic"):
        for result in controls[name]["modes"].values():
            assert not result["ir_match"] and result["reference_run"]==controls[name]["rust"]
    print("diagnostics verified")


if __name__=="__main__":
    verify()
