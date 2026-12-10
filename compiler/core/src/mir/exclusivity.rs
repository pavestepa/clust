//! Research experiment: the single-active-reference rule.
//!
//! `CLUST_EXCLUSIVITY` selects the rule for the whole compilation:
//!
//! - unset: current COLI rules; shared reads coexist.
//! - `strict`: every borrow is exclusive while it is used later, reads
//!   included. A borrow stored in a closure environment or held across a
//!   suspension point stays live, and so active, until its last use.
//!   `Cell<T>` and weak targets are exempt. Dynamic indices are rejected
//!   statically, as today.
//! - `check`: `strict`, but two places that differ only by a dynamic index
//!   are accepted and a runtime check traps if the indices are equal.
//! - `nocheck`: like `check` without the runtime check; LLVM drops
//!   `noalias` from the parameters of the callees involved.
//!
//! The experiment is described in `docs/research/single-active-reference.md`.
use super::*;
use std::sync::OnceLock;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    Current,
    Strict,
    Checked,
    Unchecked,
}

pub fn mode() -> Mode {
    static MODE: OnceLock<Mode> = OnceLock::new();
    *MODE.get_or_init(|| match std::env::var("CLUST_EXCLUSIVITY").as_deref() {
        Ok("strict") => Mode::Strict,
        Ok("check") => Mode::Checked,
        Ok("nocheck") => Mode::Unchecked,
        _ => Mode::Current,
    })
}

/// Reads are exclusive too.
pub fn single_active() -> bool {
    mode() != Mode::Current
}

/// Places that differ only by a dynamic index are accepted.
pub fn dynamic_indices() -> bool {
    matches!(mode(), Mode::Checked | Mode::Unchecked)
}

/// Types for which the rule is relaxed: `Cell<T>` and weak targets.
pub fn exempt(f: &Function, ty: &Type) -> bool {
    let Type::Class { .. } = ty else {
        return false;
    };
    let key = ty.class_key();
    key.starts_with("core.cell.")
        || key.contains("$core_cell")
        || f.blocks.iter().any(|b| {
            matches!(&b.terminator, Terminator::Evaluate {
                operation: Operation::Unary("weak_identity", Operand::Address(p)),
                ..
            } if verify::place_type(f, p).is_some_and(|t| matches!(t, Type::Class { .. }) && t.class_key() == key))
        })
}

/// The first position where two places select array elements by indices
/// that are not known to differ, when every other projection matches.
pub fn index_pair(a: &Place, b: &Place) -> Option<(Operand, Operand)> {
    if a.local != b.local {
        return None;
    }
    let index = |p: &Projection| match p {
        Projection::Index(local) => Some(Operand::Local(*local)),
        Projection::ConstantIndex(value) => Some(Operand::Constant(Value::Integer(
            clust_semantics::Integer::from_bits(
                clust_semantics::IntegerType::Usize,
                u128::from(*value),
            ),
        ))),
        _ => None,
    };
    for (x, y) in a.projections.iter().zip(&b.projections) {
        if x == y {
            continue;
        }
        let (Some(i), Some(j)) = (index(x), index(y)) else {
            return None;
        };
        if matches!(
            (x, y),
            (Projection::ConstantIndex(_), Projection::ConstantIndex(_))
        ) {
            return None;
        }
        return Some((i, j));
    }
    None
}

/// A dynamic overlap accepted under `check` or `nocheck`: the access at
/// `block` may reach the element borrowed by `loan` when `left == right`.
#[derive(Clone, Debug)]
pub struct Dynamic {
    pub block: BlockId,
    pub loan: BlockId,
    pub left: Operand,
    pub right: Operand,
}

/// Inserts `assert(left != right)` before each accessing block (`check`).
pub fn insert_checks(program: &Program) -> Program {
    if mode() == Mode::Current {
        return disjoint::insert_checks(program);
    }
    let mut result = program.clone();
    if mode() != Mode::Checked {
        return result;
    }
    for f in &mut result.functions {
        let found = borrow_check::dynamic_overlaps(f);
        for d in found {
            let Terminator::Evaluate { unwind, .. } = f.blocks[d.block].terminator else {
                continue;
            };
            let span = f.blocks[d.block].span;
            let moved = f.blocks[d.block].clone();
            f.blocks.push(moved);
            let access = f.blocks.len() - 1;
            let flag = f.locals.len();
            f.locals.push(crate::hir::Local {
                name: "<exclusivity>".into(),
                ty: Type::Bool,
                mutable: true,
                view: None,
                span,
            });
            f.locals.push(crate::hir::Local {
                name: "<exclusivity>".into(),
                ty: Type::Unit,
                mutable: true,
                view: None,
                span,
            });
            f.cleanup.owners.extend([0, 0]);
            f.blocks.push(Block {
                terminator: Terminator::Evaluate {
                    operation: Operation::Unary("assert", Operand::Local(flag)),
                    destination: Place::local(flag + 1),
                    next: access,
                    unwind,
                },
                span,
            });
            let assert = f.blocks.len() - 1;
            f.blocks[d.block].terminator = Terminator::Evaluate {
                operation: Operation::Binary("!=", d.left, d.right),
                destination: Place::local(flag),
                next: assert,
                unwind,
            };
            for block in &mut f.blocks {
                if let Terminator::EndStorage { locals, .. } = &mut block.terminator {
                    if locals.len() == flag {
                        locals.extend([flag, flag + 1]);
                    }
                }
            }
        }
    }
    result
}

/// Callees that receive a borrow accepted through a dynamic overlap
/// (`nocheck`); they must not claim `noalias`.
pub fn aliased_callees(program: &Program) -> Vec<bool> {
    let mut aliased = vec![false; program.functions.len()];
    if mode() != Mode::Unchecked {
        return aliased;
    }
    for f in &program.functions {
        for d in borrow_check::dynamic_overlaps(f) {
            let Terminator::Evaluate { destination, .. } = &f.blocks[d.loan].terminator else {
                continue;
            };
            let holder = destination.local;
            for block in &f.blocks {
                if let Terminator::Evaluate {
                    operation: Operation::Call(target, arguments),
                    ..
                } = &block.terminator
                {
                    if arguments.iter().any(|a| operand_local(a) == Some(holder)) {
                        aliased[*target] = true;
                    }
                }
            }
        }
    }
    aliased
}

fn operand_local(operand: &Operand) -> Option<LocalId> {
    match operand {
        Operand::Local(local) => Some(*local),
        Operand::Address(place) => Some(place.local),
        Operand::Constant(_) => None,
    }
}
