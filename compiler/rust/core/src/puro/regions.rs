//! Plan each fresh vector together with every use of its descriptor. An
//! unrecognized use pins the whole region. Producers may branch or loop.
mod arena;
mod fields;
mod graph;
mod network;
pub(crate) mod p8;
pub(crate) use arena::Arena;
mod stream;

use super::{observer, search, BytePlan};
use fields::Column;
pub(crate) use fields::{leaves, Reader, WriteBack};
use graph::{readers, Graph, Site};
use stream::Stream;

const REGION_BUDGET: usize = 512;

use crate::hir::Type;
use crate::mir::{self, Block, Function, Operand, Operation as Op, Program, Terminator as T};
use clust_semantics::{IntegerType as I, OverflowChecks};
use std::collections::BTreeMap;
use std::fmt::Write;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Storage {
    pub arena: Arena,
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
    // First capacity for an individual push. Zero field mask keeps the full row.
    pub initial: BTreeMap<usize, usize>,
    // Block -> (result slot of at, packed byte offset).
    pub loads: BTreeMap<usize, (usize, usize)>,
    // Result slot of at or __index_write -> leaf mask needed by a checked loan.
    pub snapshots: BTreeMap<usize, usize>,
    // Calls with a dedicated readonly entry for this exact physical layout.
    pub readers: BTreeMap<usize, Reader>,
    pub writes: BTreeMap<usize, WriteBack>,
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
    Column(Column, Option<Reservation>),
    Reserve(Reservation),
}

pub(crate) type Layouts = BTreeMap<usize, Storage>;

#[derive(Clone, Copy)]
struct Reservation {
    push: usize,
    target: usize,
    count: usize,
}

