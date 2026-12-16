//! Plan each fresh vector together with every use of its descriptor. An
//! unrecognized use pins the whole region. Producers may branch or loop.
mod graph;
mod stream;

use super::{observer, search, BytePlan};
use graph::{readers, Column, Graph, Site};
use stream::Stream;

const REGION_BUDGET: usize = 512;

use crate::hir::Type;
use crate::mir::{self, Block, Function, Operand, Operation as Op, Program, Terminator as T};
use clust_semantics::{IntegerType as I, OverflowChecks};
use std::collections::BTreeMap;
use std::fmt::Write;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Storage {
    // Successful validation installs a read-only descriptor in a separate
    // slot. The original owner stays empty on every success and unwind edge.
    pub views: BTreeMap<usize, usize>,
    pub reads: BTreeMap<usize, usize>,
    // Definition -> (root local, maximum element count).
    pub stack: BTreeMap<usize, (usize, usize)>,
    // Only these calls can grow the stack descriptor.
    pub growth: BTreeMap<usize, usize>,
    // Specialized method calls and the complete set of their scalar reads.
    pub columns: BTreeMap<usize, (usize, usize)>,
    pub loads: BTreeMap<usize, usize>,
}

enum Plan {
    Release(usize),
    Borrow {
        append: usize,
        reads: Vec<usize>,
    },
    Stack {
        count: usize,
        accesses: Vec<(usize, Option<usize>)>,
    },
    Stream(Stream),
    Column(Column),
}

pub(crate) type Layouts = BTreeMap<usize, Storage>;

fn growth(program: &Program, site: &Site) -> Option<usize> {
    let name = &program.functions[site.target].name;
    (name.starts_with("$core_vec.reserve$") || name.starts_with("$core_vec.push$"))
        .then_some(site.call)
}

