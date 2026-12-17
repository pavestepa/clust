"""C9 measurements on the verified C8 compiler generations. Python 3.9+."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import signal
import statistics
import subprocess
import sys
import tempfile
import time

import lab
import c6_compare
import c8_bootstrap

ROOT = lab.OUT / "c9"
OUT = Path(os.environ.get("PURO_RESULTS_DIR", lab.ROOT / "performance/results/2026-12-17/puro-compiler")).resolve()
BOOT = Path(os.environ.get("PURO_BOOTSTRAP_DIR", lab.OUT / "boot107")).resolve()
CHECKED = ROOT / "checked/release/clust"
R, RC, ON, OFF = "R", "R-checked", "C-on", "C-off"
NAMES = (R, RC, ON, OFF)
BINS = dict(zip(NAMES, (lab.HOST, CHECKED, BOOT/ON/"driver", BOOT/OFF/"driver")))
# Every variant occupies every position once and follows every other
# variant once in a four-round Williams design.
ORDERS = ((0,1,3,2), (1,2,0,3), (2,3,1,0), (3,0,2,1))
ROUNDS = 12
SEED = 171226
FOCUS = {"database": "performance/puro-db/database.cl", "graph": "performance/puro-graph/graph.cl",
         "logquery": "performance/logquery/main.cl", "todo-http": "assembled/native-http.cl",
         "todo-pg": "assembled/postgres.cl", "async": "examples/clust_continuations_resources/main.cl",
         "weak-refusal": "examples/clust_weak_identity/main.cl"}
ACTIONS = ("syntax", "check", "emit-llvm")


def read(path):
    return json.loads(path.read_text())


def digest(path):
    with open(path, "rb") as f:
        h = hashlib.sha256()
        for data in iter(lambda: f.read(1024 * 1024), b""):
            h.update(data)
        return h.hexdigest()


def save(path, data):
    tmp = path.with_suffix(".writing")
    lab.save_json(tmp, data)
    tmp.replace(path)


def env(mode):
    # Direct CLI commands never invoke the Rust backend. Use the same
    # continuation library and the same working directory in all four cases.
    result = lab.env(mode)
    assert "CLUST_PURO_EXPLAIN" not in result and "CLUST_COMPILER_TIMINGS" not in result
    return result


def checked_build():
    ROOT.mkdir(parents=True, exist_ok=True)
    subprocess.run(["cargo", "build", "--offline", "--locked", "--release", "-j", "4", "-p", "clust"],
                   cwd=lab.ROOT, check=True, env=dict(os.environ, CARGO_PROFILE_RELEASE_OVERFLOW_CHECKS="true",
                                                  CARGO_TARGET_DIR=str(ROOT / "checked")))


def metadata():
    build = c8_bootstrap.verified(BOOT)
    recorded=read(lab.HERE / "checkpoints/c8/build.json")
    assert build["sources"]==recorded["sources"] and build["host"]==recorded["host"]
    assert build["runtime"]==recorded["runtime"] and build["flags"]==recorded["flags"]
    assert build["host"] == lab.sha(lab.HOST) and build["runtime"] == lab.sha(lab.RUNTIME)
    assert lab.sha(CHECKED) != build["host"]
    assert not os.environ.get("RUSTFLAGS") and not os.environ.get("CARGO_PROFILE_RELEASE_OVERFLOW_CHECKS")
    def version(*args):
        return subprocess.check_output(args, text=True).strip()
    return dict(base=lab.BASE, c8=lab.sha(BOOT/"build.json"), runtime=build["runtime"],
                platform=platform.platform(), kernel=os.uname().version, cpu=platform.machine(),
                logical_cpus=os.cpu_count(), clang=version("clang", "--version"),
                rustc=version("rustc", "-Vv"), cargo=version("cargo", "-V"),
                python=platform.python_version(), seed=SEED, orders=ORDERS,
                rss_unit="bytes", elapsed_unit="ns", flags=["--release", "--overflow-checks=on"],
                checked_build="CARGO_PROFILE_RELEASE_OVERFLOW_CHECKS=true cargo build --offline --locked --release -j 4 -p clust",
                binaries={name:dict(file=str(binary), sha256=lab.sha(binary), bytes=binary.stat().st_size,
                                   host_overflow=name!=R, host_puro="optimize" if name==ON else "off" if name==OFF else None)
                          for name,binary in BINS.items()})


def lock(wait=False):
    ROOT.mkdir(exist_ok=True, parents=True)
    handle = (ROOT / "measurement.lock").open("a")
    fcntl.flock(handle, fcntl.LOCK_EX if wait else fcntl.LOCK_EX | fcntl.LOCK_NB)
    return handle


def alarm(signum, frame):
    raise TimeoutError("measurement deadline")


def run(argv, environment, cwd=lab.REFERENCE, data=b"", timeout=300, capture=False):
    """Time spawn to wait4. Hash output only after the process has terminated."""
    with tempfile.TemporaryFile(dir=ROOT) as inp, tempfile.TemporaryFile(dir=ROOT) as out, \
         tempfile.TemporaryFile(dir=ROOT) as err:
        inp.write(data)
        inp.seek(0)
        old = signal.signal(signal.SIGALRM, alarm)
        started = time.monotonic_ns()
        proc = subprocess.Popen(argv, cwd=cwd, stdin=inp, stdout=out, stderr=err, env=environment)
        try:
            signal.alarm(timeout)
            _, status, usage = os.wait4(proc.pid, 0)
            elapsed = time.monotonic_ns() - started
            proc.returncode = os.waitstatus_to_exitcode(status)
        except TimeoutError:
            proc.kill()
            proc.wait()
            raise
        finally:
            signal.alarm(0)
            signal.signal(signal.SIGALRM, old)
        out.seek(0)
        err.seek(0)
        outputs = []
        for f in (out,err):
            h = hashlib.sha256()
            for chunk in iter(lambda: f.read(1024*1024), b""):
                h.update(chunk)
            outputs.append(h.hexdigest())
        # Darwin reports bytes. Linux reports KiB.
        metrics = [elapsed, usage.ru_maxrss*(1 if sys.platform=="darwin" else 1024),
                   round(usage.ru_utime*1e9), round(usage.ru_stime*1e9)]
        observation = [proc.returncode, *outputs]
        if capture:
            out.seek(0)
            err.seek(0)
            return metrics, observation, out.read(), err.read()
        return metrics, observation


def order(i, offset):
    return [NAMES[n] for n in ORDERS[(i+offset)%4]]


def task(name, path, action, expected=0, batch=1, mode="optimize", overflow="on", golden=None):
    return dict(name=name, path=str(path), command=action, source=lab.sha(path),
                bytes=path.stat().st_size, expected=expected, batch=batch, mode=mode,
                overflow=overflow, golden=golden)


def cases(suite):
    streams = read(lab.HERE / "checkpoints/c7/inventory.json")
    inventory = {item["path"]:item["results"] for item in read(lab.OUT/"host-inventory.json")["entries"]}
    selected = {v:k for k,v in FOCUS.items()}
    for key, path, status in c6_compare.sources():
        if suite=="focus" and key not in selected or suite=="inventory" and key in selected:
            continue
        if suite=="sweep" and key not in (FOCUS["database"], FOCUS["graph"], FOCUS["todo-http"]):
            continue
        assert streams[key]["source"] == lab.sha(path)
        name = selected.get(key,key)
        for action in ACTIONS:
            if suite=="sweep" and action!="emit-llvm":
                continue
            modes = (("off","on"), ("analyze","on"), ("optimize","off")) if suite=="sweep" else (("optimize","on"),)
            for mode, flag in modes:
                expected = inventory.get(key,{}).get(action+"-optimize",{}).get("status",0)
                golden = None
                if action=="emit-llvm":
                    ref = streams[key]["observations"][flag][mode]
                    expected = status
                    golden = [status,ref["reference_ir"],ref["stderr"]]
                batch = 2 if action=="syntax" or path.stat().st_size<1600 else 1
                yield task(name,path,action,expected,batch,mode,flag,golden)
    if suite=="focus":
        for key in ("lexer","bodies","driver","cursor_test"):
            path=BOOT/"clust"/(key+".cl")
            yield task("compiler/"+key,path,"syntax",batch=2)
            if key=="cursor_test":
                for action in ACTIONS[1:]:
                    yield task("compiler/"+key,path,action)


def verify_source(spec):
    path=Path(spec["path"])
    assert lab.sha(path)==spec["source"]
    for name,value in spec.get("files",{}).items():
        assert lab.sha(path.parent/name)==value


def bench(spec, rounds, offset):
    path = Path(spec["path"])
    args = [spec["command"],path,"--release","--overflow-checks="+spec["overflow"]]
    e = env(spec["mode"])
    expected = spec["golden"]
    result = dict(task=spec, samples=[], warm={}, valid=False)
    verify_source(spec)
    try:
        for i in range(-1,rounds):
            names = list(NAMES) if i<0 else order(i,offset)
            sample = dict(order=names, metrics={})
            for name in names:
                values=[]
                for _ in range(1 if i<0 else spec["batch"]):
                    metrics, obs = run([BINS[name],*args],e)
                    if expected is None:
                        expected=obs
                    if obs!=expected or obs[0]!=spec["expected"]:
                        result.update(failure=dict(compiler=name, observed=obs, expected=expected, round=i))
                        return result
                    values.append(metrics)
                sample["metrics"][name]=values
            if i>=0:
                result["samples"].append(sample)
            else:
                result["warm"]=sample["metrics"]
                result["output"]=expected
    except TimeoutError:
        result.update(failure=dict(compiler=name,round=i,timeout=300))
        return result
    verify_source(spec)
    result["valid"]=True
    return result


def measure(suite, tasks, rounds=ROUNDS):
    tasks=list(tasks)
    folder=OUT/suite
    folder.mkdir(parents=True,exist_ok=True)
    plan=dict(suite=suite, rounds=rounds, metadata=metadata(), tasks=tasks,
              metric_columns=["wall_ns","rss_bytes","user_ns","system_ns"])
    path=folder/"plan.json"
    if path.exists():
        assert read(path)==json.loads(json.dumps(plan)), "inputs changed since declaration"
    else:
        save(path,plan)
    raw=folder/"samples.jsonl"
    completed=[json.loads(line) for line in raw.read_text().splitlines()] if raw.is_file() else []
    assert [r["task"] for r in completed]==tasks[:len(completed)]
    print(suite,"declared",len(tasks),"cases, resuming at",len(completed),flush=True)
    with raw.open("a") as stream:
        for i in range(len(completed),len(tasks)):
            row=bench(tasks[i],rounds,i)
            print(json.dumps(row,separators=(",",":")),file=stream,flush=True)
            t=row["task"]
            if row["valid"]:
                timing=[round(statistics.median(statistics.mean(m[0] for m in r["metrics"][k])
                          for r in row["samples"])/1e6,3) for k in NAMES]
                print(suite,i+1,t["name"],t["command"],timing,flush=True)
            else:
                print(suite,i+1,t["name"],t["command"],row["failure"],flush=True)
    assert metadata()==plan["metadata"]


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("suites",nargs="+",choices=["checked","focus","inventory","sweep"])
    with lock():
        for suite in parser.parse_args().suites:
            if suite=="checked":
                checked_build()
            else:
                measure(suite,cases(suite))
