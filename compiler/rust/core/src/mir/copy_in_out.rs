//! Copy-in/copy-out lowering of small `var` value parameters.
//!
//! A `var x: T` parameter of a small value type is borrowed from the caller's
//! place in checked MIR. Because COLI gives the callee exclusive access to
//! that place for the whole call, passing the value in and returning the
//! updated value with the result is equivalent on every successful path. On a
//! fault the caller's place is not written back, so it keeps the value it had
//! before the call.
//!
//! The callee takes the value as an owned local and keeps the original
//! parameter as an internal borrow of that local, so its body is unchanged.
//! Its result becomes a tuple of the declared result and the final values.
//! Each direct call copies the argument into a temporary, calls, and writes
//! the returned values back. Functions whose address is taken, suspending
//! functions and task entries keep the borrowed ABI; their direct call sites
//! copy the argument into a temporary, pass its address and write it back
//! after the call, so every direct call has the same fault behavior. Calls
//! through function values pass the place itself.
use super::*;
use crate::mir::loans::Access;

/// Size limit in bytes for copy-in/copy-out; larger values stay borrowed.
const MAX_BYTES: u64 = 16;

fn bytes(ty: &Type) -> Option<u64> {
    match ty {
        Type::Integer(i) => Some(u64::from(i.bits()) / 8),
        Type::Bool | Type::Unit => Some(1),
        Type::Char | Type::F32 => Some(4),
        Type::F64 => Some(8),
        Type::Array(element, count) => bytes(element)?.checked_mul(*count),
        Type::Tuple(fields) => fields.iter().map(bytes).sum(),
        _ => None,
    }
}

/// A borrowed parameter of this type is passed by copy-in/copy-out.
pub fn small(ty: &Type) -> bool {
    bytes(ty).is_some_and(|size| size <= MAX_BYTES)
}

// Every caller or callee change requires at least one such parameter.
// Conservatively recheck when a signature qualifies but has no direct calls.
pub(crate) fn may_rewrite(program: &Program) -> bool {
    program.functions.iter().any(|f| {
        f.parameters
            .iter()
            .any(|&p| f.locals[p].view == Some(Access::Mutable) && small(&f.locals[p].ty))
    })
}

fn converted_positions(f: &Function) -> Vec<usize> {
    f.parameters
        .iter()
        .enumerate()
        .filter(|(_, p)| f.locals[**p].view == Some(Access::Mutable) && small(&f.locals[**p].ty))
        .map(|(index, _)| index)
        .collect()
}

fn operands(operation: &Operation) -> &[Operand] {
    match operation {
        Operation::StorageView { arguments, .. }
        | Operation::CallStorage { arguments, .. }
        | Operation::CallView { arguments, .. }
        | Operation::Aggregate(arguments)
        | Operation::Enum(_, arguments)
        | Operation::Call(_, arguments)
        | Operation::Spawn(_, arguments)
        | Operation::CallIndirect(_, arguments, _) => arguments,
        Operation::CompleteClass(value)
        | Operation::Use(value)
        | Operation::Unary(_, value)
        | Operation::Cast(value, _)
        | Operation::Tag(value) => std::slice::from_ref(value),
        _ => &[],
    }
}

/// Functions whose address is taken or that start a task or a storage call:
/// callers may reach them without a direct `Call`, so their ABI is fixed.
pub fn indirect_targets(program: &Program) -> Vec<bool> {
    let mut excluded = vec![false; program.functions.len()];
    for f in &program.functions {
        for block in &f.blocks {
            let Terminator::Evaluate { operation, .. } = &block.terminator else {
                continue;
            };
            let mut values: Vec<&Operand> = operands(operation).iter().collect();
            match operation {
                Operation::Binary(_, a, b) => values.extend([a, b]),
                Operation::CallIndirect(callee, _, _) => values.push(callee),
                Operation::Spawn(id, _)
                | Operation::CallStorage { function: id, .. }
                | Operation::CallView { function: id, .. } => excluded[*id] = true,
                _ => {}
            }
            for value in values {
                if let Operand::Constant(Value::Function(id)) = value {
                    excluded[*id] = true;
                }
            }
        }
        for block in &f.blocks {
            if let Terminator::Branch {
                condition: Operand::Constant(Value::Function(id)),
                ..
            }
            | Terminator::Return(Operand::Constant(Value::Function(id))) = &block.terminator
            {
                excluded[*id] = true;
            }
        }
    }
    excluded
}

