//! Narrow closed tuple data paths, including internal call signatures.
//! A connected component must agree on one layout. Every use is checked
//! independently of the demand estimate, including dead projections.
use super::{Demand, Summary};
use crate::hir::Type;
use crate::mir::{self, Operand, Operation as Op, Program, Projection, Terminator as T};
use std::collections::{BTreeMap, BTreeSet};

type Slot = (usize, usize);

pub(super) fn eligible(ty: &Type) -> bool {
    matches!(ty, Type::Tuple(fields) if (2..=64).contains(&fields.len())
        // The large-value memcpy ABI assumes no inter-field padding.
        && fields.iter().all(|t| *t == fields[0])
        && matches!(fields[0], Type::Bool | Type::Char | Type::Integer(_) | Type::F32 | Type::F64))
}

#[derive(Default)]
struct Group {
    peers: Vec<Slot>,
    mask: u64,
    fixed: bool,
}

fn connect(graph: &mut BTreeMap<Slot, Group>, a: Slot, b: Slot) {
    graph.entry(a).or_default().peers.push(b);
    graph.entry(b).or_default().peers.push(a);
}

pub(super) fn select(
    program: &Program,
    facts: &[Summary],
    effects: &[bool],
    indirect: &[bool],
) -> BTreeMap<Slot, u64> {
    let mut graph = BTreeMap::<Slot, Group>::new();
    if !program
        .functions
        .iter()
        .any(|f| f.locals.iter().any(|l| eligible(&l.ty)))
    {
        return BTreeMap::new();
    }
    for (id, f) in program.functions.iter().enumerate() {
        // The extra slot is the internal result ABI shared by every return.
        let result = (id, f.locals.len());
        if eligible(&f.result) {
            graph.entry(result).or_default().fixed |= indirect[id]
                || effects[id]
                || f.result_view.is_some()
                || f.foreign_import.is_some()
                || f.c_export.is_some()
                || program.main == Some(id);
        }
        for (i, l) in f.locals.iter().enumerate() {
            if !eligible(&l.ty) {
                continue;
            }
            let node = graph.entry((id, i)).or_default();
            node.fixed |= l.view.is_some()
                || f.drop_reads.contains(&i)
                || effects[id]
                || f.foreign_import.is_some()
                || f.c_export.is_some()
                || (indirect[id] && f.parameters.contains(&i));
            match facts[id].demand[i] {
                Demand::Fields(bits) => node.mask |= bits,
                Demand::Unused => (),
                _ => node.fixed = true,
            }
        }
        for block in &f.blocks {
            let t = &block.terminator;
            if let T::Return(value) = t {
                if eligible(&f.result) {
                    if let Operand::Local(i) = value {
                        connect(&mut graph, result, (id, *i));
                    } else {
                        graph.entry(result).or_default().fixed = true;
                    }
                    continue;
                }
            }
            if let T::Evaluate {
                operation,
                destination: dst,
                ..
            } = t
            {
                let slot = (id, dst.local);
                if dst.projections.is_empty() {
                    match operation {
                        Op::Call(target, args) => {
                            let callee = &program.functions[*target];
                            for (&p, arg) in callee.parameters.iter().zip(args) {
                                if !eligible(&callee.locals[p].ty) {
                                    continue;
                                }
                                if let Operand::Local(i) = arg {
                                    connect(&mut graph, (id, *i), (*target, p));
                                } else {
                                    graph.entry((*target, p)).or_default().fixed = true;
                                }
                            }
                            if eligible(&callee.result) {
                                connect(&mut graph, slot, (*target, callee.locals.len()));
                            }
                            // Projections through an address also pin the root.
                            for arg in args {
                                if let Operand::Address(p) = arg {
                                    if eligible(&f.locals[p.local].ty) {
                                        graph.entry((id, p.local)).or_default().fixed = true;
                                    }
                                }
                            }
                            continue;
                        }
                        Op::Copy(p) if eligible(&f.locals[p.local].ty) => {
                            // A projected aggregate still arrives in the source ABI.
                            // Its destination cannot narrow independently of the load.
                            if !p.projections.is_empty() && eligible(&f.locals[dst.local].ty) {
                                graph.entry(slot).or_default().fixed = true;
                            }
                            match p.projections.as_slice() {
                                [] => connect(&mut graph, (id, p.local), slot),
                                [Projection::Field(k)] if *k < 64 => {
                                    graph.entry((id, p.local)).or_default().mask |= 1 << k
                                }
                                _ => graph.entry((id, p.local)).or_default().fixed = true,
                            }
                            continue;
                        }
                        Op::Use(Operand::Local(i)) if eligible(&f.locals[*i].ty) => {
                            connect(&mut graph, (id, *i), slot);
                            continue;
                        }
                        Op::Aggregate(_) if eligible(&f.locals[dst.local].ty) => continue,
                        _ => (),
                    }
                }
                if eligible(&f.locals[dst.local].ty) {
                    graph.entry(slot).or_default().fixed = true;
                }
                if let Op::Call(target, _) = operation {
                    let callee = &program.functions[*target];
                    if eligible(&callee.result) {
                        graph
                            .entry((*target, callee.locals.len()))
                            .or_default()
                            .fixed = true;
                    }
                    for &p in &callee.parameters {
                        if eligible(&program.functions[*target].locals[p].ty) {
                            graph.entry((*target, p)).or_default().fixed = true;
                        }
                    }
                }
            }
            for i in mir::dataflow::uses(t) {
                if eligible(&f.locals[i].ty) {
                    graph.entry((id, i)).or_default().fixed = true;
                }
            }
        }
    }
    let mut seen = BTreeSet::new();
    let mut plans = BTreeMap::new();
    for &root in graph.keys() {
        if !seen.insert(root) {
            continue;
        }
        let mut group = vec![root];
        let mut mask = 0u64;
        let mut fixed = false;
        let mut cursor = 0;
        while cursor < group.len() {
            let node = &graph[&group[cursor]];
            fixed |= node.fixed;
            mask |= node.mask;
            group.extend(node.peers.iter().copied().filter(|p| seen.insert(*p)));
            cursor += 1;
        }
        let f = &program.functions[root.0];
        let ty = f.locals.get(root.1).map_or(&f.result, |l| &l.ty);
        let Type::Tuple(fields) = ty else {
            continue;
        };
        if !fixed && mask != 0 && (mask.count_ones() as usize) < fields.len() {
            plans.extend(group.into_iter().map(|slot| (slot, mask)));
        }
    }
    plans
}

