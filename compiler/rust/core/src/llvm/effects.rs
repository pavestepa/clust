//! Conservative proofs for closed scalar call graphs.
use super::*;

pub(super) fn numeric(ty: &Type) -> bool {
    match ty {
        Type::Tuple(fields) => fields.iter().all(numeric),
        _ => matches!(
            ty,
            Type::Unit | Type::Bool | Type::Char | Type::Integer(_) | Type::F32 | Type::F64
        ),
    }
}

// Propagate rejection backwards. A recursive component with no local hazards
// and no edge to a rejected function is safe even if it never terminates.
pub(super) fn no_fault(
    program: &mir::Program,
    suspended: &[bool],
    checks: OverflowChecks,
) -> Vec<bool> {
    let mut callers = vec![Vec::new(); program.functions.len()];
    let mut safe = vec![true; callers.len()];
    let mut rejected = Vec::new();
    for (id, f) in program.functions.iter().enumerate() {
        safe[id] = !suspended[id]
            && f.foreign_import.is_none()
            && f.c_export.is_none()
            && !f.name.starts_with("$core_")
            && f.result_view.is_none()
            && numeric(&f.result)
            && f.locals.iter().all(|l| numeric(&l.ty) && l.view.is_none())
            && f.blocks.iter().all(|block| match &block.terminator {
                Terminator::Evaluate {
                    operation,
                    destination,
                    ..
                } if destination.projections.is_empty() => match operation {
                    Operation::Call(target, args)
                        if !args.iter().any(|a| matches!(a, Operand::Address(_))) =>
                    {
                        callers[*target].push(id);
                        true
                    }
                    Operation::Use(_) | Operation::Unary("!" | "~", _) => true,
                    Operation::Copy(p) | Operation::Move(p) => p.projections.is_empty(),
                    Operation::Unary("-", _) | Operation::Binary("+" | "-" | "*", ..) => {
                        checks == OverflowChecks::Wrapping
                    }
                    Operation::Binary(
                        "==" | "!=" | "<" | ">" | "<=" | ">=" | "&" | "|" | "^",
                        ..,
                    ) => true,
                    _ => false,
                },
                Terminator::CheckPlace { .. } | Terminator::Evaluate { .. } => false,
                _ => true,
            });
        if !safe[id] {
            rejected.push(id);
        }
    }
    while let Some(id) = rejected.pop() {
        for &caller in &callers[id] {
            if std::mem::replace(&mut safe[caller], false) {
                rejected.push(caller);
            }
        }
    }
    safe
}
