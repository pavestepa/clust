//! Infer ownership boundaries before publishing semantic MIR. The temporary
//! control-flow graph is private to this pass and may contain provisional loans.
use super::super::{lower, returns, storage_writes};
use crate::hir;
use clust_frontend::source::Diagnostic;
use std::time::Instant;

pub(crate) struct Contracts {
    pub views: Vec<Option<returns::Contract>>,
    pub storage: Vec<returns::StorageContract>,
    pub writes: Vec<storage_writes::Contract>,
}

pub(crate) fn infer(
    program: &hir::Program,
    report: impl Fn(&str, Instant),
) -> Result<Contracts, Diagnostic> {
    let started = Instant::now();
    let graph = lower(program);
    report("MIR lowering", started);
    let result_error = |e: returns::Error| {
        let mut diagnostic =
            Diagnostic::new("E0395", e.message, program.functions[e.function].span);
        if let Some(origin) = e.origin {
            diagnostic = diagnostic.with_note(
                origin,
                "this owner ends its lifetime when the function exits",
            );
        }
        diagnostic
    };
    let started = Instant::now();
    let views = returns::infer(&graph).map_err(result_error)?;
    report("result loans", started);
    let started = Instant::now();
    let storage = returns::infer_storage(&graph, &views).map_err(result_error)?;
    report("storage origins", started);
    let started = Instant::now();
    let writes = storage_writes::infer(&graph).map_err(|e| {
        let mut diagnostic =
            Diagnostic::new("E0396", e.message, program.functions[e.function].span);
        if let Some(origin) = e.origin {
            diagnostic =
                diagnostic.with_note(origin, "this owner cannot outlive the caller's storage");
        }
        diagnostic
    })?;
    report("storage writes", started);
    Ok(Contracts {
        views,
        storage,
        writes,
    })
}
