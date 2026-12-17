"""Cross-check the current C5 receipts before recording a verified checkpoint."""
from collections import Counter
import json
from pathlib import Path
import tempfile

import lab
import native
import projects
import standalone


def read(name):
    return json.loads((lab.OUT / name).read_text())


def stress_cases():
    """Vary initialization order, conditional replacement and loop-carried reborrows."""
    item = "class C{pub x:i32;new(){self.x=0;}}"
    for cleanup in ("drop(){let n=self.c.x;}", ""):
        wrapper = "class Box{pub c:C;new(x:C){let z=x;self.c=z;}" + cleanup + "}"
        for init in (
            "var a=C.new();var b=C.new();let z=a;var v=Box.new(z);let y=b;",
            "var a=C.new();let z=a;var v=Box.new(z);var b=C.new();let y=b;",
        ):
            for update in (
                "v.c=y;", "if k{v.c=y;}", "if k{v.c=y;}else{v.c=z;}", "while k{v.c=y;}",
                "v=Box.new(y);", "if k{v=Box.new(y);}", "v.c=y;v.c=z;", "v.c=y;v=Box.new(z);",
            ):
                for tail in ("return 0;", "a.x=1;return 0;", "b.x=1;return 0;", "return v.c.x;"):
                    yield "cleanup", item + wrapper + "fn f(k:bool):i32{" + init + update + tail + "}"
    start = (item + "fn pass(x:C):C{return x;}fn f(k:bool,j:bool):i32{"
             "var a=C.new();var b=C.new();var c=C.new();var r=a;")
    for branch in (
        "if k{r=b;}else{r=c;}", "while k{r=b;}", "while k{if j{r=b;}else{r=c;}}",
        "while k{if j{r=b;}else{r=c;}if k{break;}}",
    ):
        for read in ("let x=r;", "let x=pass(r);", "let x=pass(pass(r));"):
            for root in ("a", "b", "c"):
                yield "loop", start + branch + read + root + ".x=1;return x.x;}"

    # Two calls can schedule different specializations of the same
    # higher-order function. Binding order must not leak result origins.
    start = (item + "fn first(a:C,b:C):C{return a;}fn last(a:C,b:C):C{return b;}"
             "fn apply(h:(C,C)=>C,a:C,b:C):C{return h(a,b);}"
             "fn f(k:bool):i32{var a=C.new();var b=C.new();")
    alternatives = ("first", "last", "if k{first}else{last}", "if k{last}else{first}")
    for left in alternatives:
        for right in alternatives:
            calls = f"let x=apply({left},a,b);let y=apply({right},a,b);"
            for edit in ("a.x=1;", "b.x=1;", ""):
                for use in ("x.x", "y.x", "x.x+y.x"):
                    yield "callback", start + calls + edit + "return " + use + ";}"


def control_inputs():
    pinned = dict(projects.provenance_cases())
    for source, count in pinned.items():
        yield "pinned", source, count
    for family, source in stress_cases():
        if source not in pinned:
            yield family, source, None


def compare_phases(source, headers):
    phases = {}
    body = projects.project({"main.cl": source})[4:]
    for header in headers:
        data = header + body
        expected = lab.run([lab.PROJECT_ORACLE], data=data)
        assert expected.returncode == 0, (header, expected.stderr[:512])
        for mode in standalone.MODES:
            program = lab.OUT / "module-check" / (mode + "-program")
            actual = lab.run([program], data=data, mode=mode)
            assert standalone.observed(actual) == standalone.observed(expected), (mode, header, source)
        phases[header.decode()] = lab.digest(expected.stdout)
    return phases


def float_boundaries():
    """Compare exact decimal midpoints and one distant decimal place on each side."""
    tests = []
    for ty, width, bias in (("f32", 23, 127), ("f64", 52, 1023)):
        one = bias << width
        infinity = (2 * bias + 1) << width
        # The lower endpoint can be zero, a subnormal, a normal or the
        # largest finite number. Construct the midpoint with integers.
        for bits in (0, 1, (1 << width) - 1, 1 << width, one - 1, one, one + 1, infinity - 1):
            exponent, mantissa = divmod(bits, 1 << width)
            if exponent:
                mantissa += 1 << width
            power = max(1, exponent) - bias - width - 1
            scale = 1500
            midpoint = ((2 * mantissa + 1) * 10**scale) << max(0, power)
            midpoint >>= max(0, -power)
            for delta in (-1, 0, 1):
                digits = str(midpoint + delta).zfill(scale + 1)
                text = digits[:-scale] + "." + digits[-scale:]
                expected = bits + int(delta > 0 or (delta == 0 and bits % 2))
                tests.append((ty, text, expected))
    source = "".join(f"fn v{i}():{ty}{{return {text};}}\n"
                     for i, (ty, text, _) in enumerate(tests))
    data = b"PY01" + projects.project({"main.cl": source})[4:]
    reference = lab.run([lab.PROJECT_ORACLE], data=data)
    assert reference.returncode == 0 and not reference.stderr
    # A tag-24 value node holds 16 bytes of literal bits after its kind,
    # flags, source span and local slot. Check the Rust encoding as well.
    values = [int.from_bytes(row[34:50], "little") for tag, row in lab.records(reference.stdout)
              if tag == 24 and row[0] == 10]
    assert values == [bits for _, _, bits in tests], values
    for mode in standalone.MODES:
        program = lab.OUT / "module-check" / (mode + "-program")
        actual = lab.run([program], data=data, mode=mode)
        assert standalone.observed(actual) == standalone.observed(reference), mode
    return dict(count=len(tests), input=lab.digest(data), output=lab.digest(reference.stdout))


