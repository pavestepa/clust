// The same POSIX adapter is linked into both runtime archives.
use std::{env, path::PathBuf, process::Command};

fn main() {
    println!("cargo:rerun-if-changed=clust/system.c");
    println!("cargo:rerun-if-changed=clust/sync.c");
    println!("cargo:rerun-if-changed=clust/sync.h");
    println!("cargo:rerun-if-changed=clust/network.c");
    println!("cargo:rerun-if-changed=clust/network_tls.h");
    println!("cargo:rerun-if-env-changed=PKG_CONFIG_PATH");
    if !matches!(
        env::var("CARGO_CFG_TARGET_OS").as_deref(),
        Ok("linux" | "macos")
    ) {
        return;
    }
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let includes = Command::new("pkg-config")
        .args(["--cflags-only-I", "openssl"])
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).into_owned())
        .unwrap_or_default();
    for stem in ["system", "sync", "network"] {
        let object = out.join(format!("{stem}.o"));
        let mut compiler = Command::new("clang");
        if stem == "network" {
            compiler.args(includes.split_whitespace());
        }
        assert!(compiler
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
        .arg(out.join("network.o"))
        .status()
        .unwrap()
        .success());
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=clust_system");
}
