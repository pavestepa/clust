use clust_core::puro::{Mode, PhysicalPlan};
use clust_frontend::modules::load_application;
use clust_semantics::OverflowChecks;
use std::{
    env, fs,
    path::{Path, PathBuf},
};

fn emit(out: &Path) {
    let source = out.join("package/driver.cl").canonicalize().unwrap();
    let mut loaded = load_application(&source, "app");
    assert!(loaded.diagnostics.is_empty(), "{:?}", loaded.diagnostics);
    let module = loaded.module.unwrap();
    let (_, verified) = clust_core::check::check_verified(&module).expect("compiler verification");
    // Make source locations independent of the checkout and Cargo target paths.
    for file in &mut loaded.sources {
        if let Ok(path) = Path::new(&file.name).strip_prefix(source.parent().unwrap()) {
            file.name = format!("compiler/src/{}", path.display());
        }
    }
    let plan = PhysicalPlan::build(&verified, OverflowChecks::Checked, Mode::Optimize, false);
    let ir = plan
        .emit_bootstrap(&loaded.sources)
        .expect("emit the Clust compiler")
        .ir;
    fs::write(out.join("driver.ll"), ir).unwrap();
}

fn run(tool: &mut std::process::Command) {
    let status = tool
        .status()
        .unwrap_or_else(|err| panic!("cannot run {tool:?} — {err}"));
    assert!(status.success(), "{tool:?} failed with {status}");
}

fn main() {
    use std::process::Command;
    for input in [
        "../src",
        "../io.c",
        "../bundle.py",
        "../../stdlib",
        "../rust/frontend/src",
        "specialize.py",
        "share.c",
        "reuse.c",
        "layout.h",
    ] {
        println!("cargo:rerun-if-changed={input}");
    }
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    run(Command::new("python3")
        .args(["../bundle.py", "--check", "--stage"])
        .arg(out.join("package")));
    emit(&out);
    let ir = out.join("driver.ll");
    run(Command::new("python3").arg("specialize.py").arg(&ir));
    run(Command::new("clang")
        .args(["-O3", "-Wno-override-module", "-fPIC", "-c"])
        .arg(&ir)
        .arg("-o")
        .arg(out.join("driver.o")));
    for file in ["../io.c", "share.c", "reuse.c"] {
        let object = out
            .join(Path::new(file).file_name().unwrap())
            .with_extension("o");
        run(Command::new("clang")
            .args([
                "-std=c11",
                "-O2",
                "-fPIC",
                "-DCLUST_EMBEDDED",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-c",
                file,
                "-o",
            ])
            .arg(object));
    }
    run(Command::new("ar").current_dir(&out).args([
        "rcs",
        "libclust_frontend_native.a",
        "driver.o",
        "io.o",
        "share.o",
        "reuse.o",
    ]));
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=clust_frontend_native");
}
