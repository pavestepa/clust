"""Resumable, individually verified full compiler workloads for C9."""
import argparse
import json

import c9_measure as c
import lab


def declare(command):
    build = c.read(c.BOOT / "build.json")
    entry = c.BOOT / "clust/driver.cl"
    stage = build["stages"]["S2"]
    expected = stage["ir"] if command == "emit-llvm" else lab.digest(b"type check passed\n")
    spec = dict(metadata=c.metadata(), tree=build["sources"], command=command,
                bytes=sum((c.BOOT/path).stat().st_size for path in build["sources"]),
                entry=str(entry), cwd=str(c.BOOT), target="optimize", flags=build["flags"],
                expected=[0, expected, lab.digest(b"")], timeout=1200,
                order=[list(c.NAMES)] + [c.order(i, 0) for i in range(c.ROUNDS)],
                columns=["wall_ns","rss_bytes","user_ns","system_ns"])
    folder = c.OUT / "self" / command
    path = folder / "plan.json"
    if path.exists():
        assert c.read(path) == json.loads(json.dumps(spec)), "self measurement inputs changed"
    else:
        c.save(path, spec)
    return spec, folder


def run(command, rounds):
    spec, folder = declare(command)
    environment = c.env(spec["target"])
    environment["PATH"] = str(c.BOOT / "no-external-tools")
    assert not (c.BOOT / "no-external-tools").exists()
    for i, order in enumerate(spec["order"][:rounds+1]):
        key = "warmup" if i == 0 else f"pair-{i:02}"
        path = folder / (key+".json")
        records = c.read(path) if path.exists() else {}
        assert list(sorted(records)) == sorted(order[:len(records)])
        for label in order:
            if label not in records:
                print(command, key, label, "started", flush=True)
                args = [c.BINS[label], command, spec["entry"], *spec["flags"]]
                metrics, obs = c.run(args, environment, cwd=c.BOOT, timeout=spec["timeout"])
                records[label] = dict(metrics=metrics, output=obs)
                c.save(path, records)
            assert records[label]["output"] == spec["expected"], records[label]
            ms, rss, *_ = records[label]["metrics"]
            print(command, key, label, f"{ms/1e9:.3f}s {rss/2**20:.1f} MiB", flush=True)
    assert c.metadata() == spec["metadata"]
    if rounds == c.ROUNDS:
        import c9_summary as summary
        rows = [c.read(folder / f"pair-{i+1:02}.json") for i in range(rounds)]
        result = {}
        for j, field, unit in [(0,"ms",1e6),(1,"MiB",2**20)]:
            summary.values(field, {k:[row[k]["metrics"][j]/unit for row in rows] for k in c.NAMES}, result)
        c.save(folder / "summary.json", result)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["emit-llvm", "check"])
    parser.add_argument("--rounds", type=int, default=c.ROUNDS, choices=range(c.ROUNDS+1),
                        help="Stop after this many complete timed rounds. Zero selects warm-up only.")
    args = parser.parse_args()
    with c.lock(wait=True):
        run(args.command, args.rounds)
