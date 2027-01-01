use super::*;

#[test]
fn application_semantics_examples_run_with_default_settings() {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("..");
    for name in ["application_semantics", "linked_tasks"] {
        let source = fs::read_to_string(root.join(format!("examples/{name}/main.cl"))).unwrap();
        let documented = root.join(format!("docs/target-examples/{name}.cl"));
        assert_eq!(source, fs::read_to_string(documented).unwrap(), "{name}");
        let project = Project::new(&source);
        for operation in ["check", "emit-llvm", "build", "run"] {
            let mut command = Command::new(env!("CARGO_BIN_EXE_clust"));
            command
                .current_dir(&project.0)
                .env_remove("CLUST_PURO")
                .env_remove("CLUST_PURO_MODELS")
                .env_remove("CLUST_SEMANTIC")
                .env_remove("CLUST_RUNTIME")
                .args([operation, "main.cl"]);
            if operation == "build" {
                command.args(["-o", "app"]);
            }
            let result = command.output().unwrap();
            assert!(
                result.status.success(),
                "{name}: {operation}: {}",
                String::from_utf8_lossy(&result.stderr)
            );
            if operation == "emit-llvm" {
                assert!(!result.stdout.is_empty());
            }
        }
        assert!(Command::new(project.0.join("app"))
            .status()
            .unwrap()
            .success());
    }
}

#[test]
fn published_examples_and_benchmarks_use_current_clust_syntax() {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("..");
    let examples = fs::read_dir(root.join("examples"))
        .unwrap()
        .map(|entry| entry.unwrap().path().join("main.cl"))
        .filter(|path| path.is_file());
    let benches = fs::read_dir(root.join("performance/bench"))
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "cl"));
    for source in examples.chain(benches) {
        let mut command = Command::new(env!("CARGO_BIN_EXE_clust"));
        // Check the three asynchronous I/O examples with the runtime that
        // supports their nested continuation frames.
        if matches!(
            source
                .parent()
                .and_then(|p| p.file_name())
                .and_then(|p| p.to_str()),
            Some("file_read" | "file_write" | "tcp_echo")
        ) {
            command.env("CLUST_RUNTIME", "clust");
        }
        let output = command.arg("check").arg(&source).output().unwrap();
        assert!(
            output.status.success(),
            "{}: {}",
            source.display(),
            String::from_utf8_lossy(&output.stderr)
        );
    }
}

#[test]
fn obsolete_source_syntax_has_no_cli_mode() {
    let project = Project::new("class C { constructor() {} }");
    for command in ["syntax", "check", "eval", "emit-rust", "build", "run"] {
        let result = project.run(&[command, "main.cl"]);
        assert!(!result.status.success());
        assert!(String::from_utf8_lossy(&result.stderr).contains("E0200"));
    }
    let result = project.run(&["check", "main.cl", "--experimental"]);
    assert!(String::from_utf8_lossy(&result.stderr).contains("unknown option"));
}

#[test]
fn commands_load_imports_and_report_original_locations() {
    let project =
        Project::new("mod lib;use crate.lib.{answer};\nfn main(): i32 {return answer();}");
    fs::write(
        project.0.join("lib.cl"),
        "pub fn answer(): i32 {return 42;}",
    )
    .unwrap();
    assert!(project.run(&["check", "main.cl"]).status.success());
    let result = project.run(&["eval", "main.cl"]);
    assert!(result.status.success());
    assert!(String::from_utf8_lossy(&result.stdout).contains("42"));
    fs::write(
        project.0.join("lib.cl"),
        "pub fn answer(): i32 {\nreturn true;\n}",
    )
    .unwrap();
    let result = project.run(&["check", "main.cl"]);
    assert!(!result.status.success());
    assert!(String::from_utf8_lossy(&result.stderr).contains("lib.cl:2:"));
}

#[test]
fn build_emits_host_object_without_overwriting_imported_sources() {
    let project =
        Project::new("mod lib;use crate.lib.{answer};\nfn main(): i32 {return answer();}");
    fs::write(
        project.0.join("lib.cl"),
        "pub fn answer(): i32 {return 42;}",
    )
    .unwrap();
    let result = project.run(&["build", "main.cl", "--emit=object", "-o", "main.o"]);
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert!(fs::metadata(project.0.join("main.o")).unwrap().len() > 0);
    for output in ["main.cl", "lib.cl"] {
        let result = project.run(&["build", "main.cl", "--emit=object", "-o", output]);
        assert!(!result.status.success());
        assert!(String::from_utf8_lossy(&result.stderr).contains("overwrite source"));
    }
}

