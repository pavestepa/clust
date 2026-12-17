"""Time complete builds with live selection and compare independently profiled variants."""
from pathlib import Path
import shutil

import lab
import p13_measure
import p14_plan as plan
from p14_plan import ARMS, BUILD, EMIT, LAUNCH, OUT, ROOT, b, c, cases, driver, fit, old

EMPTY = lab.digest(b"")
WORK = ROOT / "work"
CL = WORK / "main.cl"
RS = WORK / "main.rs"
APP = WORK / "app"
CACHE = ROOT / "warmed"


def install(task, initial=False):
    for ext, file in (("cl", CL), ("rs", RS)):
        content = cases.source(task["name"], ext, task["edited"] and not initial)
        file.write_bytes(content)
        if not initial:
            assert lab.sha(file) == task[ext]


def command(label, decision, action, rustc):
    if label in ("rust", "checked"):
        assert action == "build"
        checked = "yes" if label == "checked" else "no"
        return [rustc, *plan.RUST_FLAGS, "-Coverflow-checks=" + checked, str(RS), "-o", str(APP)]
    choices = {"live": LAUNCH, "C8": c.BINS[c.ON], "R": lab.HOST, "hostoff": c.BINS[c.OFF],
               "off": c.BINS[c.ON], "direct": driver(decision["bounded"]),
               "fixed": driver(decision["fixed"]), "matched_off": driver(decision["bounded"])}
    exe = driver(ARMS.index(label)) if label in ARMS else choices[label]
    return [str(exe), action, str(CL), *b.FLAGS] + (["-o", str(APP)] if action == "build" else [])


def environment(label, action):
    env = c.env("off" if label in ("off", "matched_off") else "optimize")
    env["PATH"] = "/usr/bin:/bin" if action == "build" else str(c.BOOT / "no-external-tools")
    return env


def diagnostic(key, task, decision):
    install(task)
    args = ["emit-llvm", CL, *b.FLAGS]
    env = environment("C8", "emit")
    _, expected = c.run([c.BINS[c.ON], *args], env)
    assert expected[0] == 0 and expected[2] == EMPTY, (key, expected)
    _, rust_host = c.run([lab.HOST, *args], env)
    assert rust_host == expected, (key, rust_host, expected)
    cells = {}
    for i, name in enumerate(ARMS):
        exe = old.folder(i) / "windows"
        metrics, obs, _, err = c.run([exe, *args], env, capture=True)
        assert obs[:2] == expected[:2], (name, key, obs, err[:250])
        row = p13_measure.decode(i, key + "/emit-llvm", err)
        cells[name] = dict(**row, output=obs[1], diagnostic_ns=metrics[0])
    traces = {}
    for mode in ("off", "analyze", "optimize"):
        trace_env = dict(env, CLUST_PURO=mode, CLUST_PURO_EXPLAIN="1")
        _, control, _, trace = c.run([c.BINS[c.ON], *args], trace_env, capture=True)
        assert control[0] == 0 and (not trace) == (mode == "off")
        for arm in {decision["bounded"], decision["fixed"], 0}:
            _, sample = c.run([driver(arm), *args], trace_env)
            assert sample == control, (arm, key, mode)
        traces[mode] = dict(output=control, lines=len(trace.splitlines()))
    assert traces["optimize"]["output"][1] == expected[1]
    return dict(expected=expected, rust_host=rust_host, cells=cells, explain=traces)


def invoke(label, args, action, mask):
    metrics, obs, _, error = c.run(args, environment(label, action), capture=True)
    tag = f"P14 {mask}\n".encode() if label == "live" else b""
    assert obs[0] == 0 and error == tag, (label, action, obs, error[:1000])
    return dict(metrics=metrics, output=obs)


def compile_one(task, label, cmd, mask, warmup):
    previous = CACHE / task["name"] / label
    if APP.exists():
        APP.unlink()
    if task["edited"]:
        install(task, initial=True)
        shutil.copy2(previous, APP)
    install(task)
    assert set(WORK.iterdir()) == {CL, RS} | ({APP} if task["edited"] else set())
    result = invoke(label, cmd, "build", mask)
    assert APP.is_file() and APP.stat().st_size > 0
    if warmup and not task["edited"]:
        previous.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(APP, previous)
    runs = []
    for test in task["tests"] if warmup else task["tests"][:1]:
        _, observed, text, error = c.run([APP], c.env("off"), data=bytes.fromhex(test["data"]), capture=True)
        assert observed == [0, test["output"], EMPTY], (label, task["name"], text[:220], error[:220])
        runs.append(observed)
    return dict(**result, app=lab.sha(APP), size=APP.stat().st_size, runs=runs,
                prior=lab.sha(previous) if task["edited"] else None)


def timed(key, task, decision, action, protocol, fingerprint, expected):
    dest = OUT / action / (key + ".json")
    orders = protocol["plan"]["orders"][action]
    commands = {label: command(label, decision, action if action == "build" else "emit-llvm",
                               protocol["tools"]["rustc"]) for label in orders[0]}
    data = dict(key=key, inputs=fingerprint, commands=commands, samples=[])
    if dest.exists():
        prev = c.read(dest)
        assert prev == dict(data, samples=prev["samples"])
        data = prev
    install(task)
    for i, order in enumerate(orders):
        if i < len(data["samples"]):
            assert data["samples"][i]["order"] == order
            continue
        row = {}
        for label in order:
            mask = decision["bounded"]
            if action == "build":
                item = compile_one(task, label, commands[label], mask, i == 0)
            else:
                item = invoke(label, commands[label], action, mask)
                assert item["output"][:2] == expected[:2], (key, label)
            row[label] = item
        data["samples"].append(dict(order=order, results=row))
        c.save(dest, data)
    print(action, key, "finished", flush=True)


def inputs():
    return dict(recipe=lab.sha(Path(__file__)), plan=lab.sha(OUT / "plan.json"),
                choices=lab.sha(OUT / "choices.json"), decode=lab.sha(Path(p13_measure.__file__)))


def main():
    plan.freeze()
    WORK.mkdir(exist_ok=True, parents=True)
    protocol = c.read(OUT / "plan.json")
    tasks = protocol["plan"]["tasks"]
    choices = c.read(OUT / "choices.json")["decisions"]
    decisions = {key: choices[key][str(fit.BUDGET)] for key in tasks}
    fingerprint = inputs()
    path = OUT / "diagnostics.json"
    if not path.exists():
        rows = {}
        for key, task in tasks.items():
            rows[key] = diagnostic(key, task, decisions[key])
            print("Validated", key, flush=True)
        c.save(path, dict(inputs=fingerprint, cases=rows))
    diag = c.read(path)
    assert diag["inputs"] == fingerprint
    for name in cases.NAMES:
        for edit in (False, True):
            key = cases.key(name, edit)
            timed(key, tasks[key], decisions[key], "build", protocol, fingerprint, diag["cases"][key]["expected"])
    for name in cases.NAMES:
        key = cases.key(name, False)
        timed(key, tasks[key], decisions[key], "emit", protocol, fingerprint, diag["cases"][key]["expected"])
    assert fingerprint == inputs()
    plan.freeze()


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Enable assertions")
    with c.lock(wait=True):
        main()
