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
