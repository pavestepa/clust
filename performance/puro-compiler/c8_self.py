"""Cross-check compiler-as-input diagnostics separately from the clean builds."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess

import c8_bootstrap
import lab


def explain(work, name, compiler, expected):
    environment = lab.env("optimize")
    environment.update(PATH=str(work / "no-external-tools"), CLUST_PURO_EXPLAIN="1")
    log = work / (name + ".explain")
    with log.open("wb") as stream:
        process = subprocess.run(
            [compiler, "emit-llvm", work / "clust/driver.cl", *c8_bootstrap.FLAGS],
            cwd=work, env=environment, stdout=subprocess.PIPE, stderr=stream, timeout=1200)
    assert process.returncode == 0 and lab.digest(process.stdout) == expected
    return dict(compiler=lab.sha(compiler), ir=expected, diagnostics=lab.sha(log),
                size=log.stat().st_size)


def compare(work, reuse=False):
    build = c8_bootstrap.verified(work)
    expected = build["stages"]["C-on"]["ir"]
    compilers = {"R": lab.HOST, "C-on": work / "C-on/driver"}
    path = work / "self-diagnostics.json"
    if not reuse:
        with ThreadPoolExecutor(max_workers=2) as pool:
            jobs = {k: pool.submit(explain, work, k, v, expected) for k, v in compilers.items()}
            lab.save_json(path, {k: job.result() for k, job in jobs.items()})
    records = json.loads(path.read_text())
    logs = {}
    for name, binary in compilers.items():
        data = (work / (name + ".explain")).read_bytes()
        assert records[name] == dict(compiler=lab.sha(binary), ir=expected,
                                     diagnostics=lab.digest(data), size=len(data))
        logs[name] = data
    assert logs["R"] and logs["R"] == logs["C-on"], work
    lines = logs["R"].decode().splitlines()
    report = dict(sources=build["sources"]["clust/driver.cl"], emissions=records,
                  lines=len(lines), decisions=sum(line.startswith("  decision: ") for line in lines),
                  inline=[line for line in lines if line.startswith("PURO ") and "inline=" in line])
    lab.save_json(work / "self.json", report)
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", type=Path, default=c8_bootstrap.WORK)
    parser.add_argument("--reuse", action="store_true")
    args = parser.parse_args()
    print(json.dumps(compare(args.work.resolve(), args.reuse), indent=2))
