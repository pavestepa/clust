"""Build the Clust port from native LLVM, then rebuild it twice without R."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import filecmp
import json
from pathlib import Path
import shutil
import subprocess

import c6_compare
import lab

WORK = lab.OUT / "bootstrap"
FLAGS = c6_compare.FLAGS


def compile_stage(stage, builder, target, source, work):
    """Only the external harness can assemble and link the compiler's C adapter."""
    out = work / stage
    out.mkdir(exist_ok=True)
    env = lab.env(target)
    # emit-llvm must not need a compiler, linker or package manager on PATH.
    env["PATH"] = str(work / "no-external-tools")
    ir = out / "driver.ll"
    with ir.open("wb") as stream:
        process = subprocess.run([builder, "emit-llvm", source / "driver.cl", *FLAGS],
                                 cwd=work, env=env, stdout=stream, stderr=subprocess.PIPE,
                                 timeout=1200)
    assert process.returncode == 0 and not process.stderr and ir.stat().st_size, (
        stage, process.returncode, process.stderr[:2000])
    obj = out / "driver.o"
    exe = out / "driver"
    compile_args = ["clang", "-x", "ir", "-O3", "-c", "-", "-o", "driver.o"]
    link_args = ["clang", "-O2", "-Wall", "-Wextra", "-Werror",
                 str(work / "io.c"), "driver.o", "-o", "driver"]
    with ir.open("rb") as stream:
        result = subprocess.run(compile_args, cwd=out, stdin=stream, capture_output=True,
                                env=lab.env(target), timeout=900)
    assert result.returncode == 0, (stage, result.stderr[:2000])
    linked = lab.run(link_args, cwd=out, mode=target, timeout=300)
    assert linked.returncode == 0, (stage, linked.stderr[:2000])
    record = dict(stage=stage, builder=lab.sha(builder), target=target,
                  ir=lab.sha(ir), size=ir.stat().st_size, object=lab.sha(obj),
                  binary=lab.sha(exe), compile=compile_args, link=link_args)
    lab.save_json(out / "receipt.json", record)
    print(stage, record["size"], record["ir"], flush=True)
    return record


def check_point(work, a, b):
    result = {}
    for product in ("driver.ll", "driver.o", "driver"):
        result[product] = filecmp.cmp(work / a / product, work / b / product, shallow=False)
    assert all(result.values()), (a, b, result)
    return result


def reference():
    receipt = lab.HERE / "checkpoints/c5/verification-host.json"
    host = json.loads(receipt.read_text())
    assert host["base"] == lab.BASE and host["binary_sha256"] == lab.sha(lab.HOST)
    assert host["runtime_sha256"] == lab.sha(lab.RUNTIME) == lab.sha(lab.HOST.with_name(lab.RUNTIME.name))
    assert host["files"] == lab.describe(lab.ROOT, host["files"])
    return lab.sha(receipt)


