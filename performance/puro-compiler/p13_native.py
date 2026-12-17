"""Run the selected plan and both newly composed cells on the small native suite."""
from pathlib import Path
import tempfile

import lab
import p11_native as native
from p13_build import ARMS, NEW, OUT, ROOT, b, bench, c, driver

EMPTY = lab.digest(b"")


def targets():
    choices = c.read(OUT / "choices.json")["decisions"]
    return {key: sorted({*NEW, choices[key]["3"]["mask"]}) for key in native.answers()}


def execute(mask, key, path, gold, tmp):
    env = dict(c.env("optimize"), PATH="/usr/bin:/bin")
    exe = driver(mask)
    assert lab.sha(path) == gold["source"]
    _, obs = c.run([exe, "emit-llvm", path, *b.FLAGS], env)
    assert obs == [0, gold["ir"], EMPTY]
    product = tmp / "program"
    args = [exe, "build", path, *b.FLAGS]
    if key.startswith(("router/", "todo-")):
        obj = tmp / "module.o"
        _, result = c.run([*args, "--emit=object", "-o", obj], env)
        assert result[0] == 0 and obj.is_file()
        flags = ["-DHTTP_CLIENT"] if key == "todo-http/emit-llvm" else []
        args = ["clang", "-O2", "-Werror", *flags, native.CLIENT, obj]
    _, status, _, err = c.run([*args, "-o", product], env, capture=True)
    assert status[0] == 0 and product.is_file(), (key, err[:300])
    data = b"Q" if key in ("database/emit-llvm", "graph/emit-llvm") else b""
    _, observed = c.run([product], env, data=data)
    assert observed == [0, gold["stdout"], EMPTY], (key, mask, observed)
    return dict(binary=lab.sha(product), output=observed, ir=obs[1])


def inputs():
    return dict(build=lab.sha(OUT / "build.json"), selection=lab.sha(OUT / "choices.json"),
                client=lab.sha(native.CLIENT), recipe=lab.sha(Path(__file__)))


def verify():
    receipt = c.read(OUT / "native.json")
    expected = native.answers()
    assert receipt["inputs"] == inputs() and receipt["cases"].keys() == expected.keys()
    total = 0
    for key, masks in targets().items():
        group = receipt["cases"][key]
        assert set(group) == {ARMS[i] for i in masks}
        for row in group.values():
            assert row["output"] == [0, expected[key]["stdout"], EMPTY]
            assert row["ir"] == expected[key]["ir"] and len(row["binary"]) == 64
            total += 1
    print("Verified", total, "native builds and executions", flush=True)


if __name__ == "__main__":
    with c.lock(wait=True):
        paths = bench.paths()
        goldens = native.answers()
        binaries = c.read(OUT / "build.json")["arms"]
        results = {}
        for case, masks in targets().items():
            group = results[case] = {}
            for mask in masks:
                assert lab.sha(driver(mask)) == binaries[ARMS[mask]]["driver"]
                with tempfile.TemporaryDirectory(dir=ROOT) as folder:
                    group[ARMS[mask]] = execute(mask, case, paths[case], goldens[case], Path(folder))
            print(case, list(group), flush=True)
        c.save(OUT / "native.json", dict(inputs=inputs(), cases=results))
        verify()
