//! Suspension effects over selected call entries. Keep these separate from ownership effects.
use super::*;
use clust_frontend::source::Diagnostic;

pub fn wait(operation: &Operation) -> bool {
    matches!(
        operation,
        Operation::Unary(
            "task_yield" | "task_sleep" | "task_join" | "task_cancel" | "tcp_accept",
            _
        ) | Operation::Binary(
            "file_read_block"
                | "file_write_block"
                | "socket_read_block"
                | "socket_write_block"
                | "tcp_listen"
                | "tcp_connect",
            ..
        ) | Operation::Spawn(..)
    )
}

pub fn callee(operation: &Operation) -> Option<usize> {
    match operation {
        Operation::Call(id, _)
        | Operation::CallStorage { function: id, .. }
        | Operation::CallView { function: id, .. } => Some(*id),
        _ => None,
    }
}
fn local_effect(operation: &Operation) -> bool {
    wait(operation) || matches!(operation, Operation::CallIndirect(_, _, c) if c.async_effect)
}

pub fn suspends(operation: &Operation, effects: &[bool]) -> bool {
    local_effect(operation)
        || callee(operation).is_some_and(|target| effects[target])
        || matches!(operation, Operation::CallIndirect(_, _, contract)
            if contract.targets.iter().any(|target| effects[*target]))
}

pub fn infer(program: &Program) -> Vec<bool> {
    let mut effects: Vec<_> =
        program
            .functions
            .iter()
            .map(|f| {
                f.async_effect || f.blocks.iter().any(|b| matches!(
                    &b.terminator, Terminator::Evaluate { operation, .. } if local_effect(operation)
                ))
            })
            .collect();
    // Synchronous programs need no graph allocation. A spawn is a local
    // effect. Only calls, including indirect targets, transmit suspension.
    if effects.contains(&true) && effects.contains(&false) {
        calls::propagate(&calls::dependencies(program), &mut effects);
    }
    effects
}

/// Values needed by either the success continuation or the original failure
/// edge. The destination is written by the successful operation, not retained
/// from before it. This deliberately preserves any old value needed on failure.
pub fn retained(
    function: &Function,
    block: BlockId,
    liveness: &dataflow::Liveness,
) -> dataflow::Locals {
    let Terminator::Evaluate {
        destination,
        next,
        unwind,
        ..
    } = &function.blocks[block].terminator
    else {
        unreachable!("suspension must be at an evaluation")
    };
    let mut values = liveness.live_in[*next].clone();
    if destination.projections.is_empty() {
        values.remove(&destination.local);
    }
    values.extend(&liveness.live_in[*unwind]);
    values
}

fn scalar(ty: &Type) -> bool {
    matches!(
        ty,
        Type::Unit | Type::Bool | Type::Char | Type::Integer(_) | Type::F32 | Type::F64 | Type::Str
    )
}

/// Scalars and tuples of them, such as copy-in/copy-out results.
fn plain(ty: &Type) -> bool {
    match ty {
        Type::Tuple(fields) => fields.iter().all(plain),
        ty => scalar(ty),
    }
}

pub fn scalar_abi(program: &Program) -> bool {
    program.functions.iter().all(|function| {
        scalar(&function.result)
            && function
                .locals
                .iter()
                .all(|local| local.view.is_none() && scalar(&local.ty))
    })
}
/// Closed, synchronous scalar entries may be transferred to a worker. Their
/// complete call graph must own all values, contain no foreign calls, and
/// perform no blocking or ordered console operations.
pub fn movable_tasks(program: &Program, effects: &[bool]) -> Vec<bool> {
    let mut movable = program
        .functions
        .iter()
        .enumerate()
        .map(|(id, function)| {
            !effects[id]
                && function.foreign_import.is_none()
                && function.c_export.is_none()
                && plain(&function.result)
                && function.result_view.is_none()
                // Borrows of the function's own locals stay on the worker's
                // stack; only borrowed parameters point into another frame.
                && function
                    .locals
                    .iter()
                    .all(|local| plain(&local.ty))
                && function
                    .parameters
                    .iter()
                    .all(|p| function.locals[*p].view.is_none())
                && function.blocks.iter().all(|block| {
                    !matches!(
                        &block.terminator,
                        Terminator::Evaluate {
                            operation: Operation::CallIndirect(..)
                                | Operation::CallStorage { .. }
                                | Operation::CallView { .. }
                                | Operation::StorageView { .. }
                                | Operation::Unary("io_print" | "io_println" | "write_byte", _),
                            ..
                        }
                    )
                })
        })
        .collect::<Vec<_>>();
    loop {
        let mut changed = false;
        for (id, function) in program.functions.iter().enumerate() {
            if movable[id] && function.blocks.iter().any(|block| matches!(&block.terminator, Terminator::Evaluate { operation: Operation::Call(target,_), .. } if !movable[*target])) {
                movable[id] = false;
                changed = true;
            }
        }
        if !changed {
            return movable;
        }
    }
}
/// Loop-bearing scalar callees can form a worker phase of a suspending caller.
/// Kahn's algorithm avoids assuming that block numbers encode execution order.
pub fn worker_phases(program: &Program, movable: &[bool]) -> Vec<bool> {
    program
        .functions
        .iter()
        .zip(movable)
        .map(|(f, &safe)| {
            if !safe {
                return false;
            }
            let mut incoming = vec![0usize; f.blocks.len()];
            for block in &f.blocks {
                for next in block.terminator.successors() {
                    incoming[next] += 1;
                }
            }
            let mut roots: Vec<_> = (0..incoming.len()).filter(|&i| incoming[i] == 0).collect();
            let mut removed = 0;
            while let Some(i) = roots.pop() {
                removed += 1;
                for next in f.blocks[i].terminator.successors() {
                    incoming[next] -= 1;
                    if incoming[next] == 0 {
                        roots.push(next);
                    }
                }
            }
            removed < f.blocks.len()
        })
        .collect()
}