#[test]
fn release_overflow_policy_can_be_overridden() {
    let project = Project::new("fn main(): i32 {let x:i8=127;return (x+1) as i32;}");
    assert!(!project.run(&["eval", "main.cl"]).status.success());
    assert!(project
        .run(&["eval", "main.cl", "--release", "--overflow-checks=off"])
        .status
        .success());
    assert!(!project
        .run(&["eval", "main.cl", "--release", "--overflow-checks=on"])
        .status
        .success());
}

#[test]
fn scalar_llvm_emission_and_native_builds_respect_overflow_modes() {
    let project = Project::new("fn main(): i32 {let x:i8=127;return (x+1) as i32;}");
    let source = project.run(&["emit-rust", "main.cl"]);
    assert!(source.status.success());
    assert!(String::from_utf8_lossy(&source.stdout).contains("fn main()"));
    assert!(project.run(&["emit-llvm", "main.cl"]).status.success());
    for (options, expected) in [
        (vec!["build", "main.cl", "-o", "program"], 101),
        (
            vec![
                "build",
                "main.cl",
                "--release",
                "--overflow-checks=off",
                "-o",
                "program",
            ],
            128,
        ),
        (
            vec![
                "build",
                "main.cl",
                "--release",
                "--overflow-checks=on",
                "-o",
                "program",
            ],
            101,
        ),
    ] {
        let built = project.run(&options);
        assert!(
            built.status.success(),
            "{}",
            String::from_utf8_lossy(&built.stderr)
        );
        let result = Command::new(project.0.join("program")).output().unwrap();
        assert_eq!(result.status.code(), Some(expected));
    }
}

#[test]
fn failed_llvm_compilation_preserves_existing_output() {
    let project = Project::new("fn main(): i32 {return 0;}");
    fs::write(project.0.join("program"), "previous output").unwrap();
    let output = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .args(["build", "main.cl", "-o", "program"])
        .env("CLUST_CLANG", project.0.join("missing-clang"))
        .output()
        .unwrap();
    assert!(!output.status.success());
    assert!(String::from_utf8_lossy(&output.stderr).contains("cannot start LLVM compiler driver"));
    assert_eq!(
        fs::read_to_string(project.0.join("program")).unwrap(),
        "previous output"
    );
    assert!(!fs::read_dir(&project.0).unwrap().any(|entry| entry
        .unwrap()
        .file_name()
        .to_string_lossy()
        .starts_with(".clust-")));
}

#[test]
fn c_host_links_llvm_archive_without_rustc() {
    let project = Project::new("pub extern \"C\" fn twice(n:i32):i32 {return n+n;}");
    let build = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .args(["build", "main.cl", "--emit=staticlib", "-o", "libclust.a"])
        .output()
        .unwrap();
    assert!(
        build.status.success(),
        "{}",
        String::from_utf8_lossy(&build.stderr)
    );
    fs::write(
        project.0.join("host.c"),
        "extern int twice(int); int main(void){ return twice(21); }",
    )
    .unwrap();
    let link = Command::new("cc")
        .current_dir(&project.0)
        .args(["host.c", "libclust.a", "-o", "host"])
        .output()
        .unwrap();
    assert!(
        link.status.success(),
        "{}",
        String::from_utf8_lossy(&link.stderr)
    );
    assert_eq!(
        Command::new(project.0.join("host"))
            .status()
            .unwrap()
            .code(),
        Some(42)
    );
}

