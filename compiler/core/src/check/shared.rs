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
