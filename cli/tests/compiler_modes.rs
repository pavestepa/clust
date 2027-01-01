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
fn native_inherited_identity_needs_no_rust_source_backend() {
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
    for operation in ["check", "emit-llvm"] {
        let result = run(operation);
        assert!(
            result.status.success(),
            "{operation} {}",
            String::from_utf8_lossy(&result.stderr)
        );
    }
    let result = run("run");
    assert_eq!(result.status.code(), Some(14));
    assert_eq!(result.stdout, b"1\n9\n");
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
                    .env_remove("CLUST_PURO_MODELS")
                    .env_remove("CLUST_PURO_TRIALS")
                    .env_remove("CLUST_SEMANTIC_CACHE")
                    .env_remove("CLUST_COMPILER_TIMINGS");
                if let Some(stage) = stage {
                    cmd.env("CLUST_SEMANTIC", stage);
                }
                if stage == Some("off") {
                    // Rust lacks the native T1–T5 rules. Buffered streams exercise
                    // T2 on append_range even with semantic planning disabled.
                    cmd.env("CLUST_PURO_TRIALS", "");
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
            if path == "examples/clust_weak_identity/main.cl" {
                // Rust's source backend supports this program, its LLVM emitter
                // still rejects polymorphic targets. Check both run paths above.
                assert!(native.status.success(), "{case}");
                assert!(!native.stdout.is_empty(), "{case}");
                assert!(String::from_utf8_lossy(&rust.stderr).contains("native weak identity"));
                continue;
            }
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
        for name in ["next_read", "can_fault", "cleanup", "cycle", "calls_out"] {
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
            assert_eq!(marks, ["; clust.puro.resume.v1 @next_read"], "{log}");
        } else {
            assert!(marks.is_empty());
        }
        if mode != "off" {
            assert!(log.contains("next_read resume eligible"), "{log}");
            for (name, reason) in [
                ("cycle", "cycle or non-returning edge"),
                ("can_fault", "fault or unknown operation"),
                ("calls_out", "call"),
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

fn check_model_fixture(source: &str, check: impl Fn(usize, &str, &str)) {
    let dir = std::env::temp_dir().join(format!("clust-{source}-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let ir = dir.join("fixture.ll");
    let exe = dir.join("fixture");
    let compile = |mode: &str, stage: Option<&str>| {
        let mut cmd = Command::new(env!("CARGO_BIN_EXE_clust"));
        cmd.current_dir(env!("CARGO_MANIFEST_DIR"))
            .args([
                "emit-llvm",
                &format!("tests/fixtures/{source}.cl"),
                "--release",
            ])
            .env("CLUST_PURO", mode)
            .env_remove("CLUST_SEMANTIC")
            .env_remove("CLUST_PURO_MODELS")
            .env("CLUST_PURO_EXPLAIN", "1");
        if let Some(level) = stage {
            cmd.env("CLUST_PURO_MODELS", level);
        }
        let out = cmd.output().unwrap();
        let log = String::from_utf8_lossy(&out.stderr).into_owned();
        assert!(out.status.success(), "{log}");
        (out.stdout, log)
    };
    for mode in ["off", "analyze"] {
        let control = compile(mode, Some("0")).0;
        for level in [
            None,
            Some("10"),
            Some("11"),
            Some("12"),
            Some("13"),
            Some("14"),
            Some("15"),
        ] {
            assert!(control == compile(mode, level).0);
        }
    }
    for stage in 0..=15 {
        let (bytes, log) = compile("optimize", Some(&stage.to_string()));
        if stage == 13 {
            let default = compile("optimize", None);
            assert!(
                default.0 == bytes,
                "default IR differs from U13 for {source}"
            );
            assert_eq!(default.1, log, "default decisions differ for {source}");
        }
        assert!(!log.contains("using baseline"), "{log}");
        check(stage, &log, std::str::from_utf8(&bytes).unwrap());
        std::fs::write(&ir, bytes).unwrap();
        assert!(Command::new("clang")
            .args(["-O2", "-Wno-override-module"])
            .arg(&ir)
            .arg("-o")
            .arg(&exe)
            .status()
            .unwrap()
            .success());
        assert!(Command::new(&exe).status().unwrap().success());
    }
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn model_plans_are_cumulative_and_preserve_ownership() {
    let markers = [
        "Packet.replace M1 direct byte snapshot",
        "M2 unchanged field guard",
        "M3 scoped serialization loan",
        "M4 destination storage reuse",
        "M5 compact 3-field row mask",
    ];
    check_model_fixture("puro_models", |stage, log, _| {
        for (i, marker) in markers.iter().enumerate() {
            assert_eq!(log.contains(marker), stage > i, "{marker} at {stage}");
        }
        assert!(!log.contains("replace_and_mark M1"));
        assert_eq!(
            log.contains("import_bytes M1 direct byte import"),
            stage > 0
        );
        assert!(!log.contains("repeat_byte M1"));
    });
}

#[test]
fn scoped_model_bytes_require_a_closed_call_tree() {
    check_model_fixture("puro_lifetimes", |stage, log, ir| {
        let scoped = stage >= 6;
        assert_eq!(log.contains("scoped M6 scoped bytes"), scoped, "{log}");
        assert_eq!(log.contains("grow M6 scoped bytes"), scoped, "{log}");
        assert_eq!(log.contains("initialized M6 scoped bytes"), scoped, "{log}");
        for name in ["visible_capacity", "retained", "cycle", "Reader.mixed"] {
            assert!(!log.contains(&format!("{name} M6 ")), "{log}");
        }
        let count = if scoped { 3 } else { 0 };
        assert_eq!(log.matches(" M6 scoped bytes").count(), count, "{log}");
        assert_eq!(ir.matches(" = alloca i8, i64 256, align 16").count(), count);
        assert_eq!(ir.contains("scope.spill:"), scoped);
        assert_eq!(ir.contains("scope.assign:"), scoped);
    });
}

#[test]
fn scoped_ranges_literals_digit_pairs_and_owned_row_slots() {
    check_model_fixture("puro_collection", |stage, log, ir| {
        for (start, name) in [
            (7, "staged M7 scoped range"),
            (7, "growing M7 scoped range"),
            (8, "add M8 literal byte operations"),
            (9, "digits M9 decimal pair writer"),
            (10, "Entry M10 owned byte slots"),
        ] {
            assert_eq!(log.contains(name), stage >= start, "{name} at {stage}");
        }
        assert!(!log.contains("reject M7"));
        assert!(!log.contains("shifted M9"));
        assert_eq!(ir.contains("digits.finish:"), stage >= 9);
        assert_eq!(ir.contains("slots.release:"), stage >= 10);
        assert_eq!(ir.contains("slots.fallback:"), stage >= 10);
    });
}

#[test]
fn model_candidates_bind_only_to_proved_physical_operations() {
    check_model_fixture("puro_general", |stage, log, ir| {
        for (start, name) in [
            (11, "LIRA model candidates="),
            (11, "SEAL physical candidates="),
            (11, "Samples.replace M1 typed snapshot stride=4"),
            (11, "Samples.select M2 changed scalar field i16"),
            (11, "Samples M5 compact 2-field row mask"),
            (12, "builder M7 scoped range"),
            (13, "outer M8 literal byte operations"),
            (13, "digits32 M9 decimal pair writer"),
        ] {
            assert_eq!(log.contains(name), stage >= start, "{name} at {stage}");
        }
        let count = if stage >= 12 { 2 } else { 0 };
        assert_eq!(log.matches("independent M6 scoped bytes").count(), count);
        assert!(!log.contains("reject_sibling M6"));
        assert!(!log.contains("alternate M9"));
        assert!(!log.contains("Flags.replace M1"));
        assert_eq!(
            ir.contains("%model.bytes = mul i64 %model.n, 4"),
            stage >= 11
        );
        assert_eq!(ir.contains("%digits.extend = zext i32"), stage >= 13);
    });
}

#[test]
fn persistent_rows_can_grow_without_a_stack_lease() {
    check_model_fixture("puro_persistent", |stage, log, ir| {
        assert!(!log.contains(" M6 scoped bytes"), "{log}");
        assert!(!ir.contains(" = alloca i8, i64 256, align 16"));
        assert_eq!(
            log.contains("Stored M10 persistent byte slots"),
            stage >= 13
        );
        assert_eq!(ir.contains("slots.release:"), stage >= 13);
        assert_eq!(ir.contains("slots.drop:"), stage >= 13);
    });
}

#[test]
fn native_model_default_and_historical_overrides() {
    for release in [false, true] {
        let ir = |models: Option<&str>, semantic: Option<&str>, coli_only: bool| {
            let mut command = Command::new(env!("CARGO_BIN_EXE_clust"));
            command
                .current_dir(env!("CARGO_MANIFEST_DIR"))
                .args(["emit-llvm", "tests/fixtures/puro_general.cl"])
                .env_remove("CLUST_PURO")
                .env_remove("CLUST_PURO_MODELS")
                .env_remove("CLUST_SEMANTIC")
                .env_remove("CLUST_PURO_EXPLAIN");
            if let Some(level) = models {
                command.env("CLUST_PURO_MODELS", level);
            }
            if let Some(level) = semantic {
                command.env("CLUST_SEMANTIC", level);
            }
            if release {
                command.arg("--release");
            }
            if coli_only {
                command.arg("--coli-only");
            }
            let result = command.output().unwrap();
            assert!(
                result.status.success(),
                "{}",
                String::from_utf8_lossy(&result.stderr)
            );
            String::from_utf8(result.stdout).unwrap()
        };
        let default = ir(None, None, false);
        assert!(default.contains("%digits.extend = zext i32"));
        assert!(default == ir(Some("13"), Some("a8.4"), false));
        let baseline = ir(Some("0"), None, false);
        assert_ne!(
            default.contains("scope.assign:"),
            baseline.contains("scope.assign:")
        );
        for invalid in ["", "16", "01", "13x", "-1"] {
            assert!(baseline == ir(Some(invalid), None, false));
        }
        for previous in ["off", "a8.3"] {
            assert!(ir(None, Some(previous), false) == ir(Some("0"), Some(previous), false));
        }
        assert!(ir(None, None, true) == ir(Some("0"), None, true));
    }
}

#[test]
fn overwritten_snapshots_preserve_observations_and_cleanup() {
    check_model_fixture("puro_snapshots", |stage, log, ir| {
        assert_eq!(
            log.contains("overwrite M14 omit overwritten snapshot"),
            stage >= 14,
            "{log}"
        );
        assert_eq!(
            log.contains("overwrite_pair M14 omit overwritten snapshot"),
            stage >= 14,
            "{log}"
        );
        for name in ["observe", "branch", "retain", "observed_loader", "resource"] {
            assert!(
                !log.contains(&format!("{name} M14 omit overwritten snapshot")),
                "{log}"
            );
        }
        assert_eq!(ir.contains(".snapshot0("), stage >= 14);
    });
}

#[test]
fn unchanged_writeback_requires_the_same_row_and_unmodified_bytes() {
    check_model_fixture("puro_roundtrip", |stage, log, ir| {
        for name in ["toggle", "refresh"] {
            assert_eq!(
                log.contains(&format!("{name} M15 omit unchanged byte comparison")),
                stage >= 15,
                "{log}"
            );
        }
        assert_eq!(
            log.matches("M15 omit unchanged byte comparison").count(),
            if stage >= 15 { 2 } else { 0 },
            "{log}"
        );
        assert_eq!(
            log.contains("M15 writeback variants=1 call sites=2"),
            stage >= 15
        );
        assert_eq!(ir.contains("writeback_fallback"), stage >= 15);
        assert!(stage < 2 || ir.contains("call i32 @memcmp("));
    });
}

#[test]
fn overwritten_snapshots_reject_erased_base_views() {
    check_model_fixture("puro_snapshots_inherited", |_, log, ir| {
        assert!(!log.contains("M14 omit overwritten snapshot"));
        assert!(!ir.contains(".snapshot0("));
    });
}

#[test]
fn overwritten_snapshots_preserve_loader_bounds_faults() {
    check_snapshot_fault(
        "puro_snapshots",
        "var item = Record.new(0);",
        "var item = Record.new(1);",
        "overwrite M14 omit overwritten snapshot",
    );
}

#[test]
fn unchanged_writeback_preserves_checked_row_lookup() {
    check_snapshot_fault(
        "puro_roundtrip",
        "self.rows[item.key]",
        "self.rows[item.key - 1]",
        "toggle M15 omit unchanged byte comparison",
    );
}

fn check_snapshot_fault(fixture: &str, before: &str, after: &str, marker: &str) {
    let dir = std::env::temp_dir().join(format!("clust-{fixture}-fault-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let source = dir.join("fault.cl");
    let text = std::fs::read_to_string(
        std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join(format!("tests/fixtures/{fixture}.cl")),
    )
    .unwrap();
    assert!(text.contains(before));
    std::fs::write(&source, text.replace(before, after)).unwrap();
    let ir = dir.join("fault.ll");
    let exe = dir.join("fault");
    let mut baseline: Option<Output> = None;
    for level in ["13", "14", "15"] {
        let compiled = Command::new(env!("CARGO_BIN_EXE_clust"))
            .args([
                "emit-llvm",
                source.to_str().unwrap(),
                "--release",
                "--overflow-checks=on",
            ])
            .env("CLUST_PURO", "optimize")
            .env("CLUST_PURO_MODELS", level)
            .env_remove("CLUST_SEMANTIC")
            .env("CLUST_PURO_EXPLAIN", "1")
            .output()
            .unwrap();
        assert!(
            compiled.status.success(),
            "{}",
            String::from_utf8_lossy(&compiled.stderr)
        );
        if level == "15" {
            assert!(String::from_utf8_lossy(&compiled.stderr).contains(marker));
        }
        std::fs::write(&ir, compiled.stdout).unwrap();
        assert!(Command::new("clang")
            .args(["-O2", "-Wno-override-module"])
            .arg(&ir)
            .arg("-o")
            .arg(&exe)
            .status()
            .unwrap()
            .success());
        let result = Command::new(&exe).output().unwrap();
        assert_eq!(result.status.code(), Some(101));
        if let Some(first) = &baseline {
            assert_eq!(first.stdout, result.stdout);
            assert_eq!(first.stderr, result.stderr);
        } else {
            baseline = Some(result);
        }
    }
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn check_and_build_report_the_same_unsupported_lowering() {
    for case in ["file_read", "file_write", "tcp_echo"] {
        let run = |op: &str| {
            Command::new(env!("CARGO_BIN_EXE_clust"))
                .current_dir(env!("CARGO_MANIFEST_DIR"))
                .env_remove("CLUST_RUNTIME")
                .args([op, &format!("../examples/{case}/main.cl")])
                .output()
                .unwrap()
        };
        let supported = Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(env!("CARGO_MANIFEST_DIR"))
            .env("CLUST_RUNTIME", "clust")
            .args(["check", &format!("../examples/{case}/main.cl")])
            .output()
            .unwrap();
        assert!(supported.status.success(), "{case}");
        let checked = run("check");
        let built = run("build");
        assert!(!checked.status.success(), "{case}");
        assert_eq!(checked.status, built.status, "{case}");
        assert_eq!(checked.stderr, built.stderr, "{case}");
        assert!(
            String::from_utf8_lossy(&checked.stderr).contains("nested continuation frame"),
            "{case}"
        );
    }
}
