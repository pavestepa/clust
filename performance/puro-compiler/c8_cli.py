"""Differential native driver tests. All projects live in disposable directories."""
from pathlib import Path
import tempfile
import lab


def compare(driver):
    checks = []
    with tempfile.TemporaryDirectory(dir=lab.OUT, prefix="cli project ") as folder:
        root = Path(folder)
        src = root / "src"
        src.mkdir()
        manifest = root / "Clust.toml"
        entry = src / "main.cl"
        child = src / "calc.cl"
        child.write_text("pub fn value(): i32 { return 37; }\n")
        entry.write_text("mod calc;\nfn main(): i32 { println(calc.value()); return 17; }\n")
        good = ('[package]\nname = "hello-world" # comment\n'
                '[ffi]\nlibrary_paths = [\n  "src",\n]\n')
        manifest.write_text(good)

        def probe(args, code, stdout=None, mode="optimize", product=None, data=None):
            results = []
            for compiler in (lab.HOST, driver):
                if product:
                    product.unlink(missing_ok=True)
                p = lab.run([compiler, *args], cwd=root, mode=mode, data=data)
                value = p.returncode, p.stdout, p.stderr
                assert value[0] == code, (compiler, args, value[0], value[1][:120], value[2][:250])
                if stdout is not None:
                    assert value[1] == stdout, (compiler, args, value[1][:120])
                if product:
                    assert product.is_file()
                    if product.suffix == ".o":
                        value += (lab.sha(product),)
                    elif product.suffix != ".a":
                        run = lab.run([product], cwd=root)
                        value += (run.returncode, run.stdout, run.stderr)
                results.append(value)
            assert results[0] == results[1], (args, [str(v)[:300] for v in results])
            checks.append(dict(command=[str(x).replace(folder, "<root>") for x in args],
                               mode=mode, status=code))

        for command in ["syntax", "check", "emit-llvm", "run"]:
            for args in ([], ["."], [manifest], [entry]):
                probe([command, *args, "--release", "--package-name=demo"],
                      17 if command == "run" else 0,
                      b"37\n" if command == "run" else None)
        for option in ("--overflow-checks=on", "--overflow-checks=off"):
            probe(["run", option, "--", "a b", "--release", ""], 17, b"37\n")
        for opt, name in [(None, "hello-world"), ("object", "hello-world.o"),
                          ("staticlib", "libhello-world.a")]:
            flags = ["--emit=" + opt] if opt else []
            dest = root / "target/clust/artifacts/debug" / name
            probe(["build", *flags], 0, product=dest)
            copied = root / ("copied " + name)
            probe(["build", manifest, *flags, "-o", copied], 0, product=copied)
        for path in (entry, manifest, child):
            old = path.read_bytes()
            probe(["build", ".", "-o", path], 1)
            assert path.read_bytes() == old
        for args in (["build", "-o"], ["run", "--emit=object"], ["check", "--package-name="],
                     ["emit-llvm", "--bad"], ["syntax", "--overflow-checks=other"]):
            probe(args, 1)
        probe(["--version"], 0)
        probe(["check"], 1, mode="bad")
        for text in ("package.name = 'demo'\npackage.entry='src/main.cl'\nffi.library_paths=['src']",
                     "package = { name='demo', entry='src/main.cl' }\nffi = { library_paths = ['src'] }",
                     "[\"package\"]\n\"name\"=\"d\\u0065mo\"\nentry='src/main.cl'"):
            manifest.write_text(text + "\n")
            probe(["check"], 0)
            probe(["run", "--release"], 17, b"37\n")
        library = root / "library with spaces"
        library.mkdir()
        obj = library / "answer.o"
        # Observe the actual child argument vector on the bootstrap platform.
        client = b"""
#ifdef __APPLE__
#include <crt_externs.h>
#include <string.h>
int answer(void) {
    char **args = *_NSGetArgv();
    return *_NSGetArgc() == 4 && !strcmp(args[1], "a b") &&
           !strcmp(args[2], "--release") && !strcmp(args[3], "") ? 41 : 90;
}
#else
int answer(void) { return 41; }
#endif
"""
        p = lab.run(["clang", "-x", "c", "-c", "-", "-o", obj], data=client)
        assert p.returncode == 0, p.stderr
        p = lab.run(["ar", "rcs", library / "libanswer.a", obj])
        assert p.returncode == 0, p.stderr
        manifest.write_text("[package]\nname='linked'\n[ffi]\nlibrary_paths=['library with spaces']\n")
        entry.write_text('#[link("answer")]\nextern "C" fn answer():i32;\n'
                         'fn main():i32 {unsafe* {return answer()+1;}}\n')
        probe(["run", "--release", "--", "a b", "--release", ""], 42)
        probe(["build", "--release"], 0, product=root / "target/clust/artifacts/release/linked")
        for case in ("", "[other]", "[package]", "[package]\nname=0",
                     "[package]\nname='-bad'", "[dependencies]\na='1'",
                     "[package]\nname='p'\nedition=1", "[package]\nname='p'\nentry=0",
                     "[package]\nname='p'\nentry='missing.cl'",
                     "[package]\nname='p'\nentry='Clust.toml'",
                     "[package]\nname='p'\n[ffi]\nother=[]",
                     "[package]\nname='p'\n[ffi]\nlibrary_paths=['src/main.cl']",
                     "[package]\nname='p'\n[ffi]\nlibrary_paths=['missing']",
                     "[package]\nname='p'\n[ffi]\nlibrary_paths=[1]"):
            manifest.write_text(case + "\n")
            probe(["check", manifest], 1)
        manifest.write_text("[package]\nname='demo'\nentry='src/main.cl'\n")
        entry.write_text("fn main(): i32 { assert(false); return 0; }\n")
        probe(["run", "--release"], 101)
        entry.write_text("fn main(): async i32 { yield_now(); return 23; }\n")
        probe(["run"], 23)
        probe(["build", "--emit=object"], 1)
        entry.write_text("extern \"C\" fn getchar(): i32;\n"
                         "fn main(): i32 { unsafe* { return getchar(); } }\n")
        probe(["run", entry, "--", "arg one", "arg two"], 65, data=b"A")
    return checks