def build(work=WORK):
    control = reference()
    work.mkdir(parents=True, exist_ok=True)
    source = work / "clust"
    source.mkdir(exist_ok=True)
    files = c6_compare.fingerprint()
    # Do not silently include any previous untracked modules in this tree.
    assert not {p.name for p in source.iterdir()} - {Path(k).name for k in files}
    for path in files:
        shutil.copyfile(lab.HERE / path, work / path)
        assert lab.sha(work / path) == files[path]
    report = dict(sources=files, flags=FLAGS, root=str(source), host=lab.sha(lab.HOST),
                  reference=control, emission_path=str(work / "no-external-tools"),
                  runtime=lab.sha(lab.RUNTIME), tools=subprocess.check_output(
                      ["clang", "--version"], text=True).splitlines(),
                  stages={}, fixed={}, mutation={})
    stages = report["stages"]
    with ThreadPoolExecutor(max_workers=2) as pool:
        builders = {name: pool.submit(compile_stage, name, lab.HOST, mode, source, work)
                    for name, mode in [("C-on", "optimize"), ("C-off", "off")]}
        for name, future in builders.items():
            stages[name] = future.result()
    c_on = work / "C-on/driver"
    s2 = work / "S2/driver"
    stages["S2"] = compile_stage("S2", c_on, "optimize", source, work)
    fixture = work / "probe.cl"
    fixture.write_text("fn main(): i32 { return 7; }\n")
    alternate = work / "edited"
    alternate.mkdir(exist_ok=True)
    for path in source.glob("*.cl"):
        shutil.copyfile(path, alternate / path.name)
    changed = alternate / "driver.cl"
    old = "type check passed"
    new = "bootstrap probe passed"
    text = changed.read_text()
    assert text.count(old) == 1
    changed.write_text(text.replace(old, new))
    report["mutation"] = dict(path=str(changed), before=lab.sha(source / "driver.cl"),
                              after=lab.sha(changed), fixture=lab.sha(fixture))
    with ThreadPoolExecutor(max_workers=2) as pool:
        tasks = [("S3", s2, source), ("edit-S2", c_on, alternate)]
        jobs = {name: pool.submit(compile_stage, name, builder, "optimize", src, work)
                for name, builder, src in tasks}
        for name, future in jobs.items():
            stages[name] = future.result()
    report["fixed"] = check_point(work, "S2", "S3")
    stages["edit-S3"] = compile_stage("edit-S3", work / "edit-S2/driver", "optimize",
                                      alternate, work)
    report["mutation"]["fixed"] = check_point(work, "edit-S2", "edit-S3")
    assert stages["S2"]["ir"] != stages["edit-S2"]["ir"]
    for stage in stages:
        expected = new if stage.startswith("edit-") else old
        test = lab.run([work / stage / "driver", "check", fixture], cwd=work)
        assert (test.returncode, test.stdout, test.stderr) == (0, (expected + "\n").encode(), b"")
        stages[stage]["probe"] = expected
    for path in files:
        assert lab.sha(work / path) == files[path]
    assert c6_compare.fingerprint() == files and reference() == control
    lab.save_json(work / "build.json", report)
    return report


def verified(work=WORK):
    report = json.loads((work / "build.json").read_text())
    assert report["sources"] == c6_compare.fingerprint() and report["reference"] == reference()
    assert report["flags"] == FLAGS and not Path(report["emission_path"]).exists()
    for path, digest in report["sources"].items():
        assert lab.sha(work / path) == digest
    for a, b in (("S2", "S3"), ("edit-S2", "edit-S3")):
        check_point(work, a, b)
    assert lab.sha(lab.HOST) == report["host"] and lab.sha(lab.RUNTIME) == report["runtime"]
    stages = report["stages"]
    builders = {"C-on": None, "C-off": None, "S2": "C-on", "S3": "S2",
                "edit-S2": "C-on", "edit-S3": "edit-S2"}
    assert stages.keys() == builders.keys()
    for name, builder in builders.items():
        record = stages[name]
        assert record["builder"] == (stages[builder]["binary"] if builder else report["host"])
        assert record["target"] == ("off" if name == "C-off" else "optimize")
        for product, key in (("driver.ll", "ir"), ("driver.o", "object"), ("driver", "binary")):
            assert lab.sha(work / name / product) == record[key], (name, product)
    assert lab.sha(work / "probe.cl") == report["mutation"]["fixture"]
    for path in (work / "clust").glob("*.cl"):
        data = path.read_bytes()
        if path.name == "driver.cl":
            assert data.count(b"type check passed") == 1
            data = data.replace(b"type check passed", b"bootstrap probe passed")
            assert lab.digest(data) == report["mutation"]["after"]
        assert (work / "edited" / path.name).read_bytes() == data
    assert stages["S2"]["ir"] != stages["edit-S2"]["ir"]
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", type=Path, default=WORK)
    args = parser.parse_args()
    build(args.work.resolve())