fn narrow<T: Clone>(fields: &[T], mask: u64) -> Vec<T> {
    fields
        .iter()
        .enumerate()
        .filter(|(i, _)| mask & (1 << i) != 0)
        .map(|(_, x)| x.clone())
        .collect()
}

pub(super) fn apply(program: &mut Program, plans: &BTreeMap<Slot, u64>) {
    for (&(id, i), &mask) in plans {
        let f = &mut program.functions[id];
        let ty = f.locals.get_mut(i).map_or(&mut f.result, |l| &mut l.ty);
        let Type::Tuple(fields) = ty else {
            unreachable!()
        };
        let mut kept = narrow(fields, mask);
        *ty = if kept.len() == 1 {
            kept.remove(0)
        } else {
            Type::Tuple(kept)
        };
    }
    for (id, f) in program.functions.iter_mut().enumerate() {
        for block in &mut f.blocks {
            let T::Evaluate {
                operation,
                destination,
                ..
            } = &mut block.terminator
            else {
                continue;
            };
            match operation {
                Op::Aggregate(args) => {
                    if let Some(&mask) = plans.get(&(id, destination.local)) {
                        let mut kept = narrow(args, mask);
                        *operation = if kept.len() == 1 {
                            Op::Use(kept.remove(0))
                        } else {
                            Op::Aggregate(kept)
                        };
                    }
                }
                Op::Copy(p) => {
                    if let ([Projection::Field(k)], Some(&mask)) =
                        (p.projections.as_slice(), plans.get(&(id, p.local)))
                    {
                        let rank = (mask & ((1u64 << k) - 1)).count_ones();
                        p.projections = if mask.count_ones() == 1 {
                            vec![]
                        } else {
                            vec![Projection::Field(rank as usize)]
                        };
                    }
                }
                _ => (),
            }
        }
    }
}
