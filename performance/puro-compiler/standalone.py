"""Measure how far the experimental file driver gets on the frozen inventory.

CLI comparisons concern exit codes, stdout and stderr. They are separate from
the structured phase comparisons in lab.py and from the final check command.
"""
from collections import Counter
from itertools import zip_longest
import json

import lab
import native
import projects


COMMANDS = ("prepare", "hir", "mir", "origins", "writes")
MODES = ("off", "optimize")


def observed(result):
    return result.returncode, result.stdout, result.stderr


def describe(result):
    message = result.stderr.decode(errors="replace").splitlines()
    return dict(status=result.returncode, stdout=lab.digest(result.stdout),
                stderr=lab.digest(result.stderr),
                first_error=message[0].replace(str(lab.REFERENCE) + "/", "") if message else None)


def phase_rows(path, binaries):
    """Compare the real package as a file overlay without consulting CLI summaries."""
    source = lab.REFERENCE / path
    files = {"main.cl": source.read_bytes()}
    if path.startswith("examples/") and source.name == "main.cl":
        for sibling in sorted(source.parent.rglob("*.cl")):
            if sibling != source:
                files[str(sibling.relative_to(source.parent))] = sibling.read_bytes()
    body = projects.project(files)[4:]
    for header in (b"PY01", *projects.FLOW, b"PF02"):
        data = header + body
        control = lab.run([lab.PROJECT_ORACLE], data=data)
        runs = [lab.run([binaries[mode]], mode=mode, data=data) for mode in MODES]
        if observed(runs[0]) != observed(runs[1]) or runs[0].returncode != 0:
            raise AssertionError((header, path, [r.returncode for r in runs]))
        row = dict(header=header.decode(), reference=lab.digest(control.stdout),
                   actual=lab.digest(runs[0].stdout))
        if control.returncode != 0:
            if b"unsupported" not in control.stderr:
                raise AssertionError((header, path, control.stderr[:512]))
            yield dict(row, status="control_unavailable")
            return
        if observed(runs[0]) != observed(control):
            reference = lab.records(control.stdout)
            actual = lab.records(runs[0].stdout)
            pos = next((i for i, pair in enumerate(zip_longest(reference, actual))
                        if pair[0] != pair[1]), None)
            yield dict(row, status="different", first_difference=pos)
            return
        if any(tag in (3, 48, 51) for tag, _ in lab.records(control.stdout)):
            yield dict(row, status="matched_refusal")
            return
        yield dict(row, status="matched")


def measure():
    inventory = json.loads((lab.OUT / "host-inventory.json").read_text())
    assert inventory["base"] == lab.BASE and inventory["binary_sha256"] == lab.sha(lab.HOST)
    report = json.loads((native.DEST / "report.json").read_text())
    assert report["reference"] == lab.sha(lab.PROJECT_ORACLE)
    assert report["host"] == inventory["binary_sha256"]
    for mode in MODES:
        assert report["modes"][mode]["binary"] == lab.sha(native.DEST / mode)
    batch = lab.OUT / "module-check"
    binaries = {mode: batch / (mode + "-program") for mode in MODES}
    framed = json.loads((batch / "report.json").read_text())
    assert framed["host_sha256"] == report["host"]
    assert framed["project_oracle_sha256"] == report["reference"]
    assert framed["sources"] == lab.describe(lab.ROOT, [str(p.relative_to(lab.ROOT))
        for p in (lab.HERE / "clust").glob("*.cl")])
    for mode in MODES:
        assert lab.sha(binaries[mode]) == framed["modes"][mode]["binary_sha256"]
    phases = Counter()
    counts = {command: Counter() for command in COMMANDS}
    rows = []
    for entry in inventory["entries"]:
        path = entry["path"]
        assert lab.sha(lab.REFERENCE / path) == entry["sha256"]
        control = entry["results"]["check-optimize"]
        row = dict(path=path, sha256=entry["sha256"], check=control["status"], commands={})
        rows.append(row)
        if control["status"] != 0:
            continue
        row["phases"] = list(phase_rows(path, binaries))
        last = row["phases"][-1]
        phases[last["status"]] += 1
        for command in COMMANDS:
            expected = native.check(path, command)
            runs = [lab.run([native.DEST / mode, command, path], mode=mode) for mode in MODES]
            if any(r.returncode not in (0, 1) for r in runs) or observed(runs[0]) != observed(runs[1]):
                raise AssertionError((path, command, runs))
            result = runs[0]
            category = "accepted" if result.returncode == 0 else "refused"
            counts[command][category] += 1
            identical = observed(expected) == observed(result)
            if identical:
                counts[command]["matched_" + category] += 1
            else:
                counts[command]["different"] += 1
            if expected.returncode not in (0, 1):
                counts[command]["control_unavailable"] += 1
            row["commands"][command] = dict(actual=describe(result), matches=identical,
                                            control=describe(expected) if not identical else None)
    data = dict(base=lab.BASE, host=report["host"], reference=report["reference"],
                modes=report["modes"], commands=counts, entries=rows,
                phase_status=phases, batch=framed["modes"],
                checked=sum(r["check"] == 0 for r in rows), total=len(rows))
    lab.save_json(lab.OUT / "standalone.json", data)
    print(json.dumps(counts, indent=2))
    print(dict(phases))
    for row in rows:
        result = row["commands"].get("writes")
        if result and (not result["matches"] or result["actual"]["status"]):
            print(row["path"], result["actual"]["first_error"] or "different output")


if __name__ == "__main__":
    measure()
