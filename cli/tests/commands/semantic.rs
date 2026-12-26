use super::*;

fn emit(p: &Project, stage: &str, mode: &str) -> Output {
    Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&p.0)
        .env("CLUST_SEMANTIC", stage)
        .env("CLUST_PURO", mode)
        .env("CLUST_PURO_EXPLAIN", "1")
        .env_remove("CLUST_PURO_TRIALS")
        .args(["emit-llvm", "main.cl", "--release", "--overflow-checks=on"])
        .output()
        .unwrap()
}

#[test]
fn summary_tracks_normal_cycles_without_changing_ir() {
    let p = Project::new(
        "fn main():i32 { var a:i32 = 0; while a < 4 { if a == 2 { a += 1; } a += 1; } return a; }",
    );
    let base = emit(&p, "off", "optimize");
    let summary = emit(&p, "s0", "optimize");
    assert!(base.status.success() && summary.status.success());
    assert_eq!(base.stdout, summary.stdout);
    let explanation = String::from_utf8_lossy(&summary.stderr);
    assert!(
        explanation.contains("SEM S0 main result=i32 cycles=1 branches=2"),
        "{explanation}"
    );
    assert!(!String::from_utf8_lossy(&emit(&p, "s0", "off").stderr).contains("SEM S0"));
    assert!(!emit(&p, "invalid", "optimize").status.success());
}

#[test]
fn planning_cannot_erase_a_source_error() {
    let p = Project::new("fn main():i32 { let n = 1; n += 1; return 0; }");
    let base = emit(&p, "off", "optimize");
    let attempt = emit(&p, "s0", "optimize");
    assert!(!base.status.success());
    assert_eq!(base.status, attempt.status);
    assert_eq!(base.stderr, attempt.stderr);
}

fn plan(p: &Project, stage: &str) -> String {
    let output = emit(p, stage, "optimize");
    let log = String::from_utf8(output.stderr).unwrap();
    assert!(
        output.status.success() && !log.contains("emission fallback"),
        "{log}"
    );
    log
}

fn kernel(name: &str) -> String {
    let source = include_str!("../../../performance/universality/kernels.cl");
    let start = source
        .find(&format!("pub extern \"C\" fn {name}("))
        .unwrap();
    let end = source[start..].find("\n}").unwrap();
    format!(
        "use core.bytes.appendRange;\n{}",
        &source[start..start + end + 2]
    )
}

#[test]
fn recurrence_uses_operands_and_declines_different_programs() {
    let source = kernel("world").replace("world(", "motion(");
    let sample = source.replace("tick < 32", "tick < 7");
    let p = Project::new(&sample);
    let explanation = plan(&p, "s1");
    assert!(
        explanation.contains("independent byte recurrence ticks=7"),
        "{explanation}"
    );
    assert!(!plan(&p, "s0").contains("SEM S1"));
    assert_eq!(
        emit(&p, "s1", "analyze").stdout,
        emit(&p, "off", "analyze").stdout
    );
    for changed in [
        source.replace("& 255", "& 127"),
        source.replace("tick < 32", "tick < 256"),
        source.replace("n + i", "i + 1"),
        source.replace("tick += 1;", "assert(x.at(0) == 1); tick += 1;"),
        source.replace("j + 1", "j + 2"),
        source.replace("i += 1;", "i += 2;"),
    ] {
        let q = Project::new(&changed);
        assert!(!plan(&q, "s1").contains("SEM S1"), "{changed}");
        assert_eq!(
            emit(&q, "s1", "optimize").stdout,
            emit(&q, "off", "optimize").stdout
        );
    }
}

fn record_source() -> String {
    let kernels = include_str!("../../../performance/universality/kernels.cl");
    let log = include_str!("../../../performance/logquery/main.cl");
    let a = log.find("fn locate(").unwrap();
    let b = log.find("// A value above").unwrap();
    let c = kernels.find("fn logMatch(").unwrap();
    let d = kernels.find("// Packed component").unwrap();
    format!(
        "use core.bytes.{{appendRange,matchText}};\n{}\n{}",
        &log[a..b],
        &kernels[c..d]
    )
}

#[test]
fn record_plan_checks_the_literal_delimiter_and_both_helpers() {
    let source = record_source()
        .replace("ERROR", "ECHO")
        .replace("containsError", "hasWord");
    let p = Project::new(&source);
    let explanation = plan(&p, "s2");
    assert!(
        explanation.contains("count matching records delimiter=10 token-bytes=4"),
        "{explanation}"
    );
    assert!(!plan(&p, "s1").contains("SEM S2"));
    for changed in [
        source.replace("ECHO", "EXIT\\n"),
        source.replace("ECHO", "INFO"),
        source.replace("i + 1, 69", "i + 2, 69"),
        source.replace("count += 1", "count += 2"),
        source.replace(
            "return hasWord(row);",
            "assert(n < 5); return hasWord(row);",
        ),
    ] {
        let q = Project::new(&changed);
        assert!(!plan(&q, "s2").contains("SEM S2"), "{changed}");
    }
}

