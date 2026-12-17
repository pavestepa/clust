"""Build the native frontend and compare real file commands with the Rust frontend."""
import json
from pathlib import Path
import re
import tempfile

import lab

DEST = lab.OUT / "native-frontend"
ADAPTER = lab.HERE / "io.c"
SOURCE = lab.HERE / "clust/driver.cl"


def build(mode):
    exe = DEST / mode
    obj = exe.with_suffix(".o")
    with tempfile.TemporaryDirectory(dir=DEST) as name:
        tmp = Path(name)
        args = [SOURCE, "--release", "--overflow-checks=on"]
        ir = lab.run([lab.HOST, "emit-llvm", *args], mode=mode, timeout=420)
        assert ir.returncode == 0, ir.stderr
        exe_tmp = tmp / "driver"
        obj_tmp = tmp / "driver.o"
        output = lab.run([lab.HOST, "build", *args, "--emit=object", "-o", obj_tmp], mode=mode, timeout=420)
        assert output.returncode == 0, output.stderr
        linked = lab.run(["clang", "-O2", "-Wall", "-Wextra", "-Werror", ADAPTER, obj_tmp, "-o", exe_tmp])
        assert linked.returncode == 0, linked.stderr
        obj_tmp.replace(obj)
        exe_tmp.replace(exe)
    return dict(binary=lab.sha(exe), object=lab.sha(obj), ir=lab.digest(ir.stdout))


def snippets():
    # Standalone Clust-like strings in the frozen frontend and core tests.
    seen = set()
    for folder in ("frontend", "core"):
        for test in sorted((lab.REFERENCE / "compiler" / folder / "tests").rglob("*.rs")):
            for match in re.finditer(r'r#"(.*?)"#|"(?:[^"\\\n]|\\.)*"', test.read_text(), re.S):
                body = match.group(1)
                if body is None:
                    try:
                        body = json.loads(match[0])
                    except ValueError:
                        continue
                if re.match(r'^\s*(?:pub |fn |struct |class |const |enum |interface |use |mod |extern )', body) and body not in seen:
                    seen.add(body)
                    yield body


