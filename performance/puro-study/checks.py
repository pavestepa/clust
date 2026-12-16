"""Small semantic witnesses, generated programs and concurrent lifetime checks."""
import subprocess as sp

from study import BASE, ENV, MODES, compile_ir, compiler, emit, retention, storage, ROOT


def compare(d, label, body, expected, decision=None, status=0, checks="on", sanitize=False):
    """Use one source path for comparable native fault locations."""
    source = d / "input.cl"
    source.write_text(body)
    outputs = {}
    traces = {}
    for mode in MODES:
        ir, traces[mode] = emit(d, source, mode, checks)
        exe = compile_ir(d, ir, asan=sanitize and mode == "prototype")
        p = sp.run([exe], capture_output=True, timeout=30, env=ENV)
        outputs[mode] = (p.returncode, p.stdout, p.stderr)
    assert len(set(outputs.values())) == 1, (label, outputs)
    code, stdout, stderr = outputs["prototype"]
    assert code == status and stdout == expected, (label, outputs)
    assert bool(stderr) == bool(status), (label, stderr)
    if decision:
        assert any(decision in s for s in traces["prototype"]), (label, traces)
    else:
        assert not traces["prototype"], (label, traces)
    return dict(label=label, checks=checks, exit=code, stdout=stdout.decode(),
                diagnostic=bool(stderr), decisions=traces, asan=sanitize)


def folds(d):
    code = """fn sum(xs:Array<u8>):u8 {
        var n:u8=5;
        var i:usize=0;
        while i<xs.len(){n+=xs.at(i);i+=1;}
        return n;
    }
    class Guard { new(){} drop(){print(7);} }
    // HELPERS
    fn main():i32 {
        let g=Guard.new();
        var values:Array<u8>=[];
        println(CALL(values));
        values.push(250);
        println(CALL(values));
        values.push(1);
        print(3);
        values.push(0);
        values.push(6);
        println(values.len());
        println(CALL(values));
        return 0;
    }"""
    step = "streaming reduction"
    for depth in (0, 1, 2, 16, 128):
        target = "sum"
        calls = []
        for j in range(depth):
            calls.append(f"fn hop{j}(v:Array<u8>):u8 {{return {target}(v);}}")
            target = f"hop{j}"
        source = code.replace("// HELPERS", "\n".join(calls)).replace("CALL", target)
        for checks in ("on", "off"):
            bad = checks == "on"
            r = compare(d, f"forward-{depth}", source, b"5\n255\n34\n7" if bad
                        else b"5\n255\n34\n6\n7", step, 101 if bad else 0, checks)
            assert bool(r["decisions"]["stock"]) == (depth == 0)
            yield r
        if depth == 2:
            harmless = source.replace("push(1)", "push(0)").replace("push(6)", "push(0)")
            yield compare(d, "non-overflow", harmless, b"5\n255\n34\n255\n7", step)
            yield compare(d, "visible-effect", harmless.replace("return sum(v);",
                          "print(8);return sum(v);"), b"85\n8255\n34\n8255\n7")
            yield compare(d, "branch", harmless.replace("return sum(v);",
                          "if v.len()==1 {return 1;} return sum(v);"), b"5\n1\n34\n255\n7")
            yield compare(d, "different-result", harmless.replace("return sum(v);",
                          "return sum(v) ^ 1;"), b"4\n254\n34\n254\n7")
            yield compare(d, "producer-fault-first", source.replace("print(3);",
                          "print(3);assert(false);"), b"5\n255\n37", step, 101)


def projections(d):
    # Every nonempty subset of a 4-field row. Include set, nonmonotone
    # indices and repeated loads in reverse logical order.
    def make(types, mask):
        push = ",".join(f"({i+1} as {t})" for i, t in enumerate(types))
        update = ",".join(f"({i+21} as {t})" for i, t in enumerate(types))
        indices = [i for i in reversed(range(len(types))) if mask & (1 << i)]
        indices.append(indices[0])
        prints = "\n".join(f"println(a.at(j).{i});" for i in indices)
        text = f"""fn main():i32 {{
            var a:Array<({','.join(types)})>=[];
            var i:usize=0;
            while i<13 {{ a.push(({push})); i+=1; }}
            a.set(6,({update}));
            i=0;
            while i<13 {{ let j=(i*7)%13; {prints} i+=1; }}
            return 0;
        }}"""
        out = "".join(f"{i + (21 if j*7 % 13 == 6 else 1)}\n"
                      for j in range(13) for i in indices)
        return text, out.encode()

    for m in range(1, 16):
        body, expected = make(["u64"] * 4, m)
        name = None if m == 15 else ("single field" if m & (m-1) == 0 else "compact row")
        yield compare(d, f"mask-{m:04b}", body, expected, name,
                      sanitize=name == "compact row")
    for t in ("u8", "u16", "u32", "i64"):
        body, expected = make([t] * 8, 0b11010010)
        yield compare(d, t, body, expected, "compact row", sanitize=True)
    body, expected = make(["u64", "u32", "u64", "u32"], 3)
    yield compare(d, "mixed-width", body, expected)
    body, expected = make(["u64"] * 4, 5)
    yield compare(d, "bounds", body.replace("(i*7)%13", "i+13"), b"", "compact row", 101)
    yield compare(d, "write-bounds", body.replace("a.set(6", "a.set(13"), b"", "compact row", 101)
    visible = "fn observe(x:u64):u64 { print(8); return x; }\n" + body.replace("(2 as u64),", "observe(2u64),", 1)
    yield compare(d, "unused-effect", visible, b"8" * 13 + expected, "compact row")
    yield compare(d, "unused-fault", body.replace("(2 as u64),", "2u64 / (6u64 - (i as u64)),", 1),
                  b"", "compact row", 101)


