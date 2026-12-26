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