/// Functions that take the value ABI, with their converted positions.
fn plan(program: &Program) -> Vec<Vec<usize>> {
    let effects = suspension::infer(program);
    let excluded = indirect_targets(program);
    program
        .functions
        .iter()
        .enumerate()
        .map(|(id, f)| {
            if excluded[id]
                || effects[id]
                || program.main == Some(id)
                || f.foreign_import.is_some()
                || f.c_export.is_some()
                || f.result_view.is_some()
                // Unpacking field zero uses Copy. An owning result must
                // transfer directly to the caller, including Copy classes
                // whose identity would change on duplication. The caller
                // still stages small var arguments and writes back on success.
                || f.result.owns_storage()
            {
                return Vec::new();
            }
            let positions = converted_positions(f);
            if positions.is_empty() {
                return positions;
            }
            // Every direct call must pass a place at each converted position.
            let calls_ok = program.functions.iter().all(|caller| {
                caller.blocks.iter().all(|block| match &block.terminator {
                    Terminator::Evaluate {
                        operation: Operation::Call(target, arguments),
                        ..
                    } if *target == id => positions
                        .iter()
                        .all(|p| matches!(arguments.get(*p), Some(Operand::Address(_)))),
                    _ => true,
                })
            });
            if calls_ok {
                positions
            } else {
                Vec::new()
            }
        })
        .collect()
}

fn local(f: &mut Function, name: &str, ty: Type, span: Span) -> LocalId {
    f.locals.push(h::Local {
        name: name.into(),
        ty,
        mutable: true,
        view: None,
        span,
    });
    // Copyable temporaries need no cleanup; they belong to the function scope.
    f.cleanup.owners.push(0);
    f.locals.len() - 1
}

fn block(f: &mut Function, terminator: Terminator, span: Span) -> BlockId {
    f.blocks.push(Block { terminator, span });
    f.blocks.len() - 1
}

fn place_type(f: &Function, place: &Place) -> Option<Type> {
    let mut ty = f.locals[place.local].ty.clone();
    for projection in &place.projections {
        ty = match (projection, ty) {
            (Projection::Dereference, ty) => ty,
            (Projection::Field(i), Type::Tuple(fields)) => fields.get(*i)?.clone(),
            (Projection::Field(i), Type::Record { fields, .. }) => fields.get(*i)?.ty.clone(),
            (Projection::Index(_) | Projection::ConstantIndex(_), Type::Array(element, _)) => {
                *element
            }
            _ => return None,
        };
    }
    Some(ty)
}

/// Rewrites a callee so the converted parameters arrive and leave by value.
fn rewrite_callee(f: &mut Function, positions: &[usize]) {
    let span = f.span;
    let unreachable = block(f, Terminator::Unreachable, span);
    let mut values = Vec::new();
    let mut entry = f.entry;
    for &position in positions.iter().rev() {
        let parameter = f.parameters[position];
        let ty = f.locals[parameter].ty.clone();
        let value = local(f, "<copy-in>", ty, span);
        f.parameters[position] = value;
        values.insert(0, value);
        entry = block(
            f,
            Terminator::Evaluate {
                operation: Operation::Borrow(Place::local(value)),
                destination: Place::local(parameter),
                next: entry,
                unwind: unreachable,
            },
            span,
        );
    }
    f.entry = entry;
    let mut fields = vec![f.result.clone()];
    fields.extend(values.iter().map(|v| f.locals[*v].ty.clone()));
    let result = Type::Tuple(fields);
    f.result = result.clone();
    for id in 0..f.blocks.len() {
        let Terminator::Return(value) = f.blocks[id].terminator.clone() else {
            continue;
        };
        let span = f.blocks[id].span;
        let packed = local(f, "<copy-out>", result.clone(), span);
        let done = block(f, Terminator::Return(Operand::Local(packed)), span);
        let mut parts = vec![value];
        parts.extend(values.iter().map(|v| Operand::Local(*v)));
        f.blocks[id].terminator = Terminator::Evaluate {
            operation: Operation::Aggregate(parts),
            destination: Place::local(packed),
            next: done,
            unwind: unreachable,
        };
    }
}

/// The argument temporary that lowering creates for `place`, a dereference of
/// a `<temporary>` borrow, with the borrowed place and the defining block.
fn argument_borrow(f: &Function, place: &Place) -> Option<(Place, BlockId)> {
    if place.projections.first() != Some(&Projection::Dereference) {
        return None;
    }
    let local = &f.locals[place.local];
    if local.view.is_none() || local.name != "<temporary>" {
        return None;
    }
    let mut found = None;
    for (id, block) in f.blocks.iter().enumerate() {
        if let Terminator::Evaluate {
            operation,
            destination,
            ..
        } = &block.terminator
        {
            if destination.local == place.local {
                let Operation::Borrow(source) = operation else {
                    return None;
                };
                if found.is_some() || !destination.projections.is_empty() {
                    return None;
                }
                found = Some((source.clone(), id));
            }
        }
    }
    found
}

