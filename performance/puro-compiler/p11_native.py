"""Build and run all twelve smaller P11 programs with Rust tools unavailable."""
from pathlib import Path
import shutil
import tempfile

import lab
import p11_measure as mm
from p11_scan import OUT, ROOT, b, bench, c, m

CLIENT = lab.HERE / "fixtures/todo_client.c"
EMPTY = lab.digest(b"")


def answers():
    pins = c.read(m.BASE / "p7/plan.json")["inputs"]
    suite = c.read(OUT / "plan.json")["tasks"]
    todo = c.read(lab.HERE / "checkpoints/c8/tests.json")["applications"]["todo"]
    scale = c.read(c.OUT / "scale/execution.json")
    sweep = c.read(c.OUT / "sweep/execution.json")
    assert lab.sha(CLIENT) == scale["client"] == todo["postgres"]["client"] == todo["native-http"]["client"]
    expected = {}
    for key, ir in suite.items():
        if key == bench.FULL:
            continue
        name = key.removesuffix("/emit-llvm")
        if name in scale["cases"]:
            item = scale["cases"][name]
            assert pins[key] == item["source"] and item["status"] == 0
            text = item["stdout"]
        elif name == "todo-pg":
            assert pins[key] == todo["postgres"]["source"]
            text = todo["postgres"]["output"]
        elif name == "compiler/cursor_test":
            text = ""
        else:
            item = sweep["cases"][name + "/optimize/on"]
            assert item["ir"] == ir
            text = item["stdout"]
        expected[key] = dict(ir=ir, source=pins[key], stdout=lab.digest(text.encode()))
    assert len(expected) == 12
    return expected


def run_case(arm, key, path, expected, tmp):
    env = dict(c.env("optimize"), PATH="/usr/bin:/bin")
    for tool in ("cargo", "rustc"):
        assert not shutil.which(tool, path=env["PATH"]) and not Path(env["CLUST_" + tool.upper()]).exists()
    driver = mm.BINS[arm]
    assert lab.sha(path) == expected["source"]
    _, obs = c.run([driver, "emit-llvm", path, *b.FLAGS], env)
    assert obs == [0, expected["ir"], EMPTY]
    output = tmp / "program"
    args = [driver, "build", path, *b.FLAGS]
    if key.startswith(("router/", "todo-")):
        obj = tmp / "module.o"
        _, result, _, err = c.run([*args, "--emit=object", "-o", obj], env, capture=True)
        assert result[0] == 0 and obj.is_file(), (key, result, err[:250])
        flags = ["-DHTTP_CLIENT"] if key == "todo-http/emit-llvm" else []
        _, result, _, err = c.run(["clang", "-O2", "-Wall", "-Wextra", "-Werror",
                                  *flags, CLIENT, obj, "-o", output], env, capture=True)
    else:
        _, result, _, err = c.run([*args, "-o", output], env, capture=True)
    assert result[0] == 0 and output.is_file(), (key, result, err[:250])
    data = b"Q" if key in ("database/emit-llvm", "graph/emit-llvm") else b""
    _, executed = c.run([output], env, data=data)
    assert executed == [0, expected["stdout"], EMPTY], (arm, key, executed)
    return dict(binary=lab.sha(output), status=executed[0], stderr=executed[2], **expected)


def verify():
    receipt = c.read(OUT / "native.json")
    assert receipt["build"] == lab.sha(OUT / "build.json") and receipt["client"] == lab.sha(CLIENT)
    assert receipt["recipe"] == lab.sha(Path(__file__))
    expected = answers()
    candidates = {name for _, name in mm.COMPARISONS}
    assert set(receipt["cases"]) == candidates
    for results in receipt["cases"].values():
        assert results.keys() == expected.keys()
        for key, row in results.items():
            assert row["status"] == 0 and row["stderr"] == EMPTY and len(row["binary"]) == 64
            assert all(row[field] == value for field, value in expected[key].items())
    print("Verified 12 native executions per variant")


if __name__ == "__main__":
    with c.lock(wait=True):
        paths = bench.paths()
        spec = answers()
        cases = {}
        for parent, arm in mm.COMPARISONS:
            assert lab.sha(mm.BINS[arm]) == c.read(OUT / "build.json")["variants"][parent]["binary"]
            cases[arm] = {}
            for key, expected in spec.items():
                with tempfile.TemporaryDirectory(dir=ROOT) as folder:
                    cases[arm][key] = run_case(arm, key, paths[key], expected, Path(folder))
                    print(arm, key, "passed", flush=True)
        c.save(OUT / "native.json", dict(cases=cases, client=lab.sha(CLIENT),
               recipe=lab.sha(Path(__file__)), build=lab.sha(OUT / "build.json")))
        verify()
