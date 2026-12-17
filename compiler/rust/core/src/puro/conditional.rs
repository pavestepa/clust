//! If-convert a guarded scalar update in a loop. The condition and checked
//! operation retain their evaluation order. Only already initialized integer
//! locals can be read on the extra path. A neutral term cannot change the
//! accumulator or cause a new arithmetic failure.
use super::ranges::exposed;
use crate::hir::{Type, Value};
use crate::mir::{Function, Operand, Operation as Op, Terminator as T};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Default)]
pub(crate) struct Guards {
    pub branches: BTreeSet<usize>,
    /// RHS copy -> (predicate, neutral integer literal).
    pub terms: BTreeMap<usize, (usize, i8)>,
}

struct Flow<'a> {
    f: &'a Function,
    pred: Vec<Vec<usize>>,
    exposed: BTreeSet<usize>,
}

impl Flow<'_> {
    fn single(&self, pc: usize) -> Option<&T> {
        (self.pred[pc].len() == 1 && pc != self.f.entry).then_some(&self.f.blocks[pc].terminator)
    }

    fn copy(&self, pc: usize) -> Option<(usize, usize, usize)> {
        let T::Evaluate {
            operation: Op::Copy(p),
            destination,
            next,
            ..
        } = self.single(pc)?
        else {
            return None;
        };
        (p.projections.is_empty() && destination.projections.is_empty()).then_some((
            p.local,
            destination.local,
            *next,
        ))
    }

    fn unit(&self, pc: usize) -> Option<(usize, usize)> {
        let T::Evaluate {
            operation: Op::Use(Operand::Constant(Value::Unit)),
            destination,
            next,
            ..
        } = self.single(pc)?
        else {
            return None;
        };
        let T::Goto(join) = self.single(*next)? else {
            return None;
        };
        destination
            .projections
            .is_empty()
            .then_some((destination.local, *join))
    }

    // Follow every predecessor up to a successful definition. A kill on
    // even one path forbids speculating the read on the skipped branch.
    fn ready(&self, at: usize, local: usize) -> bool {
        let mut work = vec![at];
        let mut seen = BTreeSet::new();
        while let Some(k) = work.pop() {
            if !seen.insert(k) {
                continue;
            }
            if seen.len() > 512 || (k == self.f.entry && !self.f.parameters.contains(&local)) {
                return false;
            }
            for &p in &self.pred[k] {
                match &self.f.blocks[p].terminator {
                    T::EndStorage { locals, .. } if locals.contains(&local) => return false,
                    T::Evaluate {
                        destination,
                        next,
                        unwind,
                        ..
                    } if destination.local == local
                        && destination.projections.is_empty()
                        && *next == k
                        && *unwind != k =>
                    {
                        continue
                    }
                    T::Evaluate {
                        operation: Op::Move(src),
                        ..
                    } if src.local == local => return false,
                    _ => work.push(p),
                }
            }
        }
        true
    }

    fn update(&self, pc: usize, yes: usize, no: usize) -> Option<(usize, i8)> {
        let T::CheckPlace { place, next, .. } = self.single(yes)? else {
            return None;
        };
        let lhs = *next;
        let (acc, a, rhs) = self.copy(lhs)?;
        let (term, b, op) = self.copy(rhs)?;
        let T::Evaluate {
            operation: Op::Binary(kind, Operand::Local(x), Operand::Local(y)),
            destination,
            next,
            ..
        } = self.single(op)?
        else {
            return None;
        };
        let neutral = match *kind {
            "+" | "-" | "|" | "^" => 0,
            "*" => 1,
            "&" => -1,
            _ => return None,
        };
        if !place.projections.is_empty()
            || place.local != acc
            || place != destination
            || (*x, *y) != (a, b)
            || a == b
            || [acc, term].iter().any(|k| [a, b].contains(k))
            || self.f.parameters.iter().any(|k| [a, b, acc].contains(k))
        {
            return None;
        }
        // The extra stores may only overwrite private arithmetic temporaries.
        if self.f.blocks.iter().enumerate().any(|(i, block)| {
            matches!(&block.terminator, T::Evaluate{destination,..}
                if (destination.local==a && i!=lhs) || (destination.local==b && i!=rhs))
        }) {
            return None;
        }
        for k in [acc, term, a, b] {
            let local = &self.f.locals[k];
            if local.view.is_some()
                || !matches!(local.ty, Type::Integer(_))
                || self.exposed.contains(&k)
                || local.ty != self.f.locals[acc].ty
                || self.f.drop_reads.contains(&k)
            {
                return None;
            }
        }
        let T::EndStorage { locals, next } = self.single(*next)? else {
            return None;
        };
        let skip = self.unit(no)?;
        if locals.as_slice() != [a, b] || self.unit(*next)? != skip {
            return None;
        }
        // Restrict the profitability assumption to repeated updates.
        let mut work = vec![skip.1];
        let mut seen = BTreeSet::new();
        while let Some(k) = work.pop() {
            if k == pc {
                return (self.ready(pc, acc) && self.ready(pc, term)).then_some((rhs, neutral));
            }
            if seen.len() >= 512 {
                return None;
            }
            if seen.insert(k) {
                work.extend(self.f.blocks[k].terminator.successors());
            }
        }
        None
    }
}

pub(crate) fn select(f: &Function, explain: bool) -> Guards {
    let mut result = Guards::default();
    if f.blocks.len() > 2048
        || !f
            .blocks
            .iter()
            .any(|b| matches!(b.terminator, T::CheckPlace { .. }))
    {
        return result;
    }
    let mut pred = vec![vec![]; f.blocks.len()];
    for (pc, block) in f.blocks.iter().enumerate() {
        for k in block.terminator.successors() {
            pred[k].push(pc);
        }
    }
    let flow = Flow {
        f,
        pred,
        exposed: exposed(f),
    };
    for (pc, block) in f.blocks.iter().enumerate() {
        let T::Branch {
            condition: Operand::Local(cond),
            yes,
            no,
        } = block.terminator
        else {
            continue;
        };
        if let Some((rhs, neutral)) = flow.update(pc, yes, no) {
            result.branches.insert(pc);
            result.terms.insert(rhs, (cond, neutral));
            if explain {
                eprintln!(
                    "PURO {}: guarded scalar update b{pc}, neutral {neutral}",
                    f.name
                );
            }
            if result.terms.len() == 16 {
                break;
            }
        }
    }
    result
}
