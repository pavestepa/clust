//! Physical planning starts from immutable, verified semantic MIR.
//! The baseline preserves all operations and borrows the original storage.
//! PURO optimizes by default. Rewrites require translation validation and fresh MIR checks.
mod analysis;
mod bytes;
pub(crate) mod conditional;
pub(crate) use bytes::BytePlan;
pub(crate) mod frames;
mod observer;
mod proof;
mod ranges;
mod reduce;
pub(crate) mod regions;
mod search;
mod tuples;

use crate::mir::{self, verify::Verified};
pub use analysis::{Demand, Obligation, Summary};
use clust_semantics::OverflowChecks;
use std::fmt::Write;

/// Native planning policy. All modes require the same verified semantic MIR.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Mode {
    #[default]
    Optimize,
    Analyze,
    Off,
}

/// The original graph supplies runtime requirements even when LLVM cannot emit it.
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

#[derive(Default)]
pub(crate) struct CodegenHints {
    pub bootstrap: bool,
    pub placements: bool,
    pub explain: bool,
    pub unroll: std::collections::BTreeMap<usize, ranges::Unroll>,
    pub functions: std::collections::BTreeSet<usize>,
    pub sites: std::collections::BTreeMap<(usize, usize), usize>,
}

/// Keep the overflow policy paired with the physical plan until emission.
pub struct PhysicalPlan<'a> {
    source: &'a Verified,
    physical: Option<Verified>,
    embed_children: bool,
    storage: regions::Layouts,
    checks: OverflowChecks,
    hints: CodegenHints,
    bytes: std::collections::BTreeMap<usize, BytePlan>,
    pub explanation: String,
}

