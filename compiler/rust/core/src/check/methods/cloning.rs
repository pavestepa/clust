//! Expand clone into ordinary checked projections and construction. Stage the
//! receiver once and keep it alive until the last field has been evaluated.
use super::*;
use h::{Expr, ExprKind as E};

fn block(value: Expr) -> h::Block {
    h::Block {
        result: value.ty.clone(),
        span: value.span,
        storage: vec![],
        construction: vec![],
        diverges: false,
        statements: vec![h::Statement::Evaluate(value)],
    }
}

fn number(ty: I, value: usize, span: Span) -> Expr {
    Expr {
        kind: E::Value(Value::Integer(Integer::from_bits(ty, value as u128))),
        ty: Type::Integer(ty),
        span,
    }
}

impl Checker<'_> {
    pub(super) fn clone_value(
        &mut self,
        value: Expr,
        span: Span,
        user: bool,
        depth: usize,
    ) -> Result<Expr> {
        if depth > 64 {
            return Err(error(
                span,
                "E0373",
                "recursive clone requires a custom clone method",
            ));
        }
        let ty = value.ty.logical();
        if value.ty.copyable() || self.mono.borrow().auditing {
            if user
                && !self.mono.borrow().auditing
                && matches!(
                    ty,
                    Type::Class { .. } | Type::Record { .. } | Type::Enum { .. }
                )
                && self.nominals.explicit_copy(&ty)
            {
                let mut warnings = self.nominals.warnings.borrow_mut();
                if !warnings.iter().any(|w| w.span == span) {
                    warnings.push(error(span,"W0001","redundant clone() on a [Copy] type, assignment already creates an independent value"));
                }
            }
            return Ok(Expr {
                kind: E::Block(block(value)),
                ty,
                span,
            });
        }
        if matches!(ty, Type::Task(_)) {
            return Err(error(
                span,
                "E0373",
                "a running task has a single join handle",
            ));
        }
        self.scopes.push(BTreeMap::new());
        let local = self.local("<clone input>".into(), value.ty.clone(), false, span)?;
        let mut base = Expr {
            kind: E::Local(local),
            ty: value.ty.clone(),
            span,
        };
        let init = if views::place(&value) {
            self.locals[local].view = Some(crate::mir::loans::Access::Readonly);
            base.kind = E::View(local);
            h::Statement::Evaluate(Expr {
                kind: E::Borrow {
                    local,
                    place: Box::new(value),
                },
                ty: Type::Unit,
                span,
            })
        } else {
            h::Statement::Initialize(local, value)
        };
        let expanded = self.clone_fields(&base, depth + 1);
        self.scopes.pop();
        let mut body = block(expanded?);
        body.storage.push(local);
        body.statements.insert(0, init);
        Ok(Expr {
            kind: E::Block(body),
            ty,
            span,
        })
    }

    fn clone_parts(&mut self, base: &Expr, fields: &[Type], depth: usize) -> Result<Vec<Expr>> {
        let span = base.span;
        fields
            .iter()
            .enumerate()
            .map(|(index, ty)| {
                let value = Expr {
                    kind: E::Field(Box::new(base.clone()), index),
                    ty: ty.clone(),
                    span,
                };
                let value = if let Type::StoredView(target) = ty {
                    Expr {
                        kind: E::StoredView(Box::new(value)),
                        ty: (**target).clone(),
                        span,
                    }
                } else {
                    value
                };
                self.clone_value(value, span, false, depth)
            })
            .collect()
    }

    fn clone_fields(&mut self, base: &Expr, depth: usize) -> Result<Expr> {
        let span = base.span;
        let ty = base.ty.logical();
        let kind = match &base.ty {
            Type::Class { name, .. } | Type::Record { name, .. } => {
                let origin = self.nominals.origin(name);
                let candidate = format!("{origin}.clone");
                if self.signatures.contains_key(&candidate)
                    || self.mono.borrow().templates.contains_key(&candidate)
                {
                    let source = a::Expr {
                        kind: a::ExprKind::Name("<clone input>".into()),
                        span,
                    };
                    let call = a::Expr {
                        kind: a::ExprKind::Call {
                            callee: Box::new(a::Expr {
                                kind: a::ExprKind::Name(candidate),
                                span,
                            }),
                            arguments: vec![source],
                            types: vec![],
                        },
                        span,
                    };
                    return self.expr(&call, Some(&ty), true);
                }
                if matches!(
                    origin.as_str(),
                    "$core_raw_storage" | "$core_file" | "$core_socket"
                ) {
                    return Err(error(
                        span,
                        "E0373",
                        "this resource requires an explicit duplication operation",
                    ));
                }
                let fields = self
                    .nominals
                    .fields(&base.ty)
                    .ok_or_else(|| error(span, "E0373", "missing clone fields"))?
                    .into_iter()
                    .map(|f| f.ty)
                    .collect::<Vec<_>>();
                E::Tuple(self.clone_parts(base, &fields, depth)?)
            }
            Type::Enum { variants, .. } => {
                let mut arms = vec![];
                for (index, variant) in variants.iter().enumerate() {
                    let tag = Expr {
                        kind: E::Tag(Box::new(base.clone())),
                        ty: Type::Integer(I::U32),
                        span,
                    };
                    let condition = Expr {
                        kind: E::Binary("==", Box::new(tag), Box::new(number(I::U32, index, span))),
                        ty: Type::Bool,
                        span,
                    };
                    let payload = Expr {
                        kind: E::Payload(Box::new(base.clone()), index),
                        ty: Type::Tuple(variant.fields.clone()),
                        span,
                    };
                    let fields = self.clone_parts(&payload, &variant.fields, depth)?;
                    let body = block(Expr {
                        kind: E::Enum {
                            variant: index,
                            fields,
                        },
                        ty: ty.clone(),
                        span,
                    });
                    arms.push(h::MatchArm {
                        condition,
                        guard: None,
                        guard_bindings: vec![],
                        bindings: vec![],
                        body,
                    });
                }
                E::Match(arms)
            }
            Type::Tuple(fields) => E::Tuple(self.clone_parts(base, fields, depth)?),
            Type::Array(element, count) => {
                let mut values = vec![];
                for i in 0..*count {
                    let field = Expr {
                        kind: E::Index(
                            Box::new(base.clone()),
                            Box::new(number(I::Usize, i as usize, span)),
                        ),
                        ty: (**element).clone(),
                        span,
                    };
                    values.push(self.clone_value(field, span, false, depth)?);
                }
                E::Array(values)
            }
            _ => return Err(error(span, "E0373", "type requires a custom clone method")),
        };
        Ok(Expr { kind, ty, span })
    }
}
