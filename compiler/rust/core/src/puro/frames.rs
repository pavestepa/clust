//! A suspended parent has at most one synchronous child activation at a time.
//! Share a single aligned scratch slot between eligible direct calls. Spawn,
//! indirect calls and managed payloads always retain the normal heap ABI.
use crate::hir::Type;
use crate::mir::{Function, Operation, Program, Terminator};
use std::collections::{BTreeSet, VecDeque};

#[derive(Default)]
pub(crate) struct FramePlan {
    pub words: usize,
    pub children: BTreeSet<usize>,
}

const MAX_WORDS: usize = 64;

// Match the scalar fields in llvm::frame::header and the native PURO planner.
// Nested child slots follow the aligned prefix in reverse dependency order.
fn own_words(f: &Function) -> Option<usize> {
    let width = |ty: &Type| match ty {
        Type::Bool | Type::Unit => Some(1),
        Type::F32 | Type::Char => Some(4),
        Type::F64 => Some(8),
        Type::Integer(i) if i.bits() <= 64 => Some(i.bits() as usize / 8),
        _ => None,
    };
    let mut bytes = 16usize;
    if f.result_view.is_some()
        || width(&f.result).is_none()
        || f.locals.len() > MAX_WORDS * 8 - bytes
        || !f.drop_reads.is_empty()
        || f.blocks.iter().any(|b| {
            matches!(
                &b.terminator,
                Terminator::Evaluate {
                    operation: Operation::CallIndirect(..)
                        | Operation::Spawn(..)
                        | Operation::CallView { .. }
                        | Operation::CallStorage { .. },
                    ..
                }
            )
        })
    {
        return None;
    }
    for local in &f.locals {
        if local.view.is_some() {
            return None;
        }
        let size = width(&local.ty)?;
        bytes = bytes.next_multiple_of(size) + size;
        if bytes > MAX_WORDS * 8 {
            return None;
        }
    }
    Some(bytes.div_ceil(8))
}

pub(crate) fn select(program: &Program, effects: &[bool]) -> Vec<FramePlan> {
    let n = program.functions.len();
    let mut plans: Vec<_> = (0..n).map(|_| FramePlan::default()).collect();
    let mut callers = vec![vec![]; n];
    let mut remaining = vec![0usize; n];
    let mut ready = VecDeque::new();
    for (id, f) in program.functions.iter().enumerate() {
        if !effects[id] {
            continue;
        }
        let mut children = BTreeSet::new();
        for b in &f.blocks {
            if let Terminator::Evaluate {
                operation: Operation::Call(target, _),
                ..
            } = b.terminator
            {
                if effects[target] {
                    children.insert(target);
                }
            }
        }
        remaining[id] = children.len();
        if children.is_empty() {
            ready.push_back(id);
        }
        for child in children {
            callers[child].push(id);
        }
    }
    // Recursive groups never become ready. A heap parent can still lend
    // storage to safe direct calls outside the group.
    while let Some(child) = ready.pop_front() {
        let Some(words) = own_words(&program.functions[child])
            .map(|w| w + plans[child].words)
            .filter(|&w| w <= MAX_WORDS)
        else {
            continue;
        };
        for &parent in &callers[child] {
            let plan = &mut plans[parent];
            plan.words = plan.words.max(words);
            plan.children.insert(child);
            remaining[parent] -= 1;
            if remaining[parent] == 0 {
                ready.push_back(parent);
            }
        }
    }
    plans
}