def inputs(root):
    for folder in ("examples", "performance"):
        for path in sorted((lab.REFERENCE / folder).rglob("*.cl")):
            yield "syntax", path
    for path in sorted((lab.HERE / "clust").glob("*.cl")):
        yield "syntax", path
    for text in snippets():
        source = root / "test.cl"
        source.write_text(text)
        yield "syntax", source
    for text in ['extern "Rust" fn f();', 'std.println();', 'fn f(){println!(1);}',
                 '#[derive(Clone)] class C {}', 'fn f(){return !(false);}', 'fn f(){let s="std.x";}']:
        source = root / "test.cl"
        source.write_text(text)
        yield "syntax", source
    for source in [SOURCE, lab.HERE / "clust/main.cl", *sorted((lab.REFERENCE / "examples").rglob("main.cl"))]:
        yield "resolve", source
        yield "prepare", source
    for source in [SOURCE, lab.HERE / "clust/main.cl"]:
        yield "hir", source
        yield "mir", source
        yield "origins", source
        yield "writes", source
    import projects
    for source in (*projects.task_sources(), *projects.dispatch_sources()):
        yield "origins", source
        yield "writes", source
    for text in (*projects.result_cases(), *projects.constructor_owner_cases(),
                 *projects.task_cases(), *projects.shared_cases(), *projects.callable_cases(),
                 *projects.loan_cases(), *projects.projected_calls(),
                 *projects.refinement_cases(), *projects.conflict_cases(),
                 *(source for source, _ in projects.returned_cases()),
                 *(source for source, _ in projects.provenance_cases())):
        source = root / "test.cl"
        source.write_text(text)
        yield "origins", source
        yield "writes", source
    for text in [
        "fn f(a:Array<i32>):i32{return a[1];}",
        "fn f(a:Array<i32>){a[1]=0;}",
        "fn f(var a:Array<i32>){a[1]=0;}",
        "fn f(){let x:i32=false;}",
        "fn f(a:bool):i32{return match a{true=>1};}",
        'extern "C" fn getchar():i32;fn f():i32{return getchar();}',
        'extern "C" fn getchar():i32;fn f():i32{unsafe*{return getchar();}}',
        "class A{new(){}}fn f(v:A){}fn main(){f(A.new());}",
    ]:
        source = root / "test.cl"
        source.write_text(text)
        yield "hir", source
        yield "mir", source
        yield "origins", source
    for text in [
        "class A:B{new(){}} class B:A{new(){}}",
        "class B{new(){}} class C:B{new(){}}",
        "class A{new(){} pub read(self){}} class B:A{new(){super.new();}pub read(var self){}}",
        "fn f(){var x=2;let read=()=>i32{return x;};x+=2;return read();}",
        "const N:usize=M;const M:usize=N;",
        "const N:u8=254+2;",
        'extern "C" fn bad(x:i128);',
        'extern "C" fn close(fd:i32):i32;',
        'interface I{call(self):i32;} fn id(x:I):I{return x;}',
        'use core.fs.open;',
        'use core.*;',
        'interface I{f(self){}} interface J{f(self){}} class A:I,J{new(){}}',
        'class A<T>{new(){}} class B:A<i32>{new(){super.new();}}',
        'class A{new(){}} class B:A{new(){super.new();}pub run(self){super.missing();}}',
        'interface I{get<T>(self):T;} fn f():I{return x;}',
        'class A{new(){}drop(){}drop(){}}',
        'class A{pub n:i32;new(){self.n=1;}} class B:A{new(){super.new();}}',
    ]:
        source = root / "test.cl"
        source.write_text(text)
        yield "prepare", source
    for i, body in enumerate(["mod bad;"] * 8 + [ "mod bad; use bad.x;", "mod bad; mod other;"]):
        directory = root / str(i)
        directory.mkdir()
        entry = directory / "main.cl"
        entry.write_text(body)
        flat = directory / "bad.cl"
        nested = directory / "bad/mod.cl"
        nested.parent.mkdir()
        if i == 1:
            flat.write_text("")
            nested.write_text("")
        if i == 2:
            flat.symlink_to(entry)
        if i == 3:
            flat.symlink_to(root / "test.cl")
        if i == 4:
            flat.with_suffix(".rs").write_text("")
        if i == 5:
            nested.write_text("pub fn f(){}")
        if i == 6:
            flat.write_bytes(b"\xff")
        if i == 7:
            flat.write_text("mod nested;")
            nested.with_name("nested.cl").write_text("fn x(){}")
        if i == 8:
            flat.write_text("fn x(){}")
        if i == 9:
            flat.write_text("@")
            (directory/"other.cl").write_text("fn (){}")
        yield "resolve", entry
        if i != 6:
            yield "syntax", entry
    yield "syntax", root / "absent.cl"
    yield "resolve", root / "absent.cl"


def check(path, command):
    control = [lab.HOST, command, path] if command == "syntax" else [lab.PROJECT_ORACLE, "--"+command, path]
    return lab.run(control, timeout=300 if command == "writes" else 120)


def main():
    DEST.mkdir(exist_ok=True)
    modes = {mode: build(mode) for mode in ("off", "optimize")}
    rows = []
    with tempfile.TemporaryDirectory(dir=DEST) as tmp:
        for i, (command, path) in enumerate(inputs(Path(tmp))):
            ref = check(path, command)
            assert ref.returncode in (0, 1)
            for mode in modes:
                result = lab.run([DEST / mode, command, path], mode=mode)
                if (ref.returncode, ref.stdout, ref.stderr) != (result.returncode, result.stdout, result.stderr):
                    lab.save_json(DEST / "mismatch.json", dict(index=i, mode=mode, command=command,
                        source=path.read_text(errors="replace") if path.exists() else None,
                        reference=str(ref), actual=str(result)))
                    raise AssertionError((i, command, path, mode, ref, result))
            rows.append(dict(command=command, path=str(path.relative_to(lab.ROOT)).replace(Path(tmp).name, "$TMP"),
                             sha256=lab.sha(path) if path.exists() else None, status=ref.returncode,
                             stdout=lab.digest(ref.stdout), stderr=lab.digest(ref.stderr)))
    report = dict(modes=modes, host=lab.sha(lab.HOST), reference=lab.sha(lab.PROJECT_ORACLE),
                  adapter=lab.sha(ADAPTER), cases=rows)
    lab.save_json(DEST / "report.json", report)
    print(f"{len(rows)} native commands match in both modes")


if __name__ == "__main__":
    main()
