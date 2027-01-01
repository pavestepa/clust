#[path = "../../../compiler/service_plan.rs"]
mod service_plan;

use std::{env, fs, path::PathBuf, process::Command};

fn check(command: &mut Command) {
    assert!(command.status().unwrap().success(), "{command:?}");
}

fn main() {
    println!("cargo:rerun-if-env-changed=CLUST_SEMANTIC");
    println!("cargo:rerun-if-env-changed=TODO_PAIR_RECORDS");
    println!("cargo:rerun-if-changed=../../../compiler/service_plan.rs");
    println!("cargo:rustc-check-cfg=cfg(service_frames)");
    println!("cargo:rustc-check-cfg=cfg(service_records)");
    println!("cargo:rustc-check-cfg=cfg(service_points)");
    println!("cargo:rustc-check-cfg=cfg(service_buffers)");
    println!("cargo:rustc-check-cfg=cfg(record_buffers)");
    let include_records = env::var_os("TODO_PAIR_RECORDS").is_some();
    let darwin = env::var("TARGET").unwrap() == "aarch64-apple-darwin";
    assert!(darwin || env::var("CARGO_CFG_TARGET_OS").unwrap() == "linux");
    // Freeze cumulative runtime controls independently of handler codegen.
    println!("cargo:rerun-if-env-changed=TODO_RUNTIME_STAGE");
    println!("cargo:rustc-check-cfg=cfg(runtime_r0)");
    println!("cargo:rustc-check-cfg=cfg(runtime_r1)");
    println!("cargo:rustc-check-cfg=cfg(runtime_r2b)");
    println!("cargo:rustc-check-cfg=cfg(puro_local_handlers)");
    println!("cargo:rustc-check-cfg=cfg(puro_resume)");
    for stage in ["r3", "r4", "r5", "r5wake", "r5adaptive", "r345b", "r345c"] {
        println!("cargo:rustc-check-cfg=cfg(runtime_{stage})");
    }
    let stage = env::var_os("TODO_RUNTIME_STAGE").unwrap_or_else(|| "r345c".into());
    // Independent toggles keep a rejected trial out of later comparisons.
    println!("cargo:rerun-if-env-changed=TODO_STREAM_TRIAL");
    let trial = env::var("TODO_STREAM_TRIAL").unwrap_or_default();
    let options = [
        "control",
        "r11general",
        "r7",
        "r8",
        "r9",
        "r10",
        "r11",
        "r11index",
        "r11send",
        "r12",
        "r13",
    ];
    for name in options {
        println!("cargo:rustc-check-cfg=cfg(trial_{name})");
    }
    let enabled = |name| trial.split(',').any(|flag| flag == name);
    if !trial.is_empty() {
        assert_eq!(stage, "r345c");
        for name in trial.split(',') {
            assert!(options.contains(&name), "Unknown stream trial {name}");
            println!("cargo:rustc-cfg=trial_{name}");
        }
        assert!(enabled("control"), "Expected the stream test harness");
        assert!(
            enabled("r8")
                || !["r9", "r10", "r11", "r11index", "r11send", "r12", "r13"]
                    .iter()
                    .any(|name| enabled(name))
        );
    }
    match stage.to_str() {
        Some("r0") => println!("cargo:rustc-cfg=runtime_r0"),
        Some("r1") => println!("cargo:rustc-cfg=runtime_r1"),
        Some("r2") => {}
        Some("r2b") => println!("cargo:rustc-cfg=runtime_r2b"),
        Some(stage @ ("r3" | "r4" | "r5" | "r5wake" | "r5adaptive")) => {
            println!("cargo:rustc-cfg=runtime_{stage}")
        }
        Some(stage @ ("r34" | "r345" | "r345b" | "r345c")) => {
            println!("cargo:rustc-cfg=runtime_r3");
            println!("cargo:rustc-cfg=runtime_r4");
            if stage == "r345c" {
                println!("cargo:rustc-cfg=runtime_r345c");
            }
            if stage == "r345b" || stage == "r345c" {
                println!("cargo:rustc-cfg=runtime_r345b");
            }
            if stage != "r34" {
                println!("cargo:rustc-cfg=runtime_r5adaptive");
            }
        }
        _ => panic!("Unknown Todo runtime stage"),
    }
    let out = PathBuf::from(env::var_os("OUT_DIR").unwrap());
    println!("cargo:rerun-if-env-changed=TODO_CLUST");
    let path = env::var("TODO_CLUST").unwrap_or_else(|_| "../../../target/release/clust".into());
    let compiler = path.as_str();
    for file in [
        compiler,
        "codec.cl",
        "http.cl",
        "borrowed.cl",
        "../../specializations/records.cl",
        "../../specializations/view.cl",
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
        if !cfg!(feature = "native") || cfg!(feature = "host") {
            panic!("Vector probes require the native server alone");
        }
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
        modes.extend([("coli", "off"), ("puro", "optimize")]);
        if darwin {
            modes.push(("arm64", ""));
        }
    }
    if cfg!(feature = "native") {
        modes.extend([("nativeColi", "off"), ("nativePuro", "optimize")]);
    }
    for (name, mode) in modes {
        // Keep artifact names stable for existing benchmark directories.
        let symbol = match name {
            "nativePuro" => "native_puro",
            "nativeColi" => "native_coli",
            other => other,
        };
        let input = if name == "arm64" {
            PathBuf::from("codec.s")
        } else {
            let path = out.join(format!("{name}.cl"));
            let mut program = source.replace("todo_codec", &format!("{symbol}_codec"));
            if name.starts_with("native") {
                program.insert_str(
                    0,
                    "use core.http.{body_length_prefix, find_byte, decimal, response_head};\n",
                );
                program.push_str(
                    &fs::read_to_string("http.cl")
                        .unwrap()
                        .replace("todo_http", &format!("{symbol}_http")),
                );
            }
            if name == "nativePuro" && (enabled("control") || include_records) {
                program.push_str(&fs::read_to_string("../../specializations/records.cl").unwrap());
                if enabled("r7") {
                    program.push_str(&fs::read_to_string("../../specializations/view.cl").unwrap());
                    program.push_str(&fs::read_to_string("borrowed.cl").unwrap());
                }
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
            // The native compiler rejects suspending C exports. Only specialize
            // this adapter when both PURO exports are direct definitions and
            // no generated resume entry or nested scheduler is present.
            if name == "nativePuro"
                && ["http", "codec"].iter().all(|suffix| {
                    let prefix = format!("define i32 @{symbol}_{suffix}(");
                    text.lines().any(|line| line.starts_with(&prefix))
                })
                && !text.contains("@clust.resume")
                && !text.contains("@clust_runtime_root")
            {
                println!("cargo:rustc-cfg=puro_local_handlers");
                if text
                    .lines()
                    .any(|line| line == "; clust.puro.resume.v1 @native_puro_http_resume")
                    && text
                        .lines()
                        .any(|line| line.starts_with("define i32 @native_puro_http_resume(i32 "))
                {
                    println!("cargo:rustc-cfg=puro_resume");
                }
            }
            // The test owner supplies all callbacks. Production database waits
            // and explicit historical runtime experiments retain their paths.
            if name == "nativePuro" && trial.is_empty() && stage == "r345c" && probe.is_none() {
                let owner = service_plan::Owner {
                    input_limit: 4096 + 1024,
                    output_limit: 1024,
                    independent_turns: true,
                    exclusive_streams: true,
                    callbacks: &[
                        "read_input(i64,write)->i32",
                        "write_output(i64,read)->i32",
                        "set_request(i64,i32,i32)->i32",
                    ],
                };
                let exports = [
                    "native_puro_http(i64,i32,i32,i32,i32)->i32",
                    "native_puro_codec(i64,i32,i32,i32,i32)->i32",
                ];
                if owner.bind(&text, &exports) {
                    println!("cargo:rustc-cfg=service_frames");
                }
                // The in-memory adapter observes an individual row only
                // while encoding its response. The third argument is its key.
                let store = service_plan::Points {
                    observer: exports[0],
                    key_argument: 2,
                    private_points: true,
                    synchronous_reply: true,
                };
                // Only the private in-memory owner can retry before publication.
                // The scalar parser callback updates a disposable context. The
                // input and output callbacks are total and return zero.
                let buffers = |outputs| service_plan::Buffers {
                    fill: "read_input",
                    append: (outputs > 0).then_some("write_output"),
                    outputs,
                    total_input: true,
                    private_commit: true,
                    replay_safe: true,
                    scratch_unobservable: true,
                };
                if owner.bind_points(&text, &exports, store) {
                    if owner.bind_buffers(&text, exports[0], buffers(2))
                        && owner.bind_buffers(&text, exports[1], buffers(1))
                    {
                        println!("cargo:rustc-cfg=service_buffers");
                    }
                    println!("cargo:rustc-cfg=service_points");
                }
                let records = service_plan::Owner {
                    input_limit: 1024,
                    output_limit: 8,
                    callbacks: &["read_input(i64,write)->i32"],
                    ..owner
                };
                if include_records && records.bind(&text, &["copied_record(i64,usize)->u64"]) {
                    println!("cargo:rustc-cfg=service_records");
                    if let Some(limits) =
                        records.buffer_limits(&text, "copied_record(i64,usize)->u64", buffers(0))
                    {
                        // Only two parsed machine integers cross into Rust source.
                        fs::write(out.join("record_limits.rs"), format!("{limits:?}")).unwrap();
                        println!("cargo:rustc-cfg=record_buffers");
                    }
                }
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
        let mut cc = Command::new("clang");
        cc.args(["-O3", "-Wno-override-module", "-c"]);
        if darwin && enabled("r13") && name == "nativePuro" {
            cc.arg("-mcpu=native");
        }
        check(cc.arg(input).arg("-o").arg(&object));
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