impl Reservation {
    fn prove(g: &Graph<'_>, def: usize, sites: &[Site]) -> Option<Self> {
        let mut push = None;
        for site in sites {
            if site.argument != 0 {
                return None;
            }
            let name = &g.functions[site.target].name;
            if name.starts_with("$core_vec.push$") {
                if push.replace(site).is_some() {
                    return None;
                }
            } else if !["len", "set", "at", "__index_write"]
                .iter()
                .any(|op| name.starts_with(&format!("$core_vec.{op}$")))
            {
                return None;
            }
        }
        let site = push?;
        let count = super::ranges::cardinality(g.f, def, site.call)?;
        (count > 4).then_some(Self {
            push: site.call,
            target: site.target,
            count,
        })
    }
    fn avoided_growth(self) -> usize {
        // Count doublings from the default capacity of four. Keep a strong
        // preference for eliminating storage when a streaming plan exists.
        (((self.count - 1) / 4).ilog2() as usize + 1).min(16)
    }
    fn fits(self, width: usize) -> bool {
        // Keep speculative space bounded if an early producer operation fails.
        self.count <= (64 << 20) / width
    }
    fn install(self, storage: &mut Storage) {
        storage.initial.insert(self.push, self.count);
        storage.columns.entry(self.push).or_insert((self.target, 0));
    }
}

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
    let contracts = fields::Contracts::default();
    let readers = readers(program, effects);
    if let Some(out) = log.as_deref_mut() {
        if let Some(fields) = contracts.summaries(program, effects) {
            for (id, parameters) in fields.iter().enumerate() {
                for (position, paths) in parameters {
                    writeln!(
                        out,
                        "PURO {} parameter {position}: field effects {paths:?}",
                        program.functions[id].name
                    )
                    .unwrap();
                }
            }
        }
    }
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
                _ => {
                    let Some(items) = leaves(element, &program.classes) else {
                        continue;
                    };
                    items.iter().map(|leaf| leaf.bytes()).sum()
                }
            };
            let streamable = matches!(element, Type::Integer(_))
                || matches!(element, Type::Tuple(fields)
                if fields.iter().all(|field| matches!(field,Type::Integer(_))));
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
                if streamable {
                    if let Some(stream) = Stream::propose(g, root, &sites, &summaries, checks) {
                        let (cost, benefit) = stream.score(width);
                        offer(Plan::Stream(stream), cost, benefit);
                    }
                }
                let column = g.column(id, root, &sites, program, effects, &contracts);
                let exact = Reservation::prove(g, def, &sites)
                    .filter(|_| column.is_some() || g.plain_accesses(&sites));
                if let Some(column) = column {
                    let cost = 8
                        + column.calls.len()
                        + column.loads.len()
                        + 4 * column.writes.len()
                        + column.snapshots.len() * (4 + width.div_ceil(8))
                        + column
                            .readers
                            .values()
                            .map(|r| program.functions[r.target].blocks.len())
                            .sum::<usize>();
                    let benefit =
                        (width - column.width) * (column.calls.len() + column.loads.len());
                    let reserve = exact.filter(|plan| plan.fits(column.width));
                    let saved = reserve.map_or(0, |r| r.avoided_growth());
                    offer(
                        Plan::Column(column, reserve),
                        cost + usize::from(reserve.is_some()),
                        benefit + saved,
                    );
                }
                if let Some(reserve) =
                    exact.filter(|plan| plan.fits(width) && g.plain_accesses(&sites))
                {
                    // Each doubling avoided saves one allocation request.
                    offer(Plan::Reserve(reserve), 4, reserve.avoided_growth());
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
        let initial = match &plan {
            Plan::Column(_, Some(r)) | Plan::Reserve(r) => Some(r.count),
            _ => None,
        };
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
                Plan::Reserve(plan) => {
                    plan.install(storage.entry(id).or_default());
                    "exact initial capacity"
                }
                Plan::Column(column, reserve) => {
                    let layout = storage.entry(id).or_default();
                    if let Some(plan) = reserve {
                        plan.install(layout);
                    }
                    if let Some(out) = log.as_deref_mut() {
                        writeln!(out,"PURO {} local {root}: field mask {:#x}, stride {} bytes, {} readonly row snapshots",
                                program.functions[id].name,column.mask,column.width,column.snapshots.len() - column.writes.len()).unwrap();
                        for update in column.writes.values() {
                            writeln!(
                                out,
                                "PURO {}: write back field mask {:#x}",
                                program.functions[id].name, update.written
                            )
                            .unwrap();
                        }
                        for reader in column.readers.values() {
                            writeln!(
                                out,
                                "PURO {} local {root}: direct packed reader {}",
                                program.functions[id].name, program.functions[reader.target].name
                            )
                            .unwrap();
                        }
                    }
                    layout.columns.extend(column.calls);
                    layout.loads.extend(column.loads);
                    layout.snapshots.extend(column.snapshots);
                    layout.readers.extend(column.readers);
                    layout.writes.extend(column.writes);
                    if column.mask.is_power_of_two() {
                        "single field vector"
                    } else {
                        "compact row vector"
                    }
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
            if let Some(count) = initial.filter(|_| chosen.contains(&index)) {
                writeln!(
                    out,
                    "PURO {} local {root}: reserve exactly {count} elements at first push",
                    program.functions[id].name
                )
                .unwrap();
            }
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
    let contracts = fields::Contracts::default();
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
            if sites.iter().any(|s| layout.initial.contains_key(&s.call)) {
                if !sites.iter().any(|s| {
                    layout
                        .columns
                        .get(&s.call)
                        .is_some_and(|&(_, mask)| mask != 0)
                }) && !g.plain_accesses(&sites)
                {
                    return false;
                }
                let Some(reserve) = Reservation::prove(&g, def, &sites) else {
                    return false;
                };
                reserve.install(&mut actual);
            }
            if sites.iter().any(|s| {
                layout
                    .columns
                    .get(&s.call)
                    .is_some_and(|&(_, mask)| mask != 0)
            }) {
                let Some(column) = g.column(id, root, &sites, program, effects, &contracts) else {
                    return false;
                };
                let Some(element) = f.vector_element(root) else {
                    return false;
                };
                if fields::certify(program, f, element, &column).is_none() {
                    return false;
                }
                actual.columns.extend(column.calls);
                actual.loads.extend(column.loads);
                actual.snapshots.extend(column.snapshots);
                actual.readers.extend(column.readers);
                actual.writes.extend(column.writes);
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

pub(crate) fn place(
    program: &Program,
    effects: &[bool],
    storage: &Layouts,
    explain: bool,
) -> Layouts {
    let mut plans = storage.clone();
    network::extend(program, effects, &mut plans, explain);
    arena::select(program, &mut plans, explain);
    plans
}