#[test]
#[cfg(target_arch = "aarch64")]
fn vector_suffix_keeps_the_short_input_and_checked_paths() {
    let source = r#"
        fn fold(data:Array<u8>):u64 {
            var total:u64=0;
            var i:usize=0;
            while i<data.len() { total+=data.at(i) as u64; i+=1; }
            return total;
        }
        fn main():i32 {
            var values:Array<u8>=[];
            var i:usize=0;
            while i<=130 {
                assert(fold(values)==(i as u64)*255);
                values.push(255);
                i+=1;
            }
            return 0;
        }"#;
    let p = Project::new(source);
    let ir = emit(&p, "s3", "optimize");
    let text = String::from_utf8_lossy(&ir.stdout);
    assert!(text.contains("%v.masked") && text.contains("%sum.bound"));
    assert!(!plan(&p, "s2").contains("SEM S3"));
    let run = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&p.0)
        .env("CLUST_SEMANTIC", "s3")
        .args(["run", "main.cl", "--release"])
        .output()
        .unwrap();
    assert!(
        run.status.success(),
        "{}",
        String::from_utf8_lossy(&run.stderr)
    );
}

fn table_source() -> String {
    kernel("kv").replace("use core.bytes.appendRange;", "use core.bytes.appendZeros;")
}

#[test]
fn dense_table_requires_closed_updates_and_a_proven_domain() {
    let source = table_source();
    let p = Project::new(&source);
    assert!(plan(&p, "s4").contains("dense byte table"));
    assert!(!plan(&p, "s3").contains("SEM S4"));
    for changed in [
        source.replace("& 15", "& 31"),
        source.replace("4096", "4095"),
        source.replace("i += 4;", "rows.push(0); i += 4;"),
        source.replace(
            "appendZeros(rows, 4096);",
            "if data.len() > 0 { appendZeros(rows, 4096); }",
        ),
    ] {
        let q = Project::new(&changed);
        assert!(!plan(&q, "s4").contains("SEM S4"), "{changed}");
    }
}

#[test]
fn incremental_plan_requires_the_complete_observer_and_known_writers() {
    let source = include_str!("../../../performance/universality/incremental.cl");
    let p = Project::new(&source.replace("sumRows", "inspect"));
    assert!(plan(&p, "s5").contains("incremental sum"));
    assert!(!plan(&p, "s4").contains("SEM S5"));
    for changed in [
        source.replace("0;\n    var i:", "1;\n    var i:"),
        source.replace("i += 1;", "i += 2;"),
        source.replace("return total;", "assert(total < 5000); return total;"),
        source.replace("i += 3;", "rows.push(0); i += 3;"),
        source.replace("& 15", "& 127"),
    ] {
        let q = Project::new(&changed);
        assert!(!plan(&q, "s5").contains("SEM S5"), "{changed}");
    }
}

#[test]
fn schedule_selection_keeps_a_portable_equivalent_for_changed_ticks() {
    let source = kernel("world").replace("tick < 32", "tick < 7");
    let p = Project::new(&source);
    let result = emit(&p, "s6", "optimize");
    let explain = String::from_utf8_lossy(&result.stderr);
    assert!(
        result.status.success() && explain.contains("SEM S6 weighted fold"),
        "{explain}"
    );
    let portable = Command::new(env!("CARGO_BIN_EXE_clust"))
        .current_dir(&p.0)
        .env("CLUST_SEMANTIC", "s6")
        .env("CLUST_SEMANTIC_PORTABLE", "1")
        .env("CLUST_PURO", "optimize")
        .env("CLUST_PURO_EXPLAIN", "1")
        .env_remove("CLUST_PURO_TRIALS")
        .args(["emit-llvm", "main.cl", "--release", "--overflow-checks=on"])
        .output()
        .unwrap();
    assert!(portable.status.success());
    assert!(String::from_utf8_lossy(&portable.stderr).contains("selected=portable16"));
    assert_eq!(portable.stdout, emit(&p, "s1", "optimize").stdout);
    if explain.contains("selected=udot256") {
        assert!(String::from_utf8_lossy(&result.stdout).contains("llvm.aarch64.neon.udot"));
    } else {
        assert_eq!(portable.stdout, result.stdout);
    }
    let invalid = Project::new(&source.replace("j + 1", "j + 3"));
    assert!(!plan(&invalid, "s6").contains("SEM S6 weighted fold"));
}
