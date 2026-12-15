//! Physical planning starts from immutable, verified semantic MIR.
//! The baseline preserves all operations and borrows the original storage.
//! Experimental transformations require translation validation and fresh MIR checks.
mod analysis;
mod bytes;
pub(crate) use bytes::BytePlan;
mod proof;
mod reduce;

use crate::mir::{self, verify::Verified};
pub use analysis::{Demand, Obligation, Summary};
use clust_semantics::OverflowChecks;
use std::fmt::Write;

pub struct Plan<'a> {
    source: &'a Verified,
}

impl<'a> Plan<'a> {
    /// Raw MIR cannot enter the planner without its proof.
    ///
    /// ```compile_fail
    /// fn unchecked(program: &clust_core::mir::Program) {
    ///     clust_core::puro::Plan::baseline(program);
    /// }
    /// ```
    pub fn baseline(source: &'a Verified) -> Self {
        Self { source }
    }

    pub fn program(&self) -> &mir::Program {
        self.source.program()
    }

    pub fn requires_runtime(&self) -> bool {
        mir::suspension::requires_runtime(self.program(), self.source.suspension())
    }
}

/// Keep the overflow policy paired with the physical plan until emission.
pub struct Experiment<'a> {
    source: &'a Verified,
    physical: Option<mir::Program>,
    checks: OverflowChecks,
    inline: std::collections::BTreeSet<usize>,
    bytes: std::collections::BTreeMap<usize, BytePlan>,
    pub explanation: String,
}

impl<'a> Experiment<'a> {
    pub fn run(
        source: &'a Verified,
        checks: OverflowChecks,
        optimize: bool,
        explain: bool,
    ) -> Self {
        let program = source.program();
        let mut physical = None;
        let mut explanation = String::new();
        let mut budget = 32;
        let mut inline = std::collections::BTreeSet::new();
        let mut bytes = std::collections::BTreeMap::new();
        let mut growth = 4096;
        let mut calls = vec![0usize; program.functions.len()];
        for f in &program.functions {
            for b in &f.blocks {
                if let mir::Terminator::Evaluate {
                    operation: mir::Operation::Call(id, _),
                    ..
                } = b.terminator
                {
                    calls[id] += 1;
                }
            }
        }
        for (id, f) in program.functions.iter().enumerate() {
            let facts = analysis::analyze(f, checks);
            if explain {
                writeln!(
                    explanation,
                    "PURO {} at {}..{}",
                    f.name, f.span.start, f.span.end
                )
                .unwrap();
                for (i, d) in facts.demand.iter().enumerate() {
                    writeln!(explanation, "  local {i} {}: {d:?}", f.locals[i].name).unwrap();
                }
                for (b, o) in &facts.obligations {
                    writeln!(
                        explanation,
                        "  block {b}: {o:?} {:?}",
                        f.blocks[*b].terminator.successors()
                    )
                    .unwrap();
                }
            }
            let decision = if !optimize {
                "analysis only"
            } else if let Some(plan) = BytePlan::select(f).filter(|_| !source.suspension()[id]) {
                bytes.insert(id, plan);
                if plan == BytePlan::Match && calls[id].saturating_mul(16) <= growth {
                    inline.insert(id);
                    growth -= calls[id] * 16;
                }
                "bounded byte operation"
            } else if !source.suspension()[id]
                && calls[id] > 0
                && calls[id].saturating_mul(f.blocks.len()) <= growth
                && analysis::byte_predicate(program, f, &facts)
            {
                growth -= calls[id] * f.blocks.len();
                inline.insert(id);
                "inline byte predicate at callers"
            } else if checks != OverflowChecks::Wrapping {
                "preserve checked arithmetic"
            } else if source.suspension()[id] || !facts.demand.contains(&Demand::Indexed) {
                "no eligible indexed demand"
            } else if budget == 0 {
                "candidate budget exhausted"
            } else {
                budget -= 1;
                match reduce::propose(f, &facts) {
                    Ok(candidate) => {
                        physical.get_or_insert_with(|| program.clone()).functions[id] = candidate;
                        "fused wrapping sum"
                    }
                    Err(reason) => reason,
                }
            };
            if explain {
                writeln!(explanation, "  decision: {decision}").unwrap();
            }
        }
        if let Some(candidate) = &physical {
            if mir::verify::verify(candidate).is_err()
                || mir::suspension::infer(candidate) != source.suspension()
                || mir::suspension::validate(candidate, source.suspension()).is_err()
            {
                physical = None;
                if explain {
                    explanation.push_str("PURO rejected physical MIR, using baseline\n");
                }
            }
        }
        Self {
            source,
            physical,
            inline,
            bytes,
            checks,
            explanation,
        }
    }

    pub fn emit(
        &self,
        sources: &[clust_frontend::source::Source],
    ) -> Result<crate::llvm::Module, String> {
        let original = self.source.program();
        if self.physical.is_some() || !self.inline.is_empty() || !self.bytes.is_empty() {
            let candidate = self.physical.as_ref().unwrap_or(original);
            if let Ok(module) = crate::llvm::emit_planned(
                candidate,
                self.checks,
                sources,
                &self.inline,
                &self.bytes,
            ) {
                return Ok(module);
            }
        }
        crate::llvm::emit_module(original, self.checks, sources)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use clust_frontend::{parser::parse_application, source::SourceId};

    #[test]
    fn baseline_reuses_verified_graph_and_suspension_facts() {
        for (source, runtime) in [
            ("fn main(): i32 { return 42; }", false),
            ("fn main(): async i32 { yieldNow(); return 42; }", true),
        ] {
            let parsed = parse_application(SourceId(0), source);
            let (_, verified) = crate::check::check_verified(&parsed.module.unwrap()).unwrap();
            let plan = Plan::baseline(&verified);
            assert!(std::ptr::eq(plan.program(), verified.program()));
            assert_eq!(
                verified.suspension(),
                mir::suspension::infer(plan.program())
            );
            assert_eq!(plan.requires_runtime(), runtime);
        }
    }
}

#[cfg(test)]
mod regression;
