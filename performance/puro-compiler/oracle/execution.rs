//! Use the two existing interpreters as independent execution controls.
use clust_core::{check::check_verified, hir::Value, interpret, mir};
use clust_frontend::modules::load_application;
use clust_semantics::OverflowChecks;
use std::path::Path;

fn main() {
    for path in std::env::args().skip(1) {
        let loaded = load_application(Path::new(&path), "probe");
        assert!(loaded.diagnostics.is_empty(), "{:?}", loaded.diagnostics);
        let (hir, verified) = check_verified(&loaded.module.unwrap()).unwrap();
        let cfg = verified.program();
        for checks in [OverflowChecks::Checked, OverflowChecks::Wrapping] {
            let a = interpret::execute(&hir, hir.main.unwrap(), vec![], checks, 100000).unwrap();
            let b =
                mir::interpret::execute(cfg, cfg.main.unwrap(), vec![], checks, 100000).unwrap();
            assert_eq!(a, b);
            let Value::Integer(n) = a else {
                panic!("expected an integer result")
            };
            println!("{}", n.signed_value().unwrap());
        }
    }
}
