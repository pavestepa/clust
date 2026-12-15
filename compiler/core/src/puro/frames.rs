//! A suspended parent has at most one synchronous child activation at a time.
//! Share a single aligned scratch slot between eligible direct calls. Spawn,
//! indirect calls and managed payloads always retain the normal heap ABI.
use crate::hir::Type;
use crate::mir::{Function, Operation, Program, Terminator};
use std::collections::BTreeSet;

#[derive(Default)]
pub(crate) struct FramePlan {
    pub words: usize,
    pub children: BTreeSet<usize>,
}

// Upper bound for the native header and scalar slots, including padding.
// Only leaf activations can be embedded, so no recursive layout is possible.
fn leaf_words(f: &Function, effects: &[bool]) -> Option<usize> {
    let scalar = |t: &Type| {
        matches!(
            t,
            Type::Bool | Type::Unit | Type::F32 | Type::F64 | Type::Char
        ) || matches!(t,Type::Integer(i) if i.bits() <= 64)
    };
    if f.result_view.is_some()
        || !scalar(&f.result)
        || f.locals.len() > 62
        || !f.drop_reads.is_empty()
        || f.locals.iter().any(|l| l.view.is_some() || !scalar(&l.ty))
        || f.blocks.iter().any(|b| match &b.terminator {
            Terminator::Evaluate {
                operation: Operation::Call(id, _),
                ..
            } => effects[*id],
            Terminator::Evaluate {
                operation:
                    Operation::CallIndirect(..)
                    | Operation::Spawn(..)
                    | Operation::CallView { .. }
                    | Operation::CallStorage { .. },
                ..
            } => true,
            _ => false,
        })
    {
        return None;
    }
    Some(2 + f.locals.len())
}

pub(crate) fn select(program: &Program, effects: &[bool]) -> Vec<FramePlan> {
    let leaves: Vec<_> = program
        .functions
        .iter()
        .enumerate()
        .map(|(id, f)| {
            if effects[id] {
                leaf_words(f, effects)
            } else {
                None
            }
        })
        .collect();
    program
        .functions
        .iter()
        .enumerate()
        .map(|(id, f)| {
            let mut plan = FramePlan::default();
            if effects[id] {
                for b in &f.blocks {
                    if let Terminator::Evaluate {
                        operation: Operation::Call(target, _),
                        ..
                    } = b.terminator
                    {
                        if let Some(words) = leaves[target] {
                            plan.words = plan.words.max(words);
                            plan.children.insert(target);
                        }
                    }
                }
            }
            plan
        })
        .collect()
}
