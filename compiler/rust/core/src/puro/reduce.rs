//! Propose feeding each indexed write directly into a wrapping sum.
//! A matching shape alone is insufficient. The proof checks the entire result.
use super::{proof, Demand, Obligation, Summary};
use crate::hir::{Local, Type, Value};
use crate::mir::{Block, Function, Operand, Operation as Op, Place, Projection, Terminator as T};
use clust_semantics::{Integer, IntegerType as I};

fn zero() -> Operand {
    Operand::Constant(Value::Integer(Integer::from_bits(I::U64, 0)))
}

pub(super) fn propose(f: &Function, facts: &Summary) -> Result<Function, &'static str> {
    if f.async_effect
        || f.foreign_import.is_some()
        || f.c_export.is_some()
        || f.result_view.is_some()
        || f.result != Type::Integer(I::U64)
        || f.parameters
            .iter()
            .any(|&p| f.locals[p].ty != Type::Integer(I::U64))
        || f.locals.len() > 256
        || f.blocks.len() > 512
        || f.locals.iter().any(|l| {
            l.view.is_some()
                || !match &l.ty {
                    Type::Integer(I::U64 | I::Usize) | Type::Bool => true,
                    Type::Array(element, 1..=128) => **element == Type::Integer(I::U64),
                    _ => false,
                }
        })
    {
        return Err("unsupported signature, storage or size");
    }
    if facts.obligations.iter().any(|(_, o)| {
        matches!(
            o,
            Obligation::Call | Obligation::Opaque | Obligation::MayFault
        )
    }) {
        return Err("observable or unknown operation");
    }
    let array = |i: usize| matches!(f.locals[i].ty, Type::Array(..));
    let mut stores = vec![];
    let mut reads = vec![];
    for block in &f.blocks {
        if let T::Evaluate {
            operation,
            destination,
            ..
        } = &block.terminator
        {
            if array(destination.local) && !destination.projections.is_empty() {
                stores.push(destination.local);
            }
            if let Op::Copy(p) = operation {
                if array(p.local) && !p.projections.is_empty() {
                    reads.push(p.local);
                }
            }
        }
    }
    if stores.len() != 1 || stores != reads || facts.demand[stores[0]] != Demand::Indexed {
        return Err("requires one indexed producer and one consumer");
    }

    let mut next = f.clone();
    let sum = next.locals.len();
    next.locals.push(Local {
        name: "<PURO sum>".into(),
        ty: f.result.clone(),
        view: None,
        mutable: true,
        span: f.span,
    });
    next.cleanup.add_local(0);
    let mut failure = None;
    for block in &mut next.blocks {
        match &mut block.terminator {
            T::Evaluate {
                operation,
                destination,
                next,
                unwind,
            } if array(destination.local) => {
                if destination.projections.is_empty() {
                    if !matches!(operation, Op::Use(_) | Op::Copy(_) | Op::Aggregate(_)) {
                        return Err("unsupported array producer");
                    }
                    block.terminator = T::Goto(*next);
                } else {
                    let Op::Use(value) = operation else {
                        return Err("unsupported store");
                    };
                    if !matches!(destination.projections.as_slice(), [Projection::Index(_)]) {
                        return Err("unsupported projection");
                    }
                    *operation = Op::Binary("+", Operand::Local(sum), value.clone());
                    *destination = Place::local(sum);
                    failure = Some(*unwind);
                }
            }
            T::Evaluate {
                operation: op @ Op::Copy(_),
                ..
            } => {
                if matches!(op, Op::Copy(p) if array(p.local)) {
                    *op = Op::Use(zero());
                }
            }
            T::CheckPlace { place, next, .. } if array(place.local) => {
                block.terminator = T::Goto(*next)
            }
            T::Return(value) => *value = Operand::Local(sum),
            _ => {}
        }
    }
    if next.blocks.iter().any(|b| {
        crate::mir::dataflow::uses(&b.terminator)
            .into_iter()
            .any(|i| i != sum && array(i))
    }) {
        return Err("array escapes");
    }
    next.entry = next.blocks.len();
    next.blocks.push(Block {
        span: f.span,
        terminator: T::Evaluate {
            operation: Op::Use(zero()),
            destination: Place::local(sum),
            next: f.entry,
            unwind: failure.ok_or("missing producer")?,
        },
    });
    if !proof::equivalent(f, &next) {
        return Err("could not prove equivalent execution");
    }
    Ok(next)
}