def array_constant():
    # The Rust adapter has no aggregate Value encoding in the HIR or block
    # formats. Pin all other projections and the public result independently.
    source, = (text.replace("->", ":") for text in native.snippets()
               if "const DATA:{i32;SIZE}" in text and "const SIZE:usize=BASE+1" in text)
    phases = compare_phases(source, (b"PG01", b"PV02", b"PI02", b"PO02", b"PS02",
                                     b"PW02", b"PX02", b"PF02"))
    with tempfile.TemporaryDirectory(dir=lab.OUT) as directory:
        path = Path(directory) / "main.cl"
        path.write_text(source)
        for binary in (lab.HOST, *(native.DEST / mode for mode in standalone.MODES)):
            result = lab.run([binary, "check", path.name], cwd=directory)
            assert standalone.observed(result) == (0, b"type check passed\n", b""), binary
    return dict(input=lab.digest(source.encode()), phases=phases,
                unavailable=["PY01", "PM02", "PN02"], status=0)


def assembled_inputs():
    manifest = read("assembled/manifest.json")
    for name in ("postgres", "native-http"):
        path = lab.OUT / "assembled" / (name + ".cl")
        assert lab.sha(path) == manifest[name]["input_sha256"]
        yield path


def public_controls():
    """Compare diagnostics directly with both public Rust compilers."""
    rows = []
    with tempfile.TemporaryDirectory(dir=lab.OUT) as directory:
        path = Path(directory) / "input.cl"
        for family, source, count in control_inputs():
            path.write_text(source)
            results = [lab.run([binary, "check", path.name], cwd=directory)
                       for binary in (lab.BIN, lab.HOST)]
            assert standalone.observed(results[0]) == standalone.observed(results[1]), source
            control = results[0]
            errors = control.stderr.count(b"error[E0381]")
            assert control.returncode == int(errors > 0) and errors == control.stderr.count(b"error["), source
            phases = {}
            if count is not None:
                assert errors == count, source
            else:
                headers = (b"PY01", *projects.FLOW, b"PF02") if family == "callback" else (b"PF02",)
                phases = compare_phases(source, headers)
            reference = lab.run([lab.PROJECT_ORACLE, "--writes", path.name], cwd=directory)
            for mode in standalone.MODES:
                port = lab.run([native.DEST / mode, "writes", path.name], cwd=directory, mode=mode)
                assert standalone.observed(port) == standalone.observed(reference), (mode, source)
                # The port prints a provisional write summary on success.
                # Compare the public status and the entire diagnostic stream.
                assert (port.returncode, port.stderr) == (control.returncode, control.stderr), (mode, source)
                if errors:
                    assert port.stdout == control.stdout == b""
            rows.append(dict(family=family, input=lab.sha(path), status=control.returncode, conflicts=errors,
                             diagnostics=lab.digest(control.stderr.replace(directory.encode(), b"$TMP")),
                             writes=lab.digest(reference.stdout), extra_phases=phases))
    assert len({r["input"] for r in rows}) == len(rows)
    assert Counter((r["family"], r["status"]) for r in rows if r["family"] != "pinned") == {
        ("cleanup", 0): 87, ("cleanup", 1): 39, ("loop", 1): 36,
        ("callback", 0): 66, ("callback", 1): 78}
    return rows


