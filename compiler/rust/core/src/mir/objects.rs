//! Stable addresses for locally owned weak targets. A weak edge can leave
//! the activation: lookup validates the generation in the live registry,
//! and destruction removes the node before invoking user code.
use super::{Operation as Op, *};
use std::collections::{BTreeMap, BTreeSet};

/// A weak observation in any function fixes that class's representation
/// throughout the module, including inside collection elements.
pub(crate) fn identity_classes(program: &Program) -> impl Iterator<Item = String> + '_ {
    program.functions.iter().flat_map(|f| {
        f.blocks.iter().filter_map(move |block| {
            let Terminator::Evaluate {
                operation: Op::Unary("weak_identity", Operand::Address(place)),
                ..
            } = &block.terminator
            else {
                return None;
            };
            let ty @ Type::Class { .. } = verify::place_type(f, place)? else {
                return None;
            };
            Some(ty.class_key())
        })
    })
}

/// Charge aligned words conservatively, including aggregate and partial-drop
/// metadata. Reject unsupported layouts rather than guessing their size.
fn charge(f: &Function, t: &Type, depth: usize, left: &mut usize) -> Option<()> {
    *left = left.checked_sub(16)?;
    let next = depth.checked_sub(1)?;
    match t {
        Type::Integer(_) | Type::Bool | Type::Unit | Type::Char | Type::F32 | Type::F64 => {}
        Type::Tuple(fields) => {
            for field in fields {
                charge(f, field, next, left)?;
            }
        }
        Type::Class { .. } | Type::Record { .. } => {
            let fields = match t {
                Type::Record { fields, .. } => fields,
                _ => &f.classes.get(&t.class_key())?.fields,
            };
            for field in fields {
                charge(f, &field.ty, next, left)?;
            }
        }
        Type::Enum { variants, .. } => {
            for variant in variants {
                *left = left.checked_sub(16)?;
                for field in &variant.fields {
                    charge(f, field, next, left)?;
                }
            }
        }
        _ => return None,
    }
    Some(())
}

struct Graph<'a> {
    program: &'a Program,
    f: &'a Function,
    effects: &'a [effects::Summary],
    defs: Vec<Vec<usize>>,
    uses: Vec<Vec<usize>>,
}

impl Graph<'_> {
    fn local(&self, pc: usize, root: usize) -> Option<()> {
        let f = self.f;
        // A second instance at this site could coexist with the first.
        let mut active = vec![false; f.blocks.len()];
        let mut work = f.blocks[pc].terminator.successors();
        while let Some(k) = work.pop() {
            if k == pc {
                return None;
            }
            if !std::mem::replace(&mut active[k], true) {
                work.extend(f.blocks[k].terminator.successors());
            }
        }
        let mut path = vec![(root, pc)];
        let mut visited = BTreeSet::new();
        while let Some((id, def)) = path.pop() {
            if self.defs[id] != [def]
                || f.parameters.contains(&id)
                || f.locals[id].ty != f.locals[root].ty
                || visited.len() >= 512
            {
                return None;
            }
            if !visited.insert(id) {
                continue;
            }
            let whole = |p: &Place| {
                p.local == id
                    && if f.locals[id].view.is_some() {
                        p.projections == [Projection::Dereference]
                    } else {
                        p.projections.is_empty()
                    }
            };
            for &k in &self.uses[id] {
                let Terminator::Evaluate {
                    operation,
                    destination,
                    ..
                } = &f.blocks[k].terminator
                else {
                    return None;
                };
                if destination.local == id {
                    return None;
                }
                let transfer = match operation {
                    Op::Move(p) | Op::Borrow(p) if whole(p) => true,
                    Op::CompleteClass(Operand::Local(v)) | Op::Use(Operand::Local(v))
                        if *v == id =>
                    {
                        true
                    }
                    Op::Unary("weak_identity", Operand::Address(p)) if whole(p) => false,
                    Op::Identity(..) => false,
                    Op::Copy(p)
                        if p.local == id
                            && matches!(
                                f.locals[destination.local].ty,
                                Type::Bool | Type::Char | Type::Integer(_) | Type::F32 | Type::F64
                            ) =>
                    {
                        false
                    }
                    // Checked borrowed parameters cannot retain a strong
                    // owner. A whole-target replacement can move it out.
                    Op::Call(to, args) => {
                        let callee = &self.program.functions[*to];
                        if callee.foreign_import.is_some()
                            || callee.c_export.is_some()
                            || callee.result_view.is_some()
                            || callee.async_effect
                        {
                            return None;
                        }
                        for (pos, arg) in args.iter().enumerate() {
                            match arg {
                                Operand::Local(v) if *v == id => return None,
                                Operand::Address(p) if p.local == id => {
                                    if !whole(p) || self.effects[*to].parameters.get(pos)?.replace {
                                        return None;
                                    }
                                    callee.locals[*callee.parameters.get(pos)?].view?;
                                }
                                _ => {}
                            }
                        }
                        false
                    }
                    _ => return None,
                };
                if transfer {
                    if !destination.projections.is_empty() {
                        return None;
                    }
                    path.push((destination.local, k));
                }
            }
        }
        Some(())
    }
}

pub(crate) fn stack_identities(
    program: &Program,
    suspends: &[bool],
    tracked: &BTreeMap<String, usize>,
    explain: bool,
) -> BTreeMap<usize, BTreeSet<usize>> {
    let effects = effects::infer(program);
    let mut plans = BTreeMap::<usize, BTreeSet<usize>>::new();
    for (id, f) in program.functions.iter().enumerate() {
        if suspends[id] || f.blocks.len() > 8192 || f.async_effect {
            continue;
        }
        let sites = f
            .blocks
            .iter()
            .enumerate()
            .filter_map(|(pc, b)| {
                let Terminator::Evaluate {
                    operation: Op::AllocateClass(_),
                    destination,
                    ..
                } = &b.terminator
                else {
                    return None;
                };
                let ty = &f.locals[destination.local].ty;
                (destination.projections.is_empty() && tracked.contains_key(&ty.class_key()))
                    .then_some((pc, destination.local))
            })
            .take(32)
            .collect::<Vec<_>>();
        if sites.is_empty() {
            continue;
        }
        let mut g = Graph {
            program,
            f,
            effects: &effects,
            defs: vec![vec![]; f.locals.len()],
            uses: vec![vec![]; f.locals.len()],
        };
        for (k, b) in f.blocks.iter().enumerate() {
            if let Terminator::Evaluate { destination, .. } = &b.terminator {
                if destination.projections.is_empty() {
                    g.defs[destination.local].push(k);
                }
            }
            for v in dataflow::uses(&b.terminator) {
                g.uses[v].push(k);
            }
        }
        let mut budget = 2048usize;
        for (pc, root) in sites {
            let limit = budget.min(1024);
            let Some(mut left) = limit.checked_sub(32) else {
                break;
            };
            if charge(f, &f.locals[root].ty, 12, &mut left).is_some() && g.local(pc, root).is_some()
            {
                budget -= limit - left;
                plans.entry(id).or_default().insert(pc);
                if explain {
                    eprintln!(
                        "PURO {}: identity slot b{pc}, stack budget {} bytes",
                        f.name,
                        limit - left
                    );
                }
            }
        }
    }
    plans
}
