use std::{env, path::PathBuf, process::Command};

fn main() {
    println!("cargo:rerun-if-env-changed=PG_CONFIG");
    println!("cargo:rerun-if-changed=../postgres.c");
    if env::var_os("CARGO_FEATURE_POSTGRES").is_none() {
        return;
    }
    let pg = |option: &str| {
        let output = Command::new(env::var_os("PG_CONFIG").unwrap_or_else(|| "pg_config".into()))
            .arg(option)
            .output()
            .expect("pg_config");
        assert!(output.status.success());
        String::from_utf8(output.stdout).unwrap().trim().to_owned()
    };
    let dir = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    let object = dir.join("postgres.o");
    assert!(Command::new("clang")
        .args(["-O3", "-c", "../postgres.c", "-I"])
        .arg(pg("--includedir"))
        .arg("-o")
        .arg(&object)
        .status()
        .unwrap()
        .success());
    assert!(Command::new("ar")
        .arg("rcs")
        .arg(dir.join("libtodo_pg.a"))
        .arg(object)
        .status()
        .unwrap()
        .success());
    println!("cargo:rustc-link-search=native={}", dir.display());
    println!("cargo:rustc-link-lib=static=todo_pg");
    println!("cargo:rustc-link-search=native={}", pg("--libdir"));
    println!("cargo:rustc-link-lib=pq");
}
