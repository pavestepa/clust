"""Measure how much of the Todo Hyper control comes from its stdio adapter."""
from pathlib import Path
import json
import shutil
import subprocess as sp
from statistics import median

import model_study as study
from model_study import OUT, batch, bench, digest, paired, write


def buffered():
    # Keep the application, service, Hyper connection and pinned dependencies.
    # Stage the small crate under target so the regular server stays untouched.
    original = bench.HERE / "axum"
    project = OUT / "replay/axum"
    (project / "src").mkdir(exist_ok=True, parents=True)
    for name in ("Cargo.toml", "Cargo.lock", "build.rs", "src/main.rs", "src/api.rs", "../domain.rs"):
        shutil.copy2(original / name, project / name)
    code = (original / "src/hyper_server.rs").read_text()
    old = "let io = tokio::io::join(tokio::io::stdin(), tokio::io::stdout());"
    new = """use std::io::{Read, Write};
        let mut input = Vec::new();
        std::io::stdin().read_to_end(&mut input)?;
        let mut output = Vec::new();
        let io = tokio::io::join(input.as_slice(), &mut output);"""
    end = "            .await?;\n        Ok(())"
    assert code.count(old) == code.count(end) == 1
    code = code.replace(old, new).replace(
        end, "            .await?;\n        std::io::stdout().write_all(&output)?;\n        Ok(())")
    src = project / "src/hyper_server.rs"
    src.write_text(code)
    cargo = OUT / "replay/cargo"
    bench.run(["cargo", "build", "--release", "--offline", "--locked", "--bin", "todo-hyper",
               "--manifest-path", project / "Cargo.toml", "--target-dir", cargo], env=batch.ENV)
    exe = OUT / "todo-buffered"
    shutil.copy2(cargo / "release/todo-hyper", exe)
    return dict(binary=digest(exe), adapter=digest(src), domain=digest(project.parent / "domain.rs"),
                original=digest(original / "src/hyper_server.rs"), runner=digest(Path(__file__)))


def main():
    if not __debug__:
        raise RuntimeError("Enable Python assertions")
    info = json.loads((OUT / "build.json").read_text())
    payload, expected = bench.corpus(4096)
    assert batch.digest(payload) == info["input_sha256"] == digest(OUT / "input.http")
    variants = ["u13", "puro", "rust", "u11", "cpp", "m10", "arm64", "u12", "buffered", "flat-u13"]
    for mode in variants:
        if mode != "buffered":
            name = study.name("todo", mode)
            assert digest(OUT / name) == info["binaries"][name]
    manifest = buffered()
    bench.validate(sp.check_output([OUT / "todo-buffered"], input=payload, env=batch.ENV), expected)
    groups = {mode: [] for mode in variants}
    for r in range(4 * len(variants) + 1):
        offset = r % len(variants)
        rotation = variants[offset:] + variants[:offset]
        for position, mode in enumerate(rotation):
            if mode == "buffered":
                path = OUT / "buffered.http"
                with (OUT / "input.http").open("rb") as f, path.open("wb") as g:
                    ms, rss = bench.timed([OUT / "todo-buffered"], batch.ENV, f, g)
                bench.validate(path.read_bytes(), expected)
                sample = dict(ns=round(ms * 1e6), peak_rss_bytes=rss)
            else:
                sample = study.todo(mode, info, expected, r == 0)
            if r:
                groups[mode].append(dict(round=r, position=position, **sample))
    rates = {mode: round(len(expected) * 1e9 / median(x["ns"] for x in group))
             for mode, group in groups.items()}
    ratios = {mode: paired(groups[mode], groups["buffered"]) for mode in variants if mode != "buffered"}
    write(OUT / "buffered.json", dict(build=digest(OUT / "build.json"), manifest=manifest,
                                     requests=len(expected), median_rps=rates, samples=groups,
                                     buffered_over_reference=ratios))
    print(rates)
    print(ratios)


if __name__ == "__main__":
    main()
