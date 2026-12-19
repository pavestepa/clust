use clust_core::puro::{Mode, PhysicalPlan};
use clust_frontend::modules::load_application;
use clust_semantics::OverflowChecks;
use std::{env, fs, path::PathBuf, process::Command};

fn main() {
    println!("cargo:rerun-if-changed=src/server.cl");
    println!("cargo:rerun-if-changed=src/framing.cl");
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let source = PathBuf::from("src/server.cl").canonicalize().unwrap();
    let loaded = load_application(&source, "app");
    assert!(loaded.diagnostics.is_empty(), "{:?}", loaded.diagnostics);
    let (_, verified) =
        clust_core::check::check_verified(&loaded.module.unwrap()).expect("check server");
    let plan = PhysicalPlan::build(&verified, OverflowChecks::Checked, Mode::Optimize, false);
    let ir = plan.emit_bootstrap(&loaded.sources).unwrap().ir;
    fs::write(out.join("server.ll"), ir).unwrap();
    assert!(Command::new("clang")
        .current_dir(&out)
        .args([
            "-O2",
            "-Wno-override-module",
            "-fPIC",
            "-c",
            "server.ll",
            "-o",
            "server.o"
        ])
        .status()
        .unwrap()
        .success());
    assert!(Command::new("ar")
        .current_dir(&out)
        .args(["rcs", "libserver.a", "server.o"])
        .status()
        .unwrap()
        .success());
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=server");
}
