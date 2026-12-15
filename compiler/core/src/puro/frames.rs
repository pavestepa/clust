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

// Upper bound for the native header and scalar slots, including padding.
// Nested slots are counted separately in reverse dependency order.
fn own_words(f: &Function) -> Option<usize> {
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
    Some(2 + f.locals.len())
}

pub(crate) fn select(program: &Program, effects: &[bool]) -> Vec<FramePlan> {
    const MAX_WORDS: usize = 64;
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
