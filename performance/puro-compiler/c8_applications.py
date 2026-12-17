"""Independent application and corruption checks for the native generations."""
from pathlib import Path
import sys
import tempfile

import lab
import c6_compare
import c7_compare

sys.path.insert(0, str(lab.HERE.parent / "puro-db"))
import check_guards
import measure_db


def ok(args, **kw):
    p = lab.run(args, timeout=600, **kw)
    assert p.returncode == 0, (args, p.returncode, p.stderr[:800])
    return p


def message(status, body):
    head = (f"HTTP/1.1 {status}\r\nContent-Type: application/json\r\n"
            f"Content-Length: {len(body)}\r\n\r\n")
    return head.encode() + body


def todo(driver, folder, sources):
    cases = {}
    client = lab.HERE / "fixtures/todo_client.c"
    for kind in ("native-http", "postgres"):
        path = sources["assembled/" + kind + ".cl"]
        obj = folder / (kind + ".o")
        exe = folder / kind
        ok([driver, "build", path, "--release", "--overflow-checks=on", "--emit=object", "-o", obj])
        flags = ["-DHTTP_CLIENT"] if kind == "native-http" else []
        ok(["clang", "-O2", "-Wall", "-Wextra", "-Werror", *flags, client, obj, "-o", exe])
        p = ok([exe])
        if kind == "native-http":
            expected = b"line\none" + message("200 OK", b'{"id":17,"title":"abc\\n\\"d","done":true}')
        else:
            row = b'{"id":17}'
            error = b'{"error":true}'
            expected = (message("200 OK", row) + message("201 Created", row) +
                        message("404 Not Found", error) + message("400 Bad Request", error))
        assert not p.stderr and p.stdout == expected, (kind, p.stdout, p.stderr)
        cases[kind] = dict(source=lab.sha(path), client=lab.sha(client),
                           output=p.stdout.decode(), object=lab.sha(obj))
    return cases


def database(driver, folder, sources):
    checks = {}
    for case in ("windows", "database", "backedge"):
        path = sources[f"performance/puro-db/{case}.cl"]
        expected = {seed: measure_db.reference(case, seed) for seed in measure_db.SEEDS}
        for flag in ("on", "off"):
            product = folder / case
            ok([driver, "build", path, "--release", "--overflow-checks=" + flag, "-o", product])
            for seed, answer in expected.items():
                result = ok([product], data=bytes([seed]))
                assert (result.stdout, result.stderr) == (answer, b""), (case, flag, seed, result)
            checks[case + "-" + flag] = dict(source=lab.sha(path), binary=lab.sha(product),
                                               answers={k: v.decode() for k, v in expected.items()})
    return checks


def guards(driver, folder):
    text, expected = check_guards.generate()
    path = folder / "guard.cl"
    path.write_text(text)
    results = {}
    for flag in ("on", "off"):
        for mode in ("optimize", "off"):
            actual = c7_compare.emit(driver, path, mode, flag, True)
            assert actual == c7_compare.emit(lab.HOST, path, mode, flag, True)
            code, ir, log = actual
            assert code == 0 and b"fallback" not in log
            n = log.count(b"guarded scalar update")
            assert n == (12 if mode == "optimize" else 0), (flag, mode, n)
            p = ok([driver, "run", path, "--release", "--overflow-checks=" + flag], mode=mode)
            assert (p.stdout, p.stderr) == (expected, b"")
            results[flag + "-" + mode] = dict(ir=lab.digest(ir), guarded=n)
    return dict(pairs=2 * len(check_guards.OPS) * 256**2, source=lab.sha(path),
                output=expected.decode(), results=results)


def sums(driver, folder):
    prefix = """fn sum(values:Array<u8>):u8 {
    var a:u8=0;
    var i:usize=0;
    while i<values.len() { a+=values.at(i); i+=1; }
    return a;
}
fn main():i32 {
    var data:Array<u8> = [];
    data.push(254);
    data.push(3);
    data.push(1);
    print(7);
"""
    cases = {}
    for tag, tail in [("before", "assert(false); return sum(data) as i32;"),
                      ("after", "return sum(data) as i32;")]:
        path = folder / (tag + ".cl")
        path.write_text(prefix + tail + "}\n")
        for flag in ("on", "off"):
            code, ir, explanation = c7_compare.emit(driver, path, "optimize", flag, True)
            assert (code, ir, explanation) == c7_compare.emit(lab.HOST, path, "optimize", flag, True)
            assert code == 0 and b"streaming reduction" in explanation, explanation[-500:]
            args = ["run", path, "--release", "--overflow-checks=" + flag]
            check = lab.run([lab.HOST, *args])
            actual = lab.run([driver, *args])
            assert (check.returncode, check.stdout, check.stderr) == (
                actual.returncode, actual.stdout, actual.stderr)
            assert actual.stdout == b"7" and actual.returncode == (
                2 if tag == "after" and flag == "off" else 101)
            if actual.returncode == 101:
                assert (b":4:" if tag == "after" else b":13:") in actual.stderr, actual.stderr
            cases[tag + "-" + flag] = dict(ir=lab.digest(ir), status=actual.returncode,
                                           stderr=actual.stderr.replace(str(folder).encode(), b"$TMP").decode())
    return cases


def compare(driver):
    sources = {key: path for key, path, _ in c6_compare.sources()}
    results = {}
    with tempfile.TemporaryDirectory(dir=lab.OUT) as directory:
        root = Path(directory)
        results["todo"] = todo(driver, root, sources)
        results["database"] = database(driver, root, sources)
        results["guards"] = guards(driver, root)
        results["sums"] = sums(driver, root)
    return results