impl<'a> PhysicalPlan<'a> {
    pub fn build(source: &'a Verified, checks: OverflowChecks, mode: Mode, explain: bool) -> Self {
        if mode == Mode::Off {
            return Self {
                source,
                physical: None,
                embed_children: false,
                storage: Default::default(),
                hints: Default::default(),
                bytes: Default::default(),
                checks,
                explanation: String::new(),
            };
        }
        let optimize = mode == Mode::Optimize;
        let program = source.program();
        let mut physical = None;
        let mut explanation = String::new();
        let mut budget = 32;
        let mut candidates = Vec::new();
        let mut bytes = std::collections::BTreeMap::new();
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
        let literals = optimize.then(|| analysis::literal_arguments(program, &calls));
        let indirect = mir::copy_in_out::indirect_targets(program);
        let summaries = analysis::analyze(program, checks, &indirect, source.suspension());
        let embed_children = optimize && source.suspension().contains(&true);
        if embed_children && explain {
            for (id, plan) in frames::select(program, source.suspension())
                .iter()
                .enumerate()
            {
                if plan.words != 0 {
                    writeln!(
                        explanation,
                        "PURO {}: shared child slot <= {} bytes, targets {:?}",
                        program.functions[id].name,
                        plan.words * 8,
                        plan.children
                    )
                    .unwrap();
                }
            }
        }
        if optimize {
            let layouts = tuples::select(program, &summaries, source.suspension(), &indirect);
            if !layouts.is_empty() {
                tuples::apply(physical.get_or_insert_with(|| program.clone()), &layouts);
                if explain {
                    for ((id, i), mask) in layouts {
                        writeln!(
                            explanation,
                            "PURO {} {}: compact tuple fields {mask:#x}",
                            program.functions[id].name,
                            if i == program.functions[id].locals.len() {
                                "result".to_string()
                            } else {
                                format!("local {i}")
                            }
                        )
                        .unwrap();
                    }
                }
            }
        }
        for (id, f) in program.functions.iter().enumerate() {
            let facts = &summaries[id];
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
            } else if let Some(plan) = BytePlan::discover(f, &program.functions, checks)
                .filter(|_| !source.suspension()[id])
            {
                bytes.insert(id, plan);
                if plan == BytePlan::Match && calls[id] > 0 {
                    candidates.push(search::Candidate {
                        id,
                        cost: calls[id].saturating_mul(16),
                        benefit: calls[id],
                    });
                }
                if plan == BytePlan::Count {
                    "verified byte count loop"
                } else if BytePlan::select(f).is_none() {
                    "verified byte search loop"
                } else {
                    "bounded byte operation"
                }
            } else if !source.suspension()[id]
                && calls[id] > 0
                && analysis::byte_predicate(program, f, facts)
            {
                candidates.push(search::Candidate {
                    id,
                    cost: calls[id].saturating_mul(f.blocks.len()),
                    benefit: calls[id],
                });
                "byte predicate eligible for inlining"
            } else if !source.suspension()[id]
                && !indirect[id]
                && literals
                    .as_ref()
                    .is_some_and(|m| analysis::arithmetic_leaf(program, f, m[id]))
            {
                candidates.push(search::Candidate {
                    id,
                    cost: calls[id].saturating_mul(f.blocks.len()),
                    benefit: calls[id],
                });
                "literal arithmetic parameter eligible for inlining"
            } else if checks != OverflowChecks::Wrapping {
                "preserve checked arithmetic"
            } else if source.suspension()[id] || !facts.demand.contains(&Demand::Indexed) {
                "no eligible indexed demand"
            } else if budget == 0 {
                "candidate budget exhausted"
            } else {
                budget -= 1;
                match reduce::propose(f, facts) {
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
        let mut storage = if optimize {
            regions::select(
                program,
                source.suspension(),
                checks,
                &mut physical,
                explain.then_some(&mut explanation),
            )
        } else {
            Default::default()
        };
        // The first iteration can admit a wider input than every backedge.
        // Keep storage certificates and suspension state tied to their sites.
        let mut peel_budget = 256;
        let mut hint_budget = 512;
        let mut hints = CodegenHints {
            placements: optimize,
            explain,
            ..Default::default()
        };
        if optimize && checks == OverflowChecks::Checked {
            for id in 0..program.functions.len() {
                if source.suspension()[id] || storage.contains_key(&id) || bytes.contains_key(&id) {
                    continue;
                }
                let f = &physical.as_ref().unwrap_or(program).functions[id];
                let Some(plan) = ranges::LoopPlan::select(f, peel_budget, hint_budget) else {
                    continue;
                };
                if let Some(hint) = plan.hint {
                    hint_budget -= hint.cost;
                    hints.unroll.insert(id, hint);
                    if explain {
                        writeln!(
                            explanation,
                            "PURO {}: checked loop unroll hint x{} at block {}, cost={}",
                            f.name, hint.count, hint.latch, hint.cost
                        )
                        .unwrap();
                    }
                }
                if let Some(cycle) = plan.peel {
                    let body = &mut physical.get_or_insert_with(|| program.clone()).functions[id];
                    let cost = cycle.peel(body);
                    peel_budget -= cost;
                    if explain {
                        writeln!(
                            explanation,
                            "PURO {}: peeled narrowing loop entry, cost={cost}",
                            body.name
                        )
                        .unwrap();
                    }
                }
            }
        }
        let inline = search::choose(&candidates, search::GROWTH);
        if explain {
            for c in &candidates {
                writeln!(
                    explanation,
                    "PURO {}: inline={} cost={} calls={} budget={}",
                    program.functions[c.id].name,
                    inline.contains(&c.id),
                    c.cost,
                    c.benefit,
                    search::GROWTH
                )
                .unwrap();
            }
        }
        let physical = physical.and_then(|candidate| {
            match mir::verify::physical(candidate, source.suspension()) {
                Ok(verified) => Some(verified),
                Err(error) => {
                    storage.clear();
                    hints.unroll.clear();
                    if explain {
                        writeln!(
                            explanation,
                            "PURO rejected physical MIR, using baseline: {}",
                            error.message
                        )
                        .unwrap();
                    }
                    None
                }
            }
        });
        let spent: usize = candidates
            .iter()
            .filter(|c| inline.contains(&c.id))
            .map(|c| c.cost)
            .sum();
        hints.functions = inline;
        if !storage.is_empty() {
            let graph = physical.as_ref().unwrap_or(source).program();
            regions::forwarding_sites(
                graph,
                &storage,
                source.suspension(),
                &mut hints,
                search::GROWTH.saturating_sub(spent),
            );
            if explain {
                for (&(caller, block), &callee) in &hints.sites {
                    writeln!(
                        explanation,
                        "PURO {}: inline=true at block {} forwarding readonly range to {}",
                        graph.functions[caller].name, block, graph.functions[callee].name
                    )
                    .unwrap();
                }
            }
        }
        Self {
            source,
            physical,
            embed_children,
            storage,
            hints,
            bytes,
            checks,
            explanation,
        }
    }

    /// Compile the compiler itself. Application builds never opt into these
    /// host optimizations, even when using the Rust compatibility path.
    pub fn emit_bootstrap(
        mut self,
        sources: &[clust_frontend::source::Source],
    ) -> Result<crate::llvm::Module, String> {
        self.hints.bootstrap = true;
        crate::llvm::emit_planned(
            crate::llvm::Input::Verified(self.physical.as_ref().unwrap_or(self.source)),
            self.checks,
            sources,
            &self.hints,
            &self.bytes,
            self.embed_children,
            &self.storage,
        )
    }

    pub fn emit(
        &self,
        sources: &[clust_frontend::source::Source],
    ) -> Result<crate::llvm::Module, String> {
        let original = self.source;
        if self.hints.placements
            || self.embed_children
            || !self.storage.is_empty()
            || self.physical.is_some()
            || !self.hints.functions.is_empty()
            || !self.hints.sites.is_empty()
            || !self.hints.unroll.is_empty()
            || !self.bytes.is_empty()
        {
            let candidate = self.physical.as_ref().unwrap_or(original);
            match crate::llvm::emit_planned(
                crate::llvm::Input::Verified(candidate),
                self.checks,
                sources,
                &self.hints,
                &self.bytes,
                self.embed_children,
                &self.storage,
            ) {
                Ok(module) => return Ok(module),
                Err(reason) if !self.explanation.is_empty() => {
                    eprintln!("PURO emission fallback: {reason}")
                }
                Err(_) => (),
            }
        }
        // Never re-enter the planner on an empty or rejected plan.
        crate::llvm::emit_baseline(crate::llvm::Input::Verified(original), self.checks, sources)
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
            ("fn main(): async i32 { yield_now(); return 42; }", true),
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
