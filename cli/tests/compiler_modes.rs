//! Exercise the public binary, including dispatch and the actual optimizer.
use std::process::{Command, Output};

fn emit(rust: bool, mode: Option<&str>, coli_only: bool) -> Output {
    let mut command = Command::new(env!("CARGO_BIN_EXE_clust"));
    if rust {
        command.arg("--by-rust-compile");
    }
    command
        .current_dir(env!("CARGO_MANIFEST_DIR"))
        .args([
            "emit-llvm",
            "../performance/puro-graph/graph.cl",
            "--release",
        ])
        .env_remove("CLUST_PURO")
        .env_remove("CLUST_COMPILER_TIMINGS")
        .env("CLUST_PURO_EXPLAIN", "1");
    if let Some(value) = mode {
        command.env("CLUST_PURO", value);
    }
    if coli_only {
        command.arg("--coli-only");
    }
    let output = command.output().unwrap();
    assert!(
        output.status.success(),
        "rust={rust}, mode={mode:?}, coli_only={coli_only}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(!output.stdout.is_empty());
    output
}

#[test]
fn compiler_choice_is_independent_of_application_planning() {
    for rust in [false, true] {
        let default = emit(rust, None, false);
        let explicit = emit(rust, Some("optimize"), false);
        assert!(default.stdout == explicit.stdout);
        assert!(default.stderr == explicit.stderr);
        assert!(String::from_utf8_lossy(&default.stderr).contains("decision:"));

        let baseline = emit(rust, Some("off"), false);
        let flag = emit(rust, Some("optimize"), true);
        assert!(flag.stderr.is_empty());
        assert!(flag.stdout == baseline.stdout);
        // This graph has a packed storage plan, so a no-op flag cannot pass.
        assert!(flag.stdout != default.stdout);
    }
}

#[test]
fn native_rejection_does_not_invoke_the_rust_source_backend() {
    let run = |operation: &str| {
        Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(env!("CARGO_MANIFEST_DIR"))
            .args([operation, "../examples/clust_weak_identity/main.cl"])
            .env_remove("CLUST_PURO")
            .env_remove("CLUST_PURO_EXPLAIN")
            .env("CLUST_RUSTC", "/missing/rustc")
            .env("CLUST_CARGO", "/missing/cargo")
            .output()
            .unwrap()
    };
    let ir = run("emit-llvm");
    assert!(String::from_utf8_lossy(&ir.stderr).contains("native weak identity"));
    let result = run("run");
    assert_eq!(result.status.code(), Some(1));
    assert_eq!(result.stderr, ir.stderr);
}

#[test]
fn rust_fallback_handles_inherited_weak_identity_in_both_profiles() {
    for release in [false, true] {
        let mut command = Command::new(env!("CARGO_BIN_EXE_clust"));
        command.current_dir(env!("CARGO_MANIFEST_DIR")).args([
            "run",
            "../examples/clust_weak_identity/main.cl",
            "--by-rust-compile",
        ]);
        if release {
            command.arg("--release");
        }
        let result = command.output().unwrap();
        assert_eq!(
            result.status.code(),
            Some(14),
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
        assert_eq!(result.stdout, b"1\n9\n");
    }
}

#[test]
fn version_reports_the_selected_compiler() {
    for (flags, name) in [
        (&[][..], "native Clust"),
        (&["--coli-only"][..], "native Clust"),
        (&["--by-rust-compile"][..], "Rust"),
    ] {
        let output = Command::new(env!("CARGO_BIN_EXE_clust"))
            .arg("--version")
            .args(flags)
            .output()
            .unwrap();
        assert!(output.status.success());
        assert!(String::from_utf8_lossy(&output.stdout).contains(name));
    }
}

#[test]
fn published_programs_agree_on_llvm_and_unsupported_operations() {
    use std::{fs, path::Path};

    let root = Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap();
    let examples = fs::read_dir(root.join("examples"))
        .unwrap()
        .map(|entry| entry.unwrap().path().join("main.cl"))
        .filter(|path| path.is_file());
    let benches = fs::read_dir(root.join("performance/bench"))
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "cl"));
    for input in examples.chain(benches) {
        let path = input.strip_prefix(root).unwrap().to_str().unwrap();
        let limit = match path {
            "examples/clust_weak_identity/main.cl" => {
                Some("native weak identity requires a concrete class target")
            }
            "examples/file_read/main.cl" | "examples/file_write/main.cl" => {
                Some("child suspension requires a nested continuation frame")
            }
            "examples/tcp_echo/main.cl" => {
                Some("child suspension requires a nested continuation frame")
            }
            _ => None,
        };
        for coli in [false, true] {
            let compile = |rust: bool, stage: Option<&str>| {
                let mut cmd = Command::new(env!("CARGO_BIN_EXE_clust"));
                cmd.current_dir(root)
                    .args(["emit-llvm", path, "--release"])
                    .env_remove("CLUST_PURO")
                    .env_remove("CLUST_PURO_EXPLAIN")
                    .env_remove("CLUST_SEMANTIC")
                    .env_remove("CLUST_SEMANTIC_CACHE")
                    .env_remove("CLUST_COMPILER_TIMINGS");
                if let Some(stage) = stage {
                    cmd.env("CLUST_SEMANTIC", stage);
                }
                if coli {
                    cmd.arg("--coli-only");
                }
                if rust {
                    cmd.arg("--by-rust-compile");
                }
                cmd.output().unwrap()
            };
            let native = compile(false, None);
            let rust = compile(true, None);
            let case = format!("{path} (coli_only={coli})");
            assert_eq!(native.status, rust.status, "{case}");
            // The reference backend still stops at the File pointer field.
            // Native emission now reaches the asynchronous frame boundary.
            if matches!(
                path,
                "examples/file_read/main.cl" | "examples/file_write/main.cl"
            ) {
                assert_eq!(
                    String::from_utf8_lossy(&rust.stderr).trim(),
                    "unsupported native aggregate element",
                    "{case}"
                );
                assert!(rust.stdout.is_empty(), "{case}");
                assert!(native == compile(false, Some("off")), "{case}");
            } else {
                assert_eq!(native.stderr, rust.stderr, "{case}");
            }
            // Only Clust implements A8.4. Compare the shared PURO pipeline
            // against Rust and the default against its explicit selector.
            if coli {
                assert!(
                    native.stdout == rust.stdout,
                    "COLI output differs for {case}"
                );
            } else {
                if native.stderr == rust.stderr {
                    let previous = compile(false, Some("off"));
                    assert!(previous == rust, "PURO output differs for {case}");
                }
                let selected = compile(false, Some("a8.4"));
                assert!(native == selected, "default differs from A8.4 for {case}");
            }
            let diagnostic = String::from_utf8_lossy(&native.stderr);
            if let Some(message) = limit {
                assert_eq!(native.status.code(), Some(1), "{case}");
                assert!(native.stdout.is_empty(), "{case}");
                assert_eq!(diagnostic.trim(), message, "{case}");
            } else {
                assert!(native.status.success(), "{case}: {diagnostic}");
                assert!(!native.stdout.is_empty(), "{case}");
            }
        }
    }
}