#[test]
fn readonly_string_uses_static_bytes_through_a_function_call() {
    let project = Project::new(
        "use core.string.{String};
         fn read(value:String):i32 {return (value.at(0) as i32)+(value.len() as i32);}
         fn main():i32 {let value=String.new(\"abc\");return read(value);}",
    );
    let run = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    assert_eq!(
        run.status.code(),
        Some(100),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
}

#[test]
fn llvm_drops_a_moved_resource_on_early_return_and_nested_failure() {
    for (input, expected) in [(1, 7), (i32::MAX, 101)] {
        let source = format!(
            "class Item {{n:u8; new() {{self.n=65;}} drop() {{write_byte(self.n);}}}}
             fn add(n:i32):i32 {{return n+1;}}
             fn main():i32 {{let x=Item.new();let y=x;let n=add({input});if n==2 {{return 7;}}return 1;}}"
        );
        let project = Project::new(&source);
        let result = Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&project.0)
            .env("CLUST_RUSTC", project.0.join("missing-rustc"))
            .args(["run", "main.cl"])
            .output()
            .unwrap();
        assert_eq!(
            result.status.code(),
            Some(expected),
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
        assert_eq!(result.stdout, b"A");
    }
}

#[test]
fn llvm_reuses_resource_storage_after_each_loop_iteration() {
    let project = Project::new(
        "class Item {n:u8; new() {self.n=65;} drop() {write_byte(self.n);}}
         fn main():i32 {var n=0;while n<3 {let item=Item.new();n=n+1;}return n;}",
    );
    let result = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    assert_eq!(
        result.status.code(),
        Some(3),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert_eq!(result.stdout, b"AAA");
}

#[test]
fn llvm_transfers_resource_through_factory_returns() {
    let project = Project::new(
        "class Item {n:u8; new() {self.n=65;} drop() {write_byte(self.n);}}
         fn relay():Item {return Item.new();}
         fn make():Item {return relay();}
         fn main():i32 {let x=make();return 7;}",
    );
    let result = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    assert_eq!(
        result.status.code(),
        Some(7),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert_eq!(result.stdout, b"A");
}

#[test]
fn llvm_projects_nested_tuple_and_array_values() {
    let project = Project::new(
        "fn pair(x:i32):(i32,{i32;2}) {return (x,{x,x+1});}
         fn main():i32 {var p=pair(20);p.1[0]+=2;return p.0+p.1[0];}",
    );
    let result = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    assert_eq!(
        result.status.code(),
        Some(42),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
}

#[test]
fn llvm_forwards_a_borrowed_class_result() {
    let project = Project::new(
        "class Item {pub n:i32; new(n:i32) {self.n=n;}}
         fn relay(value:Item):Item {return value;}
         fn forward(value:Item):Item {return relay(value);}
         fn main():i32 {let item=Item.new(42);return forward(item).n;}",
    );
    let result = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&project.0)
        .env("CLUST_RUSTC", project.0.join("missing-rustc"))
        .args(["run", "main.cl"])
        .output()
        .unwrap();
    assert_eq!(
        result.status.code(),
        Some(42),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
}

#[test]
fn llvm_drops_multiple_resources_in_scope_and_initialization_order() {
    for (exit, expected) in [("return 7;", 7), ("return 1/0;", 101)] {
        let source = format!(
            "class Item {{n:u8; new(n:u8) {{self.n=n;}} drop() {{write_byte(self.n);}}}}
             fn main():i32 {{let a=Item.new(65);let b=Item.new(66);
                 if true {{let c=Item.new(67);{exit}}}return 0;}}"
        );
        let project = Project::new(&source);
        let result = Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&project.0)
            .env("CLUST_RUSTC", project.0.join("missing-rustc"))
            .args(["run", "main.cl"])
            .output()
            .unwrap();
        assert_eq!(
            result.status.code(),
            Some(expected),
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
        assert_eq!(result.stdout, b"CBA");
    }
}

#[test]
fn llvm_finishes_cleanup_after_one_destructor_faults() {
    let project = Project::new(
        "class Item {n:u8; new(n:u8) {self.n=n;}
            drop() {write_byte(self.n);if self.n==66 {let failure=1/0;}}}
         fn main():i32 {let a=Item.new(65);if true {let b=Item.new(66);}return 0;}",
    );
    for command in ["eval", "run"] {
        let result = Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&project.0)
            .env("CLUST_RUSTC", project.0.join("missing-rustc"))
            .args([command, "main.cl"])
            .output()
            .unwrap();
        assert!(!result.status.success());
        assert_eq!(
            result.stdout,
            b"BA",
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
    }
}

#[test]
fn llvm_replacement_matches_mir_when_the_old_resource_faults() {
    for (old, status, bytes) in [(65, 7, b"ACB"), (70, 101, b"FCB")] {
        let project = Project::new(&format!(
            "class Item {{n:u8; new(n:u8) {{self.n=n;}} drop() {{write_byte(self.n);if self.n==70 {{let failure=1/0;}}}}}}
             fn main():i32 {{var a=Item.new({old});let b=Item.new(66);a=Item.new(67);return 7;}}"
        ));
        for command in ["eval", "run"] {
            let result = Command::new(env!("CARGO_BIN_EXE_clust"))
                .current_dir(&project.0)
                .env("CLUST_RUSTC", project.0.join("missing-rustc"))
                .args([command, "main.cl"])
                .output()
                .unwrap();
            if command == "run" {
                assert_eq!(
                    result.status.code(),
                    Some(status),
                    "{}",
                    String::from_utf8_lossy(&result.stderr)
                );
            }
            let output = if command == "eval" && status == 7 {
                result
                    .stdout
                    .strip_suffix(b"Integer(Integer { ty: I32, raw: 7 })\n")
                    .unwrap()
            } else {
                &result.stdout
            };
            assert_eq!(output, bytes, "{}", String::from_utf8_lossy(&result.stderr));
        }
    }
}

#[test]
fn llvm_runs_function_values_plain_enums_and_class_identity_examples() {
    let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../examples");
    for (example, expected) in [
        ("function_values", 7),
        ("borrowed_callables", 14),
        ("borrowed_storage_write", 10),
        ("clust_results", 7),
        ("classes", 18),
        ("ffi", 7),
        ("destructors", 0),
        ("clust_vec", 9),
        ("clust_string", 0),
        ("clust_weak", 7),
        ("clust_generic_dynamic", 10),
        ("clust_closures", 7),
    ] {
        let result = Command::new(env!("CARGO_BIN_EXE_clust"))
            .env("CLUST_RUSTC", root.join("missing-rustc"))
            .arg("run")
            .arg(root.join(example).join("main.cl"))
            .output()
            .unwrap();
        assert_eq!(
            result.status.code(),
            Some(expected),
            "{example}: {}",
            String::from_utf8_lossy(&result.stderr)
        );
    }
}

#[test]
fn periodic_reductions_preserve_tails_and_strides() {
    for (start, end, step, period) in [(0, 0, 1, 6), (0, 2, 1, 6), (1, 39, 2, 3), (2, 53, 3, 2)] {
        let project = Project::new(&format!(
            "fn main():i32 {{
                let data=[3,1,7,2,9,4];
                var s:i64=11; var i:usize={start};
                while i<{end} {{ s+=data[i%6] as i64; i+={step}; }}
                return (s%251) as i32;
            }}"
        ));
        let expected = (start..end)
            .step_by(step)
            .fold(11, |s, i| s + [3, 1, 7, 2, 9, 4][i % 6]);
        let ir = project.run(&["emit-llvm", "main.cl", "--release", "--overflow-checks=off"]);
        let text = String::from_utf8_lossy(&ir.stdout);
        assert!(
            text.contains(&format!("llvm.loop.unroll.count\", i32 {period}")),
            "{}",
            String::from_utf8_lossy(&ir.stderr)
        );
        let result = project.run(&["run", "main.cl", "--release", "--overflow-checks=off"]);
        assert_eq!(
            result.status.code(),
            Some(expected % 251),
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
    }
}

#[test]
fn scaled_array_updates_preserve_checked_arithmetic_and_bounds() {
    for (factor, length, checked, expected) in [
        (5, 7, false, 0),
        (6, 7, false, 0),
        (5, 7, true, 101),
        (5, 3, false, 101),
    ] {
        let project = Project::new(&format!(
            "fn update(var a:Array<i64>,b:Array<i64>) {{
                var i:usize=0;let n=a.len();
                while i<n {{ let v=a[i]+b[i]*{factor};a[i]=v;i+=1; }}
            }}
            fn main():i32 {{
                var a:Array<i64> = [];var b:Array<i64> = [];
                var i:usize=0;while i<7 {{ a.push(i as i64);i+=1; }}
                i=0;while i<{length} {{ b.push(4611686018427387905);i+=1; }}
                update(a,b);
                i=0;while i<7 {{println(a[i]);i+=1;}}
                return 0;
            }}"
        ));
        let mode = if checked {
            "--overflow-checks=on"
        } else {
            "--overflow-checks=off"
        };
        let ir = project.run(&["emit-llvm", "main.cl", "--release", mode]);
        assert!(
            ir.status.success(),
            "{}",
            String::from_utf8_lossy(&ir.stderr)
        );
        assert_eq!(
            String::from_utf8_lossy(&ir.stdout).contains("llvm.loop.vectorize.width"),
            cfg!(target_arch = "aarch64") && !checked && factor == 5
        );
        let result = Command::new(env!("CARGO_BIN_EXE_clust"))
            .current_dir(&project.0)
            .env("CLUST_RUSTC", project.0.join("missing-rustc"))
            .env("CLUST_CARGO", project.0.join("missing-cargo"))
            .args(["run", "main.cl", "--release", mode])
            .output()
            .unwrap();
        assert_eq!(
            result.status.code(),
            Some(expected),
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
        if expected == 0 {
            let values = (0..7)
                .map(|i| {
                    format!(
                        "{}\n",
                        4611686018427387905i64.wrapping_mul(factor).wrapping_add(i)
                    )
                })
                .collect::<String>();
            assert_eq!(result.stdout, values.as_bytes());
        }
    }
}

#[test]
fn readonly_array_descriptors_support_aliases_and_independent_bounds() {
    let source = r#"
        fn dot(a:Array<i64>,b:Array<i64>):i64 {
            var total:i64=0;var i:usize=0;
            while i<a.len() {total+=a[i]*b[i];i+=1;}
            return total;
        }
        fn main():i32 {
            var a:Array<i64> = [];var b:Array<i64> = [];
            println(dot(a,a));
            var i:usize=0;
            while i<19 {a.push(i as i64);i+=1;}
            println(dot(a,a));
            return 0;
        }
    "#;
    let project = Project::new(source);
    let ir = project.run(&["emit-llvm", "main.cl", "--release", "--overflow-checks=off"]);
    assert!(
        ir.status.success(),
        "{}",
        String::from_utf8_lossy(&ir.stderr)
    );
    let text = String::from_utf8_lossy(&ir.stdout);
    assert_eq!(text.matches(" = load i64, ptr %vec.lenp").count(), 2);
    assert_eq!(
        text.contains("llvm.loop.interleave.count\", i32 8"),
        cfg!(target_arch = "aarch64")
    );
    let args = ["run", "main.cl", "--release", "--overflow-checks=off"];
    let result = project.run(&args);
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert_eq!(result.stdout, b"0\n2109\n");
    fs::write(
        project.0.join("main.cl"),
        source.replace("return 0;", "return dot(a,b) as i32;"),
    )
    .unwrap();
    let result = project.run(&args);
    assert_eq!(
        result.status.code(),
        Some(101),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    assert!(String::from_utf8_lossy(&result.stderr).contains("main.cl:4:"));
}

#[test]
fn array_growth_keeps_descriptor_reads_after_mutation() {
    let project = Project::new(
        r#"
        fn append(var a:Array<i64>):usize {
            let before=a.len();
            a.push(7);
            return a.len()-before;
        }
        fn main():i32 {
            var a:Array<i64> = [];
            return append(a) as i32;
        }
    "#,
    );
    let ir = project.run(&["emit-llvm", "main.cl", "--release"]);
    assert!(
        ir.status.success(),
        "{}",
        String::from_utf8_lossy(&ir.stderr)
    );
    assert!(!String::from_utf8_lossy(&ir.stdout).contains("%vec.lenp"));
    let result = project.run(&["run", "main.cl", "--release"]);
    assert_eq!(
        result.status.code(),
        Some(1),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
}

#[test]
fn llvm_objects_defer_runtime_selection_until_link() {
    let source = include_str!("../fixtures/system/leaf.cl");
    let project = Project::new(source);
    for reference in [false, true] {
        let build = |args: &[&str]| {
            let mut command = Command::new(env!("CARGO_BIN_EXE_clust"));
            if reference {
                command.arg("--by-rust-compile");
            }
            command
                .current_dir(&project.0)
                .env("CLUST_RUNTIME_LIB", project.0.join("missing.a"))
                .args(["build", "main.cl"])
                .args(args)
                .output()
                .unwrap()
        };
        fs::write(project.0.join("main.cl"), source).unwrap();
        for (kind, file) in [("--emit=object", "app.o"), ("--emit=staticlib", "app.a")] {
            let result = build(&[kind, "-o", file]);
            assert!(
                result.status.success(),
                "{}",
                String::from_utf8_lossy(&result.stderr)
            );
            let artifact = project.0.join(file);
            assert!(fs::metadata(&artifact).unwrap().len() > 0);
            fs::remove_file(artifact).unwrap();
        }
        let result = build(&["-o", "app"]);
        assert!(!result.status.success());
        assert!(String::from_utf8_lossy(&result.stderr).contains("missing prebuilt"));
        fs::write(
            project.0.join("main.cl"),
            "fn main():async i32 {yield_now();return 0;}",
        )
        .unwrap();
        for kind in ["--emit=object", "--emit=staticlib"] {
            let result = build(&[kind, "-o", "artifact"]);
            assert!(
                result.status.success(),
                "{}",
                String::from_utf8_lossy(&result.stderr)
            );
            let artifact = project.0.join("artifact");
            assert!(fs::metadata(&artifact).unwrap().len() > 0);
            fs::remove_file(artifact).unwrap();
        }
    }
}