def structures(d):
    # The queried paths share the last ordinal but live in different branches.
    code = """fn main():i32 {
        var a:Array<((u64,u64),(u64,u64))> = [];
        var i:u64=0;
        while i<10 { a.push(((i,i+7),(i+10,i+21))); i+=1; }
        a.set(6,((1,2),(3,4)));
        println((a.at(3).1).0 + (a.at(6).0).0);
        return 0;
    }"""
    yield compare(d, "nested-set", code, b"14\n", "compact row", sanitize=True)
    for depth in (3, 4, 5):
        row, value, access = "u64", "i+10", "a.at(3)"
        for _ in range(depth):
            row, value, access = f"(u64,{row})", f"(i,{value})", f"({access}.1)"
        body = f"""fn main():i32 {{
            var a:Array<{row}>=[];
            var i:u64=0;
            while i<10 {{a.push({value}); i+=1;}}
            println({access}+a.at(7).0);
            return 0;
        }}"""
        yield compare(d, f"depth-{depth}", body, b"20\n",
                      "compact row" if depth <= 4 else None, sanitize=True)
    row = """class Row {
        pub id:i32
        pub score:i32
        new(id:i32) {self.id=id; self.score=id+7;}
    }
    fn main():i32 {
        var rows:Array<Row> = [];
        rows.push(Row.new(7));
        println(rows.at(0).score);
        return 0;
    }"""
    yield compare(d, "plain-class", row, b"14\n")
    source = d / "managed.cl"
    source.write_text(row.replace("pub id:i32", "drop(){print(self.id);} pub id:i32"))
    messages = []
    for mode in MODES:
        exe, env = compiler(d, mode)
        p = sp.run([exe, "check", source], capture_output=True, timeout=30, env=env)
        assert p.returncode == 0, p.stderr
        p = sp.run([exe, "emit-llvm", source, "--release"], capture_output=True, timeout=30, env=env)
        assert p.returncode > 0 and b"per-element cleanup" in p.stderr, p.stderr
        messages.append(p.stderr.decode().strip())
    assert len(set(messages)) == 1
    yield dict(label="managed-class", unsupported=messages[0])


def concurrency(d, probe):
    for n in (1, 8, 32):
        for late, cancel in [(False, False), (False, True), (True, False)]:
            source = d / "tasks.cl"
            source.write_text(retention(n, late, cancel, snapshots=True))
            for mode in MODES:
                r = storage(d, source, mode, probe, b"", True)
                dropped = mode == "prototype" and not late
                retained = n * 96 + (0 if dropped else n * 2**20)
                assert r["snapshots"] == [retained, 0], (n, late, cancel, mode, r)
                assert r["peak"] == retained + (2**20 if dropped else 0)
                assert bool(r["decisions"]) == dropped
                yield dict(tasks=n, late=late, cancel=cancel, mode=mode, **r)


def corpus(d):
    # Pin historical fixtures even if the repository has since gained examples.
    paths = ["examples", "performance/bench", "performance/logquery", "performance/parity",
             "performance/todo/clust"]
    archive = d / "cases.tar"
    sp.run(["git", "archive", "-o", archive, BASE, *paths], cwd=ROOT, check=True)
    tree = d / "tree"
    sp.run(["tar", "xf", archive], cwd=tree, check=True)
    names = sorted([*tree.glob("examples/**/main.cl"), *tree.glob("performance/bench/**/*.cl"),
                    *tree.glob("performance/logquery/*.cl"), *tree.glob("performance/parity/*.cl"),
                    tree / "performance/todo/clust/main.cl"])
    for checks in ("on", "off"):
        changed, unsupported = [], []
        for path in names:
            name = str(path.relative_to(tree))
            def capture(mode):
                exe, env = compiler(d, mode)
                p = sp.run([exe, "emit-llvm", name, "--release", f"--overflow-checks={checks}"],
                           cwd=tree, capture_output=True, timeout=60, env=env)
                assert p.returncode >= 0 and b"panicked at" not in p.stderr
                return p.returncode, p.stdout, p.stderr
            before, after = capture("stock"), capture("prototype")
            assert before[0] == after[0] and before[2] == after[2], (name, before[2], after[2])
            if before[0]:
                unsupported.append(name)
            if before[1] != after[1]:
                changed.append(name)
        yield dict(checks=checks, count=len(names), unsupported=unsupported, changed_ir=changed)


def check_all(directory, probe):
    results = {}
    for name, generator in [("folds", folds(directory)), ("projections", projections(directory)),
                            ("structures", structures(directory)), ("concurrency", concurrency(directory, probe)), ("corpus", corpus(directory))]:
        results[name] = []
        for result in generator:
            results[name].append(result)
            print(name, result.get("label", len(results[name])), "passed", flush=True)
    return results