#[test]
fn only_verified_scalar_leaves_can_resume_locally() {
    let mut baseline = String::new();
    for mode in ["off", "analyze", "optimize"] {
        let output = Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(env!("CARGO_MANIFEST_DIR"))
            .args([
                "emit-llvm",
                "tests/fixtures/resume.cl",
                "--release",
                "--overflow-checks=on",
            ])
            .env("CLUST_PURO", mode)
            .env("CLUST_PURO_EXPLAIN", "1")
            .output()
            .unwrap();
        let log = String::from_utf8_lossy(&output.stderr);
        assert!(output.status.success(), "{log}");
        let ir = String::from_utf8(output.stdout).unwrap();
        if mode == "off" {
            baseline.clone_from(&ir);
        } else if mode == "analyze" {
            assert_eq!(ir, baseline);
        }
        for name in ["nextRead", "canFault", "cleanup", "cycle", "callsOut"] {
            let signature = format!("define i32 @{name}(");
            let wrapper = |module: &str| {
                module
                    .split_once(&signature)
                    .unwrap()
                    .1
                    .split_once("\n}")
                    .unwrap()
                    .0
                    .to_owned()
            };
            assert_eq!(wrapper(&ir), wrapper(&baseline));
            assert!(wrapper(&ir).contains("call void @abort()"));
        }
        let marks: Vec<_> = ir
            .lines()
            .filter(|s| s.starts_with("; clust.puro.resume."))
            .collect();
        if mode == "optimize" {
            assert_eq!(marks, ["; clust.puro.resume.v1 @nextRead"], "{log}");
        } else {
            assert!(marks.is_empty());
        }
        if mode != "off" {
            assert!(log.contains("nextRead resume eligible"), "{log}");
            for (name, reason) in [
                ("cycle", "cycle or non-returning edge"),
                ("canFault", "fault or unknown operation"),
                ("callsOut", "call"),
                ("cleanup", "loan or cleanup"),
            ] {
                assert!(
                    log.contains(&format!("{name} resume queued ({reason})")),
                    "{log}"
                );
            }
        }
    }
}

#[test]
fn scalar_c_imports_and_exports_match_the_reference_without_unwinding() {
    for coli in [false, true] {
        let compile = |rust: bool| {
            let mut command = Command::new(env!("CARGO_BIN_EXE_clust"));
            command
                .current_dir(env!("CARGO_MANIFEST_DIR"))
                .env("CLUST_SEMANTIC", "off")
                .env_remove("CLUST_PURO")
                .args([
                    "emit-llvm",
                    "tests/fixtures/system/scalar_abi.cl",
                    "--release",
                ]);
            if rust {
                command.arg("--by-rust-compile");
            }
            if coli {
                command.arg("--coli-only");
            }
            let output = command.output().unwrap();
            assert!(
                output.status.success(),
                "{}",
                String::from_utf8_lossy(&output.stderr)
            );
            String::from_utf8(output.stdout).unwrap()
        };
        let native = compile(false);
        let reference = compile(true);
        assert!(
            native == reference,
            "different scalar C ABI for coli={coli}"
        );
        for signature in [
            "define void @record(i32 %a0) nounwind {",
            "define i64 @adapter(i64 %a0) nounwind {",
            "call void @sink(i32 %a0) nounwind",
            "call i64 @transform(i64 %a0) nounwind",
        ] {
            assert!(native.contains(signature), "{signature}");
        }
    }
}
