//! Early cleanup for synchronous bootstrap functions. Shorten storage at existing normal
//! cleanup edges, retaining every original stamped cleanup as a backstop.
use super::{string, vector};
use crate::hir::Type;
use crate::mir::{self, dataflow, Function, Operation as Op, Program, Terminator as T};
use std::collections::{BTreeMap, BTreeSet};

type Plan = BTreeMap<usize, Vec<usize>>;

// Follow a single direct call site from a compiler entry, stopping at
// loops and shared callees. This only filters for profitability. The plan
// still has to pass the same ownership checks on every normal and fault edge.
pub(super) fn cold_functions(program: &Program) -> Vec<bool> {
    let count = program.functions.len();
    let mut incoming = vec![0usize; count];
    let mut outgoing = vec![Vec::new(); count];
    let mut pending = Vec::new();
    for (id, f) in program.functions.iter().enumerate() {
        if f.c_export.is_some() {
            pending.push(id);
        }
        for (pc, block) in f.blocks.iter().enumerate() {
            if let T::Evaluate { operation, .. } = &block.terminator {
                if let Some(target) = mir::suspension::callee(operation) {
                    incoming[target] += 1;
                    outgoing[id].push((pc, target));
                }
            }
        }
    }
    let mut eligible = vec![false; count];
    while let Some(id) = pending.pop() {
        if std::mem::replace(&mut eligible[id], true) {
            continue;
        }
        let f = &program.functions[id];
        let edges: Vec<_> = f.blocks.iter().map(|b| b.terminator.successors()).collect();
        for &(pc, target) in &outgoing[id] {
            if incoming[target] == 1 && !closure(&edges, edges[pc].clone())[pc] {
                pending.push(target);
            }
        }
    }
    eligible
}

// Only native collection glue and plain aggregate destruction are admissible.
// Traverse the nominal graph once, including recursively owned vector elements.
fn plain(p: &Program, ty: &Type, seen: &mut BTreeSet<String>) -> bool {
    // The pinned core declares empty drop methods on both native descriptors.
    // The LLVM backend replaces those methods with its own deallocation glue.
    if p.destructors.entry(ty).is_some() && !string::is_string(ty) && !vector::is_vector(ty) {
        return false;
    }
    match ty {
        Type::Unit
        | Type::Bool
        | Type::Integer(_)
        | Type::F32
        | Type::F64
        | Type::Char
        | Type::Str => true,
        Type::Class { .. } if string::is_string(ty) => true,
        Type::Class { .. } => {
            if !seen.insert(ty.class_key()) {
                return true;
            }
            let Some(class) = p.classes.get(&ty.class_key()) else {
                return false;
            };
            if vector::is_vector(ty) {
                // Use the same layout as Function::vector_element. This pointer
                // belongs to the bundled buffer, never to an application field.
                let Some(Type::Record { fields, .. }) = class.fields.first().map(|x| &x.ty) else {
                    return false;
                };
                let Some(Type::Record { fields, .. }) = fields.first().map(|x| &x.ty) else {
                    return false;
                };
                let Some(Type::Pointer { pointee, .. }) = fields.first().map(|x| &x.ty) else {
                    return false;
                };
                plain(p, pointee, seen)
            } else {
                class.fields.iter().all(|x| plain(p, &x.ty, seen))
            }
        }
        Type::Record { fields, .. } => fields.iter().all(|x| plain(p, &x.ty, seen)),
        Type::Array(inner, _) => plain(p, inner, seen),
        Type::Tuple(fields) => fields.iter().all(|x| plain(p, x, seen)),
        Type::Enum { variants, .. } => variants
            .iter()
            .flat_map(|v| &v.fields)
            .all(|x| plain(p, x, seen)),
        _ => false,
    }
}

fn normal(t: &T) -> Vec<usize> {
    match t {
        T::Evaluate { next, .. } | T::CheckPlace { next, .. } => vec![*next],
        other => other.successors(),
    }
}

fn ends(t: &T, root: usize) -> bool {
    matches!(t, T::EndStorage { locals, .. } if locals.contains(&root))
}

// A size heuristic only. Require a later substantial direct call on at least
// one normal continuation before the old end of storage.
fn worthwhile(f: &Function, calls: &[usize], root: usize) -> Vec<bool> {
    let mut pred = vec![vec![]; f.blocks.len()];
    for (pc, b) in f.blocks.iter().enumerate() {
        if ends(&b.terminator, root) {
            continue;
        }
        for next in normal(&b.terminator) {
            pred[next].push(pc)
        }
    }
    closure(&pred, calls.to_vec())
}