/// Copies each converted argument into a temporary before the call and writes
/// it back after a successful return. With the callee's declared `result`,
/// the temporary is passed by value and the tuple result is unpacked;
/// otherwise its address is passed.
fn rewrite_call(
    f: &mut Function,
    id: BlockId,
    positions: &[usize],
    result: Option<Type>,
    retired: &mut Vec<(LocalId, BlockId)>,
) {
    let by_value = result.is_some();
    let Terminator::Evaluate {
        operation,
        destination,
        next,
        unwind,
    } = f.blocks[id].terminator.clone()
    else {
        return;
    };
    let span = f.blocks[id].span;
    let mut operation = operation;
    let arguments = match &mut operation {
        Operation::Call(_, arguments) => arguments,
        _ => return,
    };
    let mut copies = Vec::new();
    for &position in positions {
        let Some(Operand::Address(mut place)) = arguments.get(position).cloned() else {
            continue;
        };
        let Some(ty) = place_type(f, &place) else {
            continue;
        };
        if let Some((source, definition)) = argument_borrow(f, &place) {
            // Copy straight from the borrowed place; the borrow is retired.
            let mut projections = source.projections;
            projections.extend(place.projections.drain(1..));
            retired.push((place.local, definition));
            place = Place {
                local: source.local,
                projections,
            };
        }
        let temporary = local(f, "<copy-in>", ty, span);
        arguments[position] = if by_value {
            Operand::Local(temporary)
        } else {
            Operand::Address(Place::local(temporary))
        };
        copies.push((place, temporary));
    }
    if copies.is_empty() {
        return;
    }
    // Write-back blocks run in order after the call, then continue to `next`.
    let packed = result.map(|result| {
        let mut fields = vec![result];
        fields.extend(copies.iter().map(|(_, t)| f.locals[*t].ty.clone()));
        local(f, "<copy-out>", Type::Tuple(fields), span)
    });
    let mut after = next;
    if let Some(packed) = packed {
        after = block(
            f,
            Terminator::Evaluate {
                operation: Operation::Copy(Place {
                    local: packed,
                    projections: vec![Projection::Field(0)],
                }),
                destination: destination.clone(),
                next: after,
                unwind,
            },
            span,
        );
    }
    for (index, (place, temporary)) in copies.iter().enumerate().rev() {
        let source = match packed {
            Some(packed) => Place {
                local: packed,
                projections: vec![Projection::Field(index + 1)],
            },
            None => Place::local(*temporary),
        };
        after = block(
            f,
            Terminator::Evaluate {
                operation: Operation::Copy(source),
                destination: place.clone(),
                next: after,
                unwind,
            },
            span,
        );
    }
    let call = block(
        f,
        Terminator::Evaluate {
            operation,
            destination: packed.map_or(destination, Place::local),
            next: after,
            unwind,
        },
        span,
    );
    // The original block now copies the arguments in, then reaches the call.
    let mut start = call;
    for (place, temporary) in copies.iter().skip(1).rev() {
        start = block(
            f,
            Terminator::Evaluate {
                operation: Operation::Copy(place.clone()),
                destination: Place::local(*temporary),
                next: start,
                unwind,
            },
            span,
        );
    }
    let (place, temporary) = &copies[0];
    f.blocks[id].terminator = Terminator::Evaluate {
        operation: Operation::Copy(place.clone()),
        destination: Place::local(*temporary),
        next: start,
        unwind,
    };
}

pub fn apply(program: &Program) -> Program {
    let plan = plan(program);
    let mut result = program.clone();
    let counts: Vec<usize> = program.functions.iter().map(|f| f.locals.len()).collect();
    for f in &mut result.functions {
        let mut retired = Vec::new();
        for id in 0..f.blocks.len() {
            let (positions, result) = match &f.blocks[id].terminator {
                Terminator::Evaluate {
                    operation: Operation::Call(target, _),
                    ..
                } => {
                    if plan[*target].is_empty() {
                        (converted_positions(&program.functions[*target]), None)
                    } else {
                        (
                            plan[*target].clone(),
                            Some(program.functions[*target].result.clone()),
                        )
                    }
                }
                _ => continue,
            };
            if !positions.is_empty() {
                rewrite_call(f, id, &positions, result, &mut retired);
            }
        }
        // Lowering creates one argument borrow per call, so nothing else
        // reads a retired borrow.
        for (local, definition) in retired {
            if let Terminator::Evaluate { next, .. } = f.blocks[definition].terminator {
                f.blocks[definition].terminator = Terminator::Goto(next);
            }
            f.locals[local].view = None;
        }
    }
    for (f, positions) in result.functions.iter_mut().zip(&plan) {
        if !positions.is_empty() {
            rewrite_callee(f, positions);
        }
    }
    // The frame's unwind boundary lists every local; keep it complete.
    for (f, count) in result.functions.iter_mut().zip(counts) {
        let total = f.locals.len();
        for block in &mut f.blocks {
            if let Terminator::EndStorage { locals, .. } = &mut block.terminator {
                if locals.len() == count && count < total {
                    locals.extend(count..total);
                }
            }
        }
    }
    result
}