def verify():
    framed = read("module-check/report.json")
    commands = read("native-frontend/report.json")
    inventory = read("standalone.json")
    graphs = read("verification/report.json")
    assert inventory["base"] == framed["base"] == lab.BASE
    assert framed["host_sha256"] == commands["host"] == inventory["host"] == graphs["host"] == lab.sha(lab.HOST)
    assert framed["project_oracle_sha256"] == commands["reference"] == inventory["reference"] == lab.sha(lab.PROJECT_ORACLE)
    assert framed["oracle_sha256"] == lab.sha(lab.ORACLE)
    assert commands["adapter"] == lab.sha(native.ADAPTER)
    paths = [str(p.relative_to(lab.ROOT)) for p in (lab.HERE / "clust").glob("*.cl")]
    assert graphs["sources"] == framed["sources"] == lab.describe(lab.ROOT, paths)
    assert (graphs["structural"], graphs["cleanup"], graphs["calls"], graphs["provenance"], graphs["suspension"]) == (35, 55, 19, 35, 25)
    assert (graphs["contracts"], graphs["guards"]) == (8, 4)
    assert inventory["modes"] == commands["modes"]
    assert inventory["batch"] == framed["modes"]
    assert set(graphs["modes"]) == set(framed["modes"]) == set(commands["modes"]) == set(standalone.MODES)
    for mode in standalone.MODES:
        program = mode + "-program"
        assert graphs["modes"][mode]["status"] == 0
        assert graphs["modes"][mode]["binary"] == lab.sha(lab.OUT / "verification" / program)
        assert framed["modes"][mode]["binary_sha256"] == lab.sha(lab.OUT / "module-check" / program)
        assert framed["modes"][mode]["ir_sha256"] == lab.sha(lab.OUT / "module-check" / (mode + "-emit-llvm.stdout"))
        assert commands["modes"][mode]["binary"] == lab.sha(native.DEST / mode)
        assert commands["modes"][mode]["object"] == lab.sha(native.DEST / (mode + ".o"))

    # Ensure no self-input or rejected fixture was dropped from the run.
    assert len(framed["cases"]) == framed["valid"] + framed["invalid"]
    inputs = Counter(case["input_sha256"] for case in framed["cases"])
    # Both the signature suite and the end-to-end pass request PG01
    # for the compiler and driver. Their duplicate outputs must agree.
    for frame, entry in projects.compiler_cases():
        digest = lab.digest(frame)
        assert inputs[digest] == (2 if frame.startswith(b"PG01") else 1)
        if frame.startswith(b"PG01"):
            first, second = [case for case in framed["cases"] if case["input_sha256"] == digest]
            assert first == second
        if frame.startswith(b"PF02"):
            case = framed["compiler_write_feedback"][entry]["case"]
            assert framed["cases"][case]["input_sha256"] == lab.digest(frame)
    for frame in projects.feedback_cases():
        assert inputs[lab.digest(frame)] == 1
    checks = framed["feedback_cases"]
    expectations = projects.feedback_expectations()
    assert checks["expected"] == len(expectations) == checks["safe"] + checks["refused"]
    files = Counter((row["command"], row["sha256"]) for row in commands["cases"])
    for source, _ in projects.provenance_cases():
        body = projects.project({"main.cl": source})[4:]
        assert b"PF02" + body in expectations
        for phase in (b"PY01", *projects.FLOW, b"PF02"):
            assert inputs[lab.digest(phase + body)] >= 1
        for command in ("origins", "writes"):
            assert files[command, lab.digest(source.encode())] >= 1

    assert inventory["total"] == len(inventory["entries"]) == 107
    assert inventory["checked"] == 103 and inventory["phase_status"] == {"matched": 103}
    assert sum(row["check"] != 0 for row in inventory["entries"]) == 4
    headers = [phase.decode() for phase in (b"PY01", *projects.FLOW, b"PF02")]
    for row in inventory["entries"]:
        if row["check"] != 0:
            continue
        assert [p["header"] for p in row["phases"]] == headers
        assert all(p["status"] == "matched" and p["reference"] == p["actual"] for p in row["phases"])
        assert set(row["commands"]) == set(standalone.COMMANDS)
        assert all(c["matches"] and c["actual"]["status"] == 0 for c in row["commands"].values())
    controls = public_controls()
    todo = {path.name: dict(input=lab.sha(path), phases=compare_phases(
        path.read_bytes(), (b"PY01", *projects.FLOW, b"PF02"))) for path in assembled_inputs()}
    lab.save_json(lab.OUT / "provenance-controls.json", dict(
        base=lab.BASE, frozen=lab.sha(lab.BIN), host=commands["host"], reference=commands["reference"],
        modes=commands["modes"], cases=controls, array_constant=array_constant(),
        float_boundaries=float_boundaries(), todo=todo))
    print("Public status and diagnostics", Counter(r["status"] for r in controls))
    print(len(framed["cases"]), "framed comparisons and", len(commands["cases"]), "file commands per mode")
    print(checks)
    print(framed["compiler_write_feedback"])
    print("All 103 accepted roots matched in both modes")


if __name__ == "__main__":
    verify()
