//! Disjoint array elements passed to one call.
//!
//! `f(v[i], v[j])` borrows two elements of one fixed array. COLI cannot prove
//! statically that `i != j`, so the borrow checker accepts the call when the
//! two places differ only by array indices and records the pair. Before code
//! generation this pass inserts a check that traps when the indices are
//! equal. Pairs whose indices are provably different (distinct constants, or
//! `i` and `i + k` with `k != 0`) need no check. The check is a single compare
//! at the call; LLVM hoists it out of loops when both indices are invariant.
use super::*;

/// An access accepted on the condition that `left != right`. `block` is the
/// accessing block and `loan` the block that created the earlier borrow.
#[derive(Clone, Debug)]
pub struct Pair {
    pub block: BlockId,
    pub loan: BlockId,
    pub left: Operand,
    pub right: Operand,
}

/// The first position where two places select array elements by indices
/// that may be equal, when all other projections match.
fn index_pair(a: &Place, b: &Place) -> Option<(Operand, Operand)> {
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
        if matches!(
            (x, y),
            (Projection::ConstantIndex(_), Projection::ConstantIndex(_))
        ) {
            return None;
        }
        return Some((index(x)?, index(y)?));
    }
    None
}

/// `local` as `base + offset` after following single assignments.
fn linear(f: &Function, operand: &Operand) -> Option<(Option<LocalId>, i128)> {
    let mut current = operand.clone();
    let mut offset: i128 = 0;
    for _ in 0..16 {
        let local = match &current {
            Operand::Constant(Value::Integer(value)) => {
                return Some((None, offset.wrapping_add(value.bits() as i128)))
            }
            Operand::Local(local) => *local,
            _ => return None,
        };
        let definitions: Vec<_> = f
            .blocks
            .iter()
            .filter_map(|b| match &b.terminator {
                Terminator::Evaluate {
                    operation,
                    destination,
                    ..
                } if destination.local == local => Some((operation, destination)),
                _ => None,
            })
            .collect();
        let [(operation, destination)] = definitions.as_slice() else {
            return Some((Some(local), offset));
        };
        if !destination.projections.is_empty() || f.parameters.contains(&local) {
            return Some((Some(local), offset));
        }
        current = match operation {
            Operation::Use(value) | Operation::Binary("checked_index", value, _) => value.clone(),
            Operation::Copy(place) if place.projections.is_empty() => Operand::Local(place.local),
            Operation::Binary(op @ ("+" | "-"), value, amount) => {
                let Some((None, k)) = linear(f, amount) else {
                    return Some((Some(local), offset));
                };
                offset = if *op == "+" {
                    offset.wrapping_add(k)
                } else {
                    offset.wrapping_sub(k)
                };
                value.clone()
            }
            _ => return Some((Some(local), offset)),
        };
    }
    None
}

/// The indices cannot be equal: distinct constants, or one base local with
/// different offsets. Array bounds keep `i + k` from wrapping around to `i`.
fn provably_distinct(f: &Function, left: &Operand, right: &Operand) -> bool {
    match (linear(f, left), linear(f, right)) {
        // Indices are `usize`, so offsets compare modulo 2^64.
        (Some((a, x)), Some((b, y))) => a == b && x.wrapping_sub(y) as u64 != 0,
        _ => false,
    }
}

fn assigned(terminator: &Terminator) -> Option<LocalId> {
    match terminator {
        Terminator::Evaluate { destination, .. } => Some(destination.local),
        _ => None,
    }
}

/// Accepts an overlap only for two arguments of one direct call: the earlier
/// borrow is an argument temporary, the access belongs to a later argument,
/// and no index changes between them. Returns the pairs that need a check.
pub(crate) fn accept(
    f: &Function,
    loan: BlockId,
    access: BlockId,
    overlapping: &[(&Place, &Place)],
) -> Option<Vec<Pair>> {
    let Terminator::Evaluate {
        operation: Operation::Borrow(_),
        destination,
        next,
        ..
    } = &f.blocks[loan].terminator
    else {
        return None;
    };
    let holder = destination.local;
    // Only fixed arrays: every overlap is an index pair of an array place,
    // and no pair is provably the same element.
    let mut pairs = Vec::new();
    for (a, b) in overlapping {
        let (left, right) = index_pair(b, a)?;
        if let (Some((a, x)), Some((b, y))) = (linear(f, &left), linear(f, &right)) {
            if a == b && x.wrapping_sub(y) as u64 == 0 {
                return None;
            }
        }
        pairs.push((left, right));
    }
    let indices: Vec<LocalId> = pairs
        .iter()
        .filter_map(|(left, _)| match left {
            Operand::Local(local) => Some(*local),
            _ => None,
        })
        .collect();
    // Walk from the borrow to the access, then to the call that uses the
    // argument temporary; the earlier index may not change on the way.
    let mut current = *next;
    let mut reached_access = false;
    for _ in 0..256 {
        if current == access {
            reached_access = true;
        }
        let terminator = &f.blocks[current].terminator;
        if let Terminator::Evaluate {
            operation: Operation::Call(_, arguments),
            ..
        } = terminator
        {
            let passes = arguments
                .iter()
                .any(|a| matches!(a, Operand::Address(p) if p.local == holder));
            return (reached_access && passes).then(|| {
                pairs
                    .into_iter()
                    .filter(|(l, r)| !provably_distinct(f, l, r))
                    .map(|(left, right)| Pair {
                        block: access,
                        loan,
                        left,
                        right,
                    })
                    .collect()
            });
        }
        if current != access && assigned(terminator).is_some_and(|l| indices.contains(&l)) {
            return None;
        }
        current = match terminator {
            Terminator::Evaluate { next, .. } | Terminator::CheckPlace { next, .. } => *next,
            Terminator::Goto(next) => *next,
            _ => return None,
        };
    }
    None
}

/// Inserts the checks recorded by the borrow checker. Each failing check is
/// an ordinary Clust panic on the accessing block's unwind edge.
pub fn insert_checks(program: &Program) -> Program {
    let mut result = program.clone();
    for f in &mut result.functions {
        let pairs = borrow_check::disjoint_pairs(f);
        for pair in pairs {
            let Terminator::Evaluate { unwind, .. } = f.blocks[pair.block].terminator else {
                continue;
            };
            let (first, second) = (f.blocks[pair.loan].span, f.blocks[pair.block].span);
            let span = if first.source == second.source {
                first.join(second)
            } else {
                second
            };
            let moved = f.blocks[pair.block].clone();
            f.blocks.push(moved);
            let access = f.blocks.len() - 1;
            let flag = f.locals.len();
            f.locals.push(h::Local {
                name: "<disjoint>".into(),
                ty: Type::Unit,
                mutable: true,
                view: None,
                span,
            });
            f.cleanup.owners.push(0);
            f.blocks[pair.block] = Block {
                terminator: Terminator::Evaluate {
                    operation: Operation::Binary("assert_disjoint", pair.left, pair.right),
                    destination: Place::local(flag),
                    next: access,
                    unwind,
                },
                span,
            };
            for block in &mut f.blocks {
                if let Terminator::EndStorage { locals, .. } = &mut block.terminator {
                    if locals.len() == flag {
                        locals.push(flag);
                    }
                }
            }
        }
    }
    result
}