fn closure(pred: &[Vec<usize>], mut work: Vec<usize>) -> Vec<bool> {
    let mut marked = vec![false; pred.len()];
    while let Some(pc) = work.pop() {
        if !marked[pc] {
            marked[pc] = true;
            work.extend(&pred[pc]);
        }
    }
    marked
}

fn verify(f: &Function, plan: &Plan, owners: &BTreeSet<usize>) -> bool {
    let mut copy = f.clone();
    for (&pc, extra) in plan {
        let T::EndStorage { locals, next } = &mut copy.blocks[pc].terminator else {
            return false;
        };
        if matches!(f.blocks[*next].terminator, T::ResumePanic) {
            return false;
        }
        for &root in extra {
            if !owners.contains(&root) || locals.contains(&root) {
                return false;
            }
            // Independently walk *all* continuation edges, including unwind
            // and back edges. An existing cleanup is not a read.
            let mut work = vec![*next];
            let mut visited = vec![false; f.blocks.len()];
            while let Some(id) = work.pop() {
                if visited[id] {
                    continue;
                }
                visited[id] = true;
                let t = &f.blocks[id].terminator;
                if dataflow::uses(t).contains(&root)
                    || matches!(t, T::Evaluate {destination, ..} if destination.local==root)
                {
                    return false;
                }
                work.extend(t.successors());
            }
            locals.push(root);
        }
    }
    dataflow::place_initialization_errors(&copy).is_empty() && mir::p9_loans(&copy).0.is_empty()
}

pub(super) fn select(p: &Program, id: usize, drops: &[(usize, usize)]) -> Plan {
    let f = &p.functions[id];
    let mut plan = Plan::new();
    if f.async_effect
        || f.result_view.is_some()
        || !f.drop_reads.is_empty()
        || f.blocks.len() > 4096
        || f.locals.len() > 4096
        || drops.is_empty()
    {
        return plan;
    }
    let mut targets = BTreeSet::new();
    let mut calls = vec![];
    for (pc, b) in f.blocks.iter().enumerate() {
        if let T::Evaluate {
            operation: Op::Call(callee, _),
            ..
        } = &b.terminator
        {
            if !p.functions[*callee].name.starts_with("$core") {
                targets.insert(*callee);
                if p.functions[*callee].blocks.len() >= 32 {
                    calls.push(pc)
                }
            }
        }
    }
    if targets.len() < 12 || calls.is_empty() {
        return plan;
    }
    let mut pred = vec![vec![]; f.blocks.len()];
    let mut accesses = vec![vec![]; f.locals.len()];
    let mut defs = vec![vec![]; f.locals.len()];
    let mut borrowed = BTreeSet::new();
    for (pc, b) in f.blocks.iter().enumerate() {
        let t = &b.terminator;
        for next in t.successors() {
            pred[next].push(pc)
        }
        for root in dataflow::uses(t) {
            accesses[root].push(pc)
        }
        if let T::Evaluate {
            destination,
            operation,
            next,
            ..
        } = t
        {
            accesses[destination.local].push(pc);
            if destination.projections.is_empty() {
                defs[destination.local].push(*next)
            }
            if let Op::Borrow(place) = operation {
                borrowed.insert(place.local);
            }
        }
    }
    let mut eligible = BTreeSet::new();
    for &(root, _) in drops {
        let local = &f.locals[root];
        if f.parameters.contains(&root)
            || local.view.is_some()
            || !borrowed.contains(&root)
            || defs[root].len() != 1
            || f.cleanup.construction.contains(&f.cleanup.owners[root])
            || !matches!(local.ty, Type::Class { .. })
            || string::is_string(&local.ty)
            || !plain(p, &local.ty, &mut BTreeSet::new())
        {
            continue;
        }
        eligible.insert(root);
        if eligible.len() > 64 {
            return Plan::new();
        }
        let needed = closure(&pred, accesses[root].clone());
        let useful = worthwhile(f, &calls, root);
        let mut work = defs[root].clone();
        let mut seen = vec![false; f.blocks.len()];
        while let Some(pc) = work.pop() {
            if seen[pc] || !useful[pc] {
                continue;
            }
            seen[pc] = true;
            let t = &f.blocks[pc].terminator;
            if ends(t, root) {
                continue;
            }
            if let T::EndStorage { next, .. } = t {
                if !needed[*next] && !matches!(f.blocks[*next].terminator, T::ResumePanic) {
                    plan.entry(pc).or_default().push(root);
                    if plan.len() > 64 {
                        return Plan::new();
                    }
                    continue;
                }
            }
            work.extend(normal(t));
        }
    }
    if plan.is_empty() {
        return plan;
    }
    if verify(f, &plan, &eligible) {
        plan
    } else {
        Plan::new()
    }
}
