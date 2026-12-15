//! Opaque shared handles. Only the frontend can construct the intrinsic names.
use super::*;

pub(crate) fn payload(name: &str) -> Option<Type> {
    let suffix = name.strip_prefix("$shared_")?;
    if suffix.starts_with('$') {
        let fields = suffix
            .split('$')
            .skip(2)
            .step_by(2)
            .map(|ty| scalar(ty))
            .collect::<Option<Vec<_>>>()?;
        return (!fields.is_empty()).then_some(Type::Tuple(fields));
    }
    scalar(suffix)
}

fn scalar(name: &str) -> Option<Type> {
    if name == "bool" {
        return Some(Type::Bool);
    }
    Some(Type::Integer(match name {
        "i8" => I::I8,
        "i16" => I::I16,
        "i32" => I::I32,
        "i64" => I::I64,
        "u8" => I::U8,
        "u16" => I::U16,
        "u32" => I::U32,
        "u64" => I::U64,
        _ => return None,
    }))
}

pub(crate) fn handle(name: &str) -> Option<Type> {
    payload(name)?;
    Some(Type::Record {
        name: name.into(),
        fields: vec![h::RecordField {
            name: "$slot".into(),
            ty: Type::Integer(I::Usize),
            private: true,
            source: clust_frontend::source::SourceId(usize::MAX),
        }],
        copy: true,
    })
}

impl Checker<'_> {
    pub(super) fn shared_call(
        &mut self,
        name: &str,
        args: &[a::Expr],
        span: Span,
    ) -> Result<h::Expr> {
        let invalid = || {
            error(
                span,
                "E0318",
                "shared requires a matching integer or boolean payload",
            )
        };
        let (kind, ty) = if let Some(suffix) = name.strip_prefix("$shared_new_") {
            let key = format!("$shared_{suffix}");
            let ty = handle(&key).ok_or_else(invalid)?;
            let value = self.expr(&args[0], payload(&key).as_ref(), true)?;
            (h::ExprKind::Unary("shared_new", Box::new(value)), ty)
        } else {
            let cell = self.expr(&args[0], None, true)?;
            let Type::Record { name: key, .. } = &cell.ty else {
                return Err(invalid());
            };
            let ty = payload(key).ok_or_else(invalid)?;
            if name == "$shared_load" {
                (h::ExprKind::Unary("shared_load", Box::new(cell)), ty)
            } else {
                let before = self.expr(&args[1], Some(&ty), true)?;
                let after = self.expr(&args[2], Some(&ty), true)?;
                let pair = h::Expr {
                    kind: h::ExprKind::Tuple(vec![before, after]),
                    ty: Type::Tuple(vec![ty.clone(), ty]),
                    span: span.synthetic(26),
                };
                (
                    h::ExprKind::Binary("shared_commit", Box::new(cell), Box::new(pair)),
                    Type::Bool,
                )
            }
        };
        Ok(h::Expr { kind, ty, span })
    }
}

// Prove direct calls from the leaves up. A recursive cycle cannot prove itself.
// No function call executes under the shared lock.
pub(super) fn verify_calls(program: &h::Program, calls: &[(usize, Span)]) -> Result<()> {
    if calls.is_empty() {
        return Ok(());
    }
    fn expr(e: &h::Expr, deps: &mut Vec<usize>) -> bool {
        use h::ExprKind::*;
        match &e.kind {
            Local(_) | Value(_) => true,
            Cast(x) | Unary("-" | "!" | "~" | "str_byte_len", x) => expr(x, deps),
            Binary(
                "+" | "-" | "*" | "/" | "%" | "==" | "!=" | "<" | ">" | "<=" | ">=" | "&&" | "||"
                | "&" | "|" | "^" | "<<" | ">>" | "str_equal" | "str_byte_at",
                l,
                r,
            ) => expr(l, deps) && expr(r, deps),
            Call(id, args) => {
                deps.push(*id);
                args.iter().all(|arg| expr(arg, deps))
            }
            Block(b) => block(b, deps),
            If { condition, yes, no } => {
                expr(condition, deps)
                    && block(yes, deps)
                    && no.as_ref().is_none_or(|b| block(b, deps))
            }
            _ => false,
        }
    }
    fn block(b: &h::Block, deps: &mut Vec<usize>) -> bool {
        b.statements.iter().all(|stmt| match stmt {
            h::Statement::Initialize(_, e)
            | h::Statement::Evaluate(e)
            | h::Statement::Return(Some(e)) => expr(e, deps),
            h::Statement::Return(None) => true,
            _ => false,
        })
    }
    let n = program.functions.len();
    let mut pending = vec![None; n];
    let mut callers = vec![Vec::new(); n];
    let mut work: Vec<_> = calls.iter().map(|&(id, _)| id).collect();
    let mut ready = Vec::new();
    while let Some(i) = work.pop() {
        let Some(f) = program.functions.get(i) else {
            continue;
        };
        if pending[i].is_some() {
            continue;
        }
        pending[i] = Some(usize::MAX);
        let mut deps = vec![];
        if f.async_effect
            || f.foreign_import.is_some()
            || f.result_view.is_some()
            || !f.locals.iter().all(|l| {
                matches!(
                    l.ty,
                    Type::Integer(_)
                        | Type::Bool
                        | Type::Str
                        | Type::Unit
                        | Type::Char
                        | Type::F32
                        | Type::F64
                )
            })
            || f.parameters.iter().any(|p| f.locals[*p].view.is_some())
            || !block(&f.body, &mut deps)
            || deps.iter().any(|id| *id >= n)
        {
            continue;
        }
        pending[i] = Some(deps.len());
        if deps.is_empty() {
            ready.push(i);
        }
        for id in deps {
            callers[id].push(i);
            work.push(id);
        }
    }
    while let Some(id) = ready.pop() {
        for &caller in &callers[id] {
            let count = pending[caller].as_mut().unwrap();
            *count -= 1;
            if *count == 0 {
                ready.push(caller);
            }
        }
    }
    for &(id, span) in calls {
        if pending.get(id) != Some(&Some(0)) {
            return Err(error(
                span,
                "E0318",
                "shared callbacks require a pure, terminating call chain",
            ));
        }
    }
    Ok(())
}