pub fn requires_runtime(program: &Program, effects: &[bool]) -> bool {
    effects.iter().any(|effect| *effect)
        || program.functions.iter().any(|function| {
            function.result.contains_task()
                || function.locals.iter().any(|local| local.ty.contains_task())
        })
        || program
            .classes
            .values()
            .any(|class| class.fields.iter().any(|field| field.ty.contains_task()))
}

fn reachable_entries(program: &Program) -> Vec<bool> {
    let mut reachable = vec![false; program.functions.len()];
    let mut pending = program.main.into_iter().collect::<Vec<_>>();
    pending.extend(
        program
            .functions
            .iter()
            .enumerate()
            .filter_map(|(id, function)| {
                (function.c_export.is_some() || function.name.contains(".$drop")).then_some(id)
            }),
    );
    while let Some(id) = pending.pop() {
        if std::mem::replace(&mut reachable[id], true) {
            continue;
        }
        for block in &program.functions[id].blocks {
            if let Terminator::Evaluate { operation, .. } = &block.terminator {
                if let Some(target) = callee(operation) {
                    pending.push(target);
                }
                if let Operation::CallIndirect(_, _, contract) = operation {
                    pending.extend(contract.targets.iter().copied());
                }
                if let Operation::Spawn(target, _) = operation {
                    pending.push(*target);
                }
            }
        }
    }
    reachable
}

/// The resource ABI is owner-local. Reject unsupported incoming and outgoing
/// loans, indirect effects and suspending destructor paths explicitly.
pub fn validate(program: &Program, effects: &[bool]) -> Result<(), Diagnostic> {
    if !effects.iter().any(|&effect| effect) {
        return Ok(());
    }
    let reachable = reachable_entries(program);
    for (id, function) in program.functions.iter().enumerate() {
        if effects[id] && function.c_export.is_some() {
            return Err(Diagnostic::new(
                "E0950",
                "C exports cannot suspend",
                function.span,
            ));
        }
        for block in &function.blocks {
            if let Terminator::Evaluate { operation, .. } = &block.terminator {
                match operation {
                    Operation::CallIndirect(_, _, contract)
                        if (contract.targets.is_empty() && reachable[id])
                            || (!contract.async_effect
                                && contract.targets.iter().any(|target| effects[*target])) =>
                    {
                        return Err(Diagnostic::new("E0950", "indirect native calls require known targets and an async callable effect for suspending targets", block.span));
                    }
                    Operation::Binary("weak_access", ..) => {
                        return Err(Diagnostic::new(
                            "E0950",
                            "weak callback dispatch is not supported in native async programs yet",
                            block.span,
                        ));
                    }
                    _ => {}
                }
            }
        }
        if !effects[id] {
            continue;
        }
        if function.name.contains(".$drop")
            || function.result_view.is_some()
            || function.result.contains_views()
            || function.locals.iter().any(|l| l.ty.contains_views())
        {
            return Err(Diagnostic::new(
                "E0950",
                "suspending destructors and borrowed result/storage contracts are not supported",
                function.span,
            ));
        }
        if !function.async_effect {
            let site = function.blocks.iter().find(|block| matches!(
                &block.terminator, Terminator::Evaluate { operation, .. } if suspends(operation, effects)
            )).map_or(function.span, |block| block.span);
            return Err(Diagnostic::new(
                "E0950",
                "a suspending call requires an explicit async result on its caller",
                site,
            ));
        }
        let liveness = dataflow::liveness(function);
        for (block_id, block) in function.blocks.iter().enumerate() {
            let Terminator::Evaluate {
                operation,
                destination,
                ..
            } = &block.terminator
            else {
                continue;
            };
            if !suspends(operation, effects) {
                continue;
            }
            let supported = wait(operation)
                || matches!(operation, Operation::Call(..))
                || matches!(operation, Operation::CallIndirect(_, _, h::CallContract { view: None, storage, .. }) if storage.is_empty());
            if !destination.projections.is_empty()
                || function.locals[destination.local].view.is_some()
                || !supported
            {
                return Err(Diagnostic::new(
                    "E0950",
                    "unsupported suspension destination or call contract",
                    block.span,
                ));
            }
            if retained(function, block_id, &liveness)
                .iter()
                .any(|&local| matches!(function.locals[local].ty, Type::Pointer { .. }))
            {
                return Err(Diagnostic::new(
                    "E0950",
                    "a raw pointer cannot remain live across suspension yet",
                    block.span,
                ));
            }
            if dataflow::consumed(function, operation)
                .iter()
                .any(|place| !place.projections.is_empty())
            {
                return Err(Diagnostic::new(
                    "E0950",
                    "suspending calls require staged owned arguments",
                    block.span,
                ));
            }
        }
    }
    Ok(())
}
