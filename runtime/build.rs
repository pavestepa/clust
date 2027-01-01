// The same POSIX adapter is linked into both runtime archives.
use std::{env, path::PathBuf, process::Command};

fn main() {
    println!("cargo:rerun-if-changed=clust/system.c");
    println!("cargo:rerun-if-changed=clust/sync.c");
    println!("cargo:rerun-if-changed=clust/sync.h");
    if !matches!(
        env::var("CARGO_CFG_TARGET_OS").as_deref(),
        Ok("linux" | "macos")
    ) {
        return;
    }
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    for stem in ["system", "sync"] {
        let object = out.join(format!("{stem}.o"));
        assert!(Command::new("clang")
            .args([
                "-std=c11",
                "-O2",
                "-fPIC",
                "-Wall",
                "-Wextra",
                "-Werror",
                "-c",
                &format!("clust/{stem}.c"),
                "-o"
            ])
            .arg(&object)
            .status()
            .unwrap()
            .success());
    }
    assert!(Command::new("ar")
        .arg("rcs")
        .arg(out.join("libclust_system.a"))
        .arg(out.join("system.o"))
        .arg(out.join("sync.o"))
        .status()
        .unwrap()
        .success());
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=clust_system");
}