pub(super) fn select(
    program: &Program,
    effects: &[bool],
    checks: OverflowChecks,
    physical: &mut Option<Program>,
    mut log: Option<&mut String>,
) -> Layouts {
    let mut summaries: Vec<_> = program
        .functions
        .iter()
        .enumerate()
        .map(|(id, f)| {
            if !effects[id]
                && f.parameters.len() == 1
                && f.vector_element(f.parameters[0]).is_some()
            {
                observer::prove(f, &program.functions, checks)
            } else {
                None
            }
        })
        .collect();
    observer::propagate(&program.functions, effects, &mut summaries);
    let readers = readers(program, effects);
    let mut regions = vec![];
    let mut choices = vec![];
    for (id, f) in program.functions.iter().enumerate() {
        if f.blocks.len() > 2048 || regions.len() >= search::LIMIT {
            continue;
        }
        let mut graph = None;
        for (alloc, b) in f.blocks.iter().enumerate() {
            let T::Evaluate {
                operation: Op::AllocateClass(_),
                destination,
                ..
            } = &b.terminator
            else {
                continue;
            };
            let Some(element) = f.vector_element(destination.local) else {
                continue;
            };
            let width = match element {
                Type::Integer(i) => i.bits() as usize / 8,
                Type::Tuple(fields)
                    if (1..=32).contains(&fields.len())
                        && fields.iter().all(|t| matches!(t, Type::Integer(_))) =>
                {
                    fields
                        .iter()
                        .map(|t| match t {
                            Type::Integer(i) => i.bits() as usize / 8,
                            _ => 0,
                        })
                        .sum()
                }
                _ => continue,
            };
            let g = graph.get_or_insert_with(|| Graph::new(f, &program.functions));
            let Some((def, root)) = g.fresh(alloc) else {
                continue;
            };
            let Some(sites) = g.sites(root) else {
                if let Some(out) = log.as_deref_mut() {
                    writeln!(
                        out,
                        "PURO {} local {root}: owned (escaping or ambiguous use)",
                        f.name
                    )
                    .unwrap();
                }
                continue;
            };
            let mut offer = |plan, cost, benefit| {
                if regions.len() < search::LIMIT {
                    choices.push(search::Candidate {
                        id: regions.len(),
                        cost,
                        benefit,
                    });
                    regions.push((id, def, root, plan));
                }
            };
            if effects[id] {
                if *element == Type::Integer(I::U8) {
                    if let Some(call) = g.release(root, &sites, effects) {
                        offer(Plan::Release(call), 1, 32);
                    }
                }
            } else {
                if let Some(stream) = Stream::propose(g, root, &sites, &summaries, checks) {
                    let (cost, benefit) = stream.score(width);
                    offer(Plan::Stream(stream), cost, benefit);
                }
                if let Some(column) = g.column(root, &sites) {
                    let cost = 8 + column.calls.len() + column.loads.len();
                    let benefit =
                        (width - column.width) * (column.calls.len() + column.loads.len());
                    offer(Plan::Column(column), cost, benefit);
                }
                if let Some(count) = g.bounded(def, root, &sites) {
                    let accesses = sites
                        .iter()
                        .map(|s| (s.borrow, growth(program, s)))
                        .collect();
                    let bytes = count * width;
                    offer(
                        Plan::Stack { count, accesses },
                        4 + bytes.div_ceil(8),
                        16 + count,
                    );
                }
                if *element == Type::Integer(I::U8) {
                    if let Some(append) = g.view(def, &sites, &readers) {
                        let reads = sites
                            .iter()
                            .filter(|s| s.call != append)
                            .map(|s| s.borrow)
                            .collect();
                        offer(Plan::Borrow { append, reads }, 12, 32 + sites.len());
                    }
                }
            }
            if regions.len() == search::LIMIT {
                break;
            }
        }
    }
    let chosen = search::grouped(&choices, REGION_BUDGET, |i| (regions[i].0, regions[i].1));
    let mut storage = Layouts::new();
    for (index, (id, def, root, plan)) in regions.into_iter().enumerate() {
        let name = if !chosen.contains(&index) {
            "alternative skipped by search"
        } else {
            match plan {
                Plan::Release(call) => {
                    let f = &mut physical.get_or_insert_with(|| program.clone()).functions[id];
                    let id = f.blocks.len();
                    let span = f.blocks[call].span;
                    let T::Evaluate { next, .. } = &mut f.blocks[call].terminator else {
                        unreachable!()
                    };
                    let terminator = T::EndStorage {
                        locals: vec![root],
                        next: *next,
                    };
                    *next = id;
                    f.blocks.push(Block { span, terminator });
                    "release copied source before suspension"
                }
                Plan::Borrow { append, reads } => {
                    let layout = storage.entry(id).or_default();
                    layout.views.insert(append, root);
                    for b in reads {
                        layout.reads.insert(b, root);
                    }
                    "borrowed byte range"
                }
                Plan::Stack { count, accesses } => {
                    let layout = storage.entry(id).or_default();
                    layout.stack.insert(def, (root, count));
                    for (b, call) in accesses {
                        layout.reads.insert(b, root);
                        if let Some(call) = call {
                            layout.growth.insert(call, root);
                        }
                    }
                    "bounded stack vector"
                }
                Plan::Column(column) => {
                    let layout = storage.entry(id).or_default();
                    layout.columns.extend(column.calls);
                    layout.loads.extend(column.loads);
                    "single field vector"
                }
                Plan::Stream(stream) => {
                    let f = &mut physical.get_or_insert_with(|| program.clone()).functions[id];
                    if let Some(out) = log.as_deref_mut() {
                        stream.explain(out, &f.name, root);
                    }
                    stream.apply(f, def);
                    "streaming reduction"
                }
            }
        };
        if let Some(out) = log.as_deref_mut() {
            writeln!(
                out,
                "PURO {} local {root}: {name}, cost={} benefit={}",
                program.functions[id].name, choices[index].cost, choices[index].benefit
            )
            .unwrap();
        }
    }
    storage
}

