use std::{env, fs, path::PathBuf, process::Command};

fn check(command: &mut Command) {
    assert!(command.status().unwrap().success(), "{command:?}");
}

fn main() {
    assert_eq!(env::var("TARGET").unwrap(), "aarch64-apple-darwin");
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    println!("cargo:rerun-if-env-changed=TODO_CLUST");
    let path = env::var("TODO_CLUST").unwrap_or_else(|_| "../../../target/release/clust".into());
    let compiler = path.as_str();
    for file in [
        compiler,
        "codec.cl",
        "http.cl",
        "codec.s",
        "../../../stdlib",
    ] {
        println!("cargo:rerun-if-changed={file}");
    }
    let source = fs::read_to_string("codec.cl").unwrap();
    println!("cargo:rerun-if-env-changed=TODO_PROBE_VECTORS");
    let probe = match env::var("TODO_PROBE_VECTORS").as_deref() {
        Ok("count") => Some("../allocations.c"),
        Ok("scratch") => Some("../scratch.c"),
        Err(_) => None,
        _ => panic!("Unknown Todo vector probe"),
    };
    let mut archive = Command::new("ar");
    let library = out.join("libcodecs.a");
    // Prevent an old probe object from surviving a change in instrumentation.
    if library.exists() {
        fs::remove_file(&library).unwrap();
    }
    archive.arg("rcs").arg(library);
    if let Some(source) = probe {
        assert!(cfg!(feature = "native") && !cfg!(feature = "host"));
        println!("cargo:rerun-if-changed={source}");
        let object = out.join("allocations.o");
        check(
            Command::new("clang")
                .args(["-O3", "-c", source, "-o"])
                .arg(&object),
        );
        archive.arg(object);
    }
    let mut modes = Vec::new();
    if cfg!(feature = "host") {
        modes.extend([("coli", "off"), ("puro", "optimize"), ("arm64", "")]);
    }
    if cfg!(feature = "native") {
        modes.extend([("nativeColi", "off"), ("nativePuro", "optimize")]);
    }
    for (name, mode) in modes {
        let input = if name == "arm64" {
            PathBuf::from("codec.s")
        } else {
            let path = out.join(format!("{name}.cl"));
            let mut program = source.replace("todoCodec", &format!("{name}Codec"));
            if name.starts_with("native") {
                program.insert_str(
                    0,
                    "use core.http.{bodyLengthPrefix, findByte, decimal, responseHead};\n",
                );
                program.push_str(
                    &fs::read_to_string("http.cl")
                        .unwrap()
                        .replace("todoHttp", &format!("{name}Http")),
                );
            }
            fs::write(&path, program).unwrap();
            let ir = out.join(format!("{name}.ll"));
            check(
                Command::new(compiler)
                    .env("CLUST_PURO", mode)
                    .env("CLUST_RUSTC", "/missing")
                    .env("CLUST_CARGO", "/missing")
                    .args([
                        "emit-llvm",
                        path.to_str().unwrap(),
                        "--release",
                        "--overflow-checks=on",
                    ])
                    .stdout(fs::File::create(&ir).unwrap()),
            );
            let text = fs::read_to_string(&ir).unwrap();
            assert_eq!(text.contains("bytes.fast:"), mode == "optimize");
            if name.starts_with("native") {
                assert_eq!(text.contains("call ptr @memchr("), mode == "optimize");
            }
            if probe.is_some() {
                let instrumented = text
                    .replace("@realloc(", "@probe_alloc(")
                    .replace("@free(", "@probe_free(");
                assert!(instrumented.contains("call ptr @probe_alloc("));
                fs::write(&ir, instrumented).unwrap();
            }
            ir
        };
        let object = out.join(format!("{name}.o"));
        check(
            Command::new("clang")
                .args(["-O3", "-Wno-override-module", "-c"])
                .arg(input)
                .arg("-o")
                .arg(&object),
        );
        archive.arg(object);
    }
    check(&mut archive);
    println!("cargo:rerun-if-env-changed=PG_CONFIG");
    let pg = Command::new(env::var_os("PG_CONFIG").unwrap_or_else(|| "pg_config".into()))
        .arg("--libdir")
        .output()
        .expect("pg_config");
    assert!(pg.status.success());
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=codecs");
    println!(
        "cargo:rustc-link-search=native={}",
        String::from_utf8(pg.stdout).unwrap().trim()
    );
    println!("cargo:rustc-link-lib=pq");
}
