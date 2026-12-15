//! Lower checked equality to ordinary short-circuit comparisons.
use super::*;

fn boolean(kind: h::ExprKind, span: Span) -> h::Expr {
    h::Expr {
        kind,
        ty: Type::Bool,
        span,
    }
}

fn binary(op: &'static str, left: h::Expr, right: h::Expr) -> h::Expr {
    let span = left.span;
    boolean(
        h::ExprKind::Binary(op, Box::new(left), Box::new(right)),
        span,
    )
}

impl Checker<'_> {
    pub(super) fn derived_comparison(
        &mut self,
        left: h::Expr,
        right: h::Expr,
        negate: bool,
        span: Span,
    ) -> Result<h::Expr> {
        let mut statements = Vec::new();
        let mut bind = |value: h::Expr| {
            if matches!(value.kind, h::ExprKind::Local(_) | h::ExprKind::View(_)) {
                return Ok(value);
            }
            if views::place(&value) && !value.ty.copyable() {
                return Err(error(
                    span,
                    "E0900",
                    "bind a borrowed comparison operand to a local first",
                ));
            }
            let id = self.locals.len();
            let ty = value.ty.clone();
            self.locals.push(h::Local {
                name: "<equality operand>".into(),
                ty: ty.clone(),
                view: None,
                mutable: false,
                span,
            });
            statements.push(h::Statement::Initialize(id, value));
            Ok(h::Expr {
                kind: h::ExprKind::Local(id),
                ty,
                span,
            })
        };
        let left = bind(left)?;
        let right = bind(right)?;
        let mut result = self.equal_fields(left, right, span, &mut 1024)?;
        if negate {
            result = boolean(h::ExprKind::Unary("!", Box::new(result)), span);
        }
        if statements.is_empty() {
            return Ok(result);
        }
        statements.push(h::Statement::Evaluate(result));
        Ok(boolean(
            h::ExprKind::Block(h::Block {
                statements,
                storage: vec![],
                construction: vec![],
                result: Type::Bool,
                diverges: false,
                span,
            }),
            span,
        ))
    }

    fn equal_fields(
        &self,
        left: h::Expr,
        right: h::Expr,
        span: Span,
        budget: &mut usize,
    ) -> Result<h::Expr> {
        if *budget == 0 {
            return Err(error(
                span,
                "E0900",
                "derived equality expansion limit exceeded",
            ));
        }
        *budget -= 1;
        if left.ty == Type::Str {
            return Ok(binary("str_equal", left, right));
        }
        if left.ty.numeric() || matches!(left.ty, Type::Bool | Type::Char) {
            return Ok(binary("==", left, right));
        }
        let fields = if let Type::Tuple(fields) = &left.ty {
            fields.clone()
        } else if !self.nominals.derives_eq(&left.ty) {
            return Err(error(span, "E0373", "derived equality requires Eq fields"));
        } else if let Type::Enum { variants, .. } = &left.ty {
            let tag = |v: &h::Expr| h::Expr {
                kind: h::ExprKind::Tag(Box::new(v.clone())),
                ty: Type::Integer(I::U32),
                span,
            };
            let mut test = binary("==", tag(&left), tag(&right));
            for (index, variant) in variants.iter().enumerate() {
                if variant.fields.is_empty() {
                    continue;
                }
                let target = h::Expr {
                    kind: h::ExprKind::Value(Value::Integer(Integer::from_bits(
                        I::U32,
                        index as u128,
                    ))),
                    ty: Type::Integer(I::U32),
                    span,
                };
                let payload = |v: &h::Expr| h::Expr {
                    kind: h::ExprKind::Payload(Box::new(v.clone()), index),
                    ty: Type::Tuple(variant.fields.clone()),
                    span,
                };
                let same = self.equal_fields(payload(&left), payload(&right), span, budget)?;
                test = binary(
                    "&&",
                    test,
                    binary("||", binary("!=", tag(&left), target), same),
                );
            }
            return Ok(test);
        } else {
            self.nominals
                .fields(&left.ty)
                .ok_or_else(|| error(span, "E0373", "missing Eq fields"))?
                .into_iter()
                .map(|f| f.ty)
                .collect()
        };
        let mut test = boolean(h::ExprKind::Value(Value::Bool(true)), span);
        for (index, ty) in fields.into_iter().enumerate() {
            let field = |v: &h::Expr| h::Expr {
                kind: h::ExprKind::Field(Box::new(v.clone()), index),
                ty: ty.clone(),
                span,
            };
            test = binary(
                "&&",
                test,
                self.equal_fields(field(&left), field(&right), span, budget)?,
            );
        }
        Ok(test)
    }
}