// ABI lowering may change calls or block numbers. Reconstruct the certificate
// from the actual checked backend graph before lending any storage.
pub(crate) fn validate(program: &Program, effects: &[bool], layouts: &Layouts) -> bool {
    if layouts.is_empty() {
        return true;
    }
    let readers = readers(program, effects);
    for (&id, layout) in layouts {
        let f = &program.functions[id];
        if effects[id] {
            return false;
        }
        let g = Graph::new(f, &program.functions);
        let mut actual = Storage::default();
        for (alloc, b) in f.blocks.iter().enumerate() {
            if !matches!(
                b.terminator,
                T::Evaluate {
                    operation: Op::AllocateClass(_),
                    ..
                }
            ) {
                continue;
            }
            let Some((def, root)) = g.fresh(alloc) else {
                continue;
            };
            let Some(sites) = g.sites(root) else {
                continue;
            };
            if sites.iter().any(|s| layout.columns.contains_key(&s.call)) {
                let Some(column) = g.column(root, &sites) else {
                    return false;
                };
                actual.columns.extend(column.calls);
                actual.loads.extend(column.loads);
                continue;
            }
            if let Some(&expected) = layout.stack.get(&def) {
                if let Some(count) = g.bounded(def, root, &sites) {
                    if expected != (root, count) {
                        return false;
                    }
                    actual.stack.insert(def, (root, count));
                    for s in sites {
                        actual.reads.insert(s.borrow, root);
                        if let Some(call) = growth(program, &s) {
                            actual.growth.insert(call, root);
                        }
                    }
                }
                continue;
            }
            let Some(append) = g.view(def, &sites, &readers) else {
                continue;
            };
            if layout.views.get(&append) == Some(&root) {
                actual.views.insert(append, root);
                for s in sites {
                    if s.call != append {
                        actual.reads.insert(s.borrow, root);
                    }
                }
            }
        }
        if &actual != layout {
            return false;
        }
    }
    true
}

// Spend leftover growth budget at one direct call per borrowed-range
// consumer. Forwarding a readonly input exposes length checks at its source.
// Other call sites, including calls on a mutable carry buffer, stay shared.
pub(super) fn forwarding_sites(
    program: &Program,
    storage: &Layouts,
    effects: &[bool],
    inline: &mut super::CodegenHints,
    mut budget: usize,
) {
    let mut inputs = BTreeMap::new();
    for (&id, layout) in storage {
        if layout.views.len() != 1 || inline.functions.contains(&id) {
            continue;
        }
        let f = &program.functions[id];
        let g = Graph::new(f, &program.functions);
        let Some((Op::Call(_, args), _)) = g.op(*layout.views.keys().next().unwrap()) else {
            continue;
        };
        if let Some(k) = g.source_parameter(&args[1]) {
            if let Some(index) = f.parameters.iter().position(|&p| p == k) {
                inputs.insert(id, index);
            }
        }
    }
    for (caller, f) in program.functions.iter().enumerate() {
        if inputs.is_empty() {
            break;
        }
        if effects[caller]
            || storage.get(&caller).is_some_and(|s| !s.views.is_empty())
            || inline.functions.contains(&caller)
        {
            continue;
        }
        let mut graph = None;
        for (pc, b) in f.blocks.iter().enumerate() {
            let T::Evaluate {
                operation: Op::Call(id, args),
                ..
            } = &b.terminator
            else {
                continue;
            };
            let Some(&index) = inputs.get(id) else {
                continue;
            };
            let cost = program.functions[*id].blocks.len();
            if cost > budget.min(1024) {
                continue;
            }
            let g = graph.get_or_insert_with(|| Graph::new(f, &program.functions));
            if g.source_parameter(&args[index]).is_some() && !reaches(program, *id, caller) {
                inline.sites.insert((caller, pc), *id);
                budget -= cost;
                inputs.remove(id);
            }
        }
    }
}

fn reaches(program: &Program, from: usize, target: usize) -> bool {
    let mut work = vec![from];
    let mut seen = vec![false; program.functions.len()];
    while let Some(id) = work.pop() {
        if id == target {
            return true;
        }
        if std::mem::replace(&mut seen[id], true) {
            continue;
        }
        for block in &program.functions[id].blocks {
            let T::Evaluate { operation, .. } = &block.terminator else {
                continue;
            };
            if matches!(operation, Op::CallIndirect(..)) {
                return true;
            }
            if let Some(next) = mir::suspension::callee(operation) {
                work.push(next);
            }
        }
    }
    false
}
