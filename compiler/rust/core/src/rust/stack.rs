//! Conservative frame allocation: closed scalar/class programs only. No class
//! escapes through results, owned parameters, aggregates, function pointers or
//! identity observations. A slot is reused only after every owner is dead.
use super::*;
use std::collections::{BTreeMap, BTreeSet, VecDeque};
fn scalar(t: &Type) -> bool {
    matches!(
        t,
        Type::Unit | Type::Bool | Type::Char | Type::Integer(_) | Type::F32 | Type::F64
    )
}
pub(super) fn eligible(p: &Program) -> bool {
    p.classes
        .values()
        .all(|c| !c.copy && c.fields.len() <= 16 && c.fields.iter().all(|f| scalar(&f.ty)))
        && p.functions.iter().all(|f| {
            scalar(&f.result)
                && f.locals
                    .iter()
                    .all(|l| scalar(&l.ty) || matches!(l.ty, Type::Class { .. }))
                && f.parameters
                    .iter()
                    .all(|l| scalar(&f.locals[*l].ty) || f.locals[*l].view.is_some())
                && f.locals.iter().all(|l| {
                    !matches!(l.ty, Type::Class { .. }) || p.destructors.entry(&l.ty).is_none()
                })
                && f.blocks.iter().all(|b| match &b.terminator {
                    Terminator::Evaluate {
                        operation: Operation::Identity(..) | Operation::CallIndirect(..),
                        ..
                    } => false,
                    Terminator::Evaluate {
                        operation: Operation::Copy(_),
                        destination,
                        ..
                    } => !matches!(f.locals[destination.local].ty, Type::Class { .. }),
                    _ => true,
                })
        })
}
pub(super) fn slots(f: &Function) -> BTreeMap<usize, usize> {
    let owner =
        |l: usize| f.locals[l].view.is_none() && matches!(f.locals[l].ty, Type::Class { .. });
    let sites = f
        .blocks
        .iter()
        .filter_map(|block| match &block.terminator {
            Terminator::Evaluate {
                operation: Operation::AllocateClass(_),
                destination,
                ..
            } => Some(destination.local),
            _ => None,
        })
        .collect::<BTreeSet<_>>();
    // Track allocation origins through owning moves, not the number of
    // live classes. Distinct slots can coexist; a repeated site can be reused
    // only when none of its preceding instances remains owned on any path.
    let mut incoming = vec![None; f.blocks.len()];
    incoming[f.entry] = Some(BTreeMap::<usize, BTreeSet<usize>>::new());
    let mut queue = VecDeque::from([f.entry]);
    while let Some(id) = queue.pop_front() {
        let term = &f.blocks[id].terminator;
        let mut live = incoming[id].clone().unwrap();
        if let Terminator::EndStorage { locals, .. } = term {
            for l in locals {
                live.remove(l);
            }
        }
        for successor in term.successors() {
            let mut next_live = live.clone();
            if let Terminator::Evaluate {
                operation,
                destination,
                next,
                ..
            } = term
            {
                if successor == *next {
                    let consumed = mir::dataflow::consumed(f, operation);
                    let origins = if owner(destination.local) {
                        match operation {
                            Operation::AllocateClass(_) => BTreeSet::from([destination.local]),
                            Operation::Move(_)
                            | Operation::Use(_)
                            | Operation::CompleteClass(_) => {
                                let mut origins = BTreeSet::new();
                                for place in &consumed {
                                    if place.projections.is_empty() {
                                        if let Some(source) = live.get(&place.local) {
                                            origins.extend(source.iter().copied());
                                        }
                                    }
                                }
                                if origins.is_empty() {
                                    sites.clone()
                                } else {
                                    origins
                                }
                            }
                            _ => sites.clone(),
                        }
                    } else {
                        BTreeSet::new()
                    };
                    for p in consumed {
                        if p.projections.is_empty() {
                            next_live.remove(&p.local);
                        }
                    }
                    if owner(destination.local) {
                        next_live.insert(destination.local, origins);
                    }
                }
            }
            match &mut incoming[successor] {
                Some(old) => {
                    let mut changed = false;
                    for (local, incoming) in next_live {
                        let origins = old.entry(local).or_default();
                        let count = origins.len();
                        origins.extend(incoming);
                        changed |= origins.len() != count;
                    }
                    if changed {
                        queue.push_back(successor);
                    }
                }
                slot @ None => {
                    *slot = Some(next_live);
                    queue.push_back(successor);
                }
            }
        }
    }
    let mut capacities = sites
        .into_iter()
        .map(|site| (site, 0usize))
        .collect::<BTreeMap<_, _>>();
    for (id, block) in f.blocks.iter().enumerate() {
        if let Terminator::Evaluate {
            operation: Operation::AllocateClass(_),
            destination,
            ..
        } = &block.terminator
        {
            if let Some(state) = &incoming[id] {
                let live = state
                    .values()
                    .filter(|origins| origins.contains(&destination.local))
                    .count();
                let capacity = capacities.get_mut(&destination.local).unwrap();
                *capacity = (*capacity).max(live + 1);
            }
        }
    }
    // Keep the frame bounded. An allocation site whose proven simultaneous
    // occupancy exceeds the remaining budget falls back to the heap.
    let mut remaining = 16;
    capacities
        .into_iter()
        .filter(|&(_, count)| {
            if count == 0 || count > remaining {
                return false;
            }
            remaining -= count;
            true
        })
        .collect()
}
