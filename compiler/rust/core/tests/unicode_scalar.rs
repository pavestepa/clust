use clust_core::{check::check, hir::Value, interpret, mir};
use clust_frontend::modules::load_application;
use clust_semantics::OverflowChecks;
use std::path::Path;

#[test]
fn scalar_boundaries_match_in_both_interpreters() {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../performance/puro-compiler/fixtures/scalars.cl");
    let loaded = load_application(&path, "app");
    assert!(loaded.diagnostics.is_empty(), "{:?}", loaded.diagnostics);
    let hir = check(&loaded.module.unwrap()).unwrap();
    let cfg = mir::lower(&hir);
    for mode in [OverflowChecks::Checked, OverflowChecks::Wrapping] {
        let expected = interpret::execute(&hir, hir.main.unwrap(), vec![], mode, 1000000).unwrap();
        let actual =
            mir::interpret::execute(&cfg, cfg.main.unwrap(), vec![], mode, 1000000).unwrap();
        assert_eq!(expected, actual);
        let Value::Integer(code) = actual else {
            panic!()
        };
        assert_eq!(code.bits(), 0);
    }
}
