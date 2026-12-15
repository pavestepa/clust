//! Translation validation for one closed, wrapping, unsigned fragment.
//! Interned terms give structural equality without sampling parameter values.
//! Reject unknown control, effects, invalid indices and exhausted budgets.
use crate::hir::Value;
use crate::mir::{Function, Operand, Operation as Op, Place, Projection, Terminator as T};
use std::collections::BTreeMap;

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Term {
    Input(usize),
    Literal(u64),
    Expr(usize),
}

type Terms = BTreeMap<(&'static str, Term, Term), usize>;

#[derive(Clone)]
enum Slot {
    Scalar(Term),
    Array(Vec<Term>),
}

impl Slot {
    fn scalar(&self) -> Option<Term> {
        match self {
            Self::Scalar(t) => Some(*t),
            _ => None,
        }
    }
}

type State = [Option<Slot>];

fn operand(state: &State, arg: &Operand) -> Option<Slot> {
    match arg {
        Operand::Local(i) => state[*i].clone(),
        Operand::Constant(Value::Integer(n)) => {
            Some(Slot::Scalar(Term::Literal(n.bits().try_into().ok()?)))
        }
        _ => None,
    }
}

fn index(state: &State, place: &Place) -> Option<usize> {
    let [Projection::Index(i)] = place.projections.as_slice() else {
        return None;
    };
    let Term::Literal(n) = state[*i].as_ref()?.scalar()? else {
        return None;
    };
    usize::try_from(n).ok()
}

fn read(state: &State, p: &Place) -> Option<Slot> {
    let slot = state[p.local].as_ref()?;
    if p.projections.is_empty() {
        return Some(slot.clone());
    }
    let Slot::Array(values) = slot else {
        return None;
    };
    Some(Slot::Scalar(*values.get(index(state, p)?)?))
}

fn eval(state: &State, op: &Op, terms: &mut Terms) -> Option<Slot> {
    match op {
        Op::Copy(p) => read(state, p),
        Op::Use(a) => operand(state, a),
        Op::Aggregate(items) => Some(Slot::Array(
            items
                .iter()
                .map(|a| operand(state, a)?.scalar())
                .collect::<Option<_>>()?,
        )),
        Op::Binary(op @ ("+" | "-" | "*" | "&" | "|" | "^" | "<"), a, b) => {
            let (left, right) = (operand(state, a)?.scalar()?, operand(state, b)?.scalar()?);
            if let (Term::Literal(x), Term::Literal(y)) = (left, right) {
                let n = match *op {
                    "+" => x.wrapping_add(y),
                    "-" => x.wrapping_sub(y),
                    "*" => x.wrapping_mul(y),
                    "&" => x & y,
                    "|" => x | y,
                    "^" => x ^ y,
                    "<" => u64::from(x < y),
                    _ => return None,
                };
                return Some(Slot::Scalar(Term::Literal(n)));
            }
            let next = terms.len();
            let id = *terms.entry((op, left, right)).or_insert(next);
            Some(Slot::Scalar(Term::Expr(id)))
        }
        _ => None,
    }
}

fn trace(f: &Function, terms: &mut Terms) -> Option<Term> {
    let mut state = vec![None; f.locals.len()];
    for &p in &f.parameters {
        state[p] = Some(Slot::Scalar(Term::Input(p)));
    }
    let mut pc = f.entry;
    for _ in 0..8192 {
        pc = match &f.blocks[pc].terminator {
            T::EndStorage { locals, next } => {
                for &i in locals {
                    state[i] = None;
                }
                *next
            }
            T::Goto(next) => *next,
            T::CheckPlace { place, next, .. } => {
                read(&state, place)?;
                *next
            }
            T::Evaluate {
                operation,
                destination,
                next,
                ..
            } => {
                let value = eval(&state, operation, terms)?;
                if destination.projections.is_empty() {
                    state[destination.local] = Some(value);
                } else {
                    let i = index(&state, destination)?;
                    let Slot::Array(array) = state[destination.local].as_mut()? else {
                        return None;
                    };
                    *array.get_mut(i)? = value.scalar()?;
                }
                *next
            }
            T::Branch { condition, yes, no } => match operand(&state, condition)?.scalar()? {
                Term::Literal(0) => *no,
                Term::Literal(1) => *yes,
                _ => return None,
            },
            T::Return(a) => return operand(&state, a)?.scalar(),
            _ => return None,
        };
    }
    None
}

pub(super) fn equivalent(source: &Function, candidate: &Function) -> bool {
    let mut terms = Terms::new();
    let Some(result) = trace(source, &mut terms) else {
        return false;
    };
    trace(candidate, &mut terms) == Some(result)
}
