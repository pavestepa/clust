//! Trusted scalar suspension operations in the main language profile.
use super::*;

impl Checker<'_> {
    pub(in super::super) fn task_root(expr: &h::Expr) -> Option<usize> {
        match &expr.kind {
            h::ExprKind::Local(id) | h::ExprKind::View(id) => Some(*id),
            h::ExprKind::Field(base, _) | h::ExprKind::StoredView(base) => Self::task_root(base),
            _ => None,
        }
    }

    pub(super) fn task_builtin(
        &mut self,
        name: &str,
        types: &[a::TypeArgument],
        arguments: &[a::Expr],
        span: Span,
    ) -> Result<Option<h::Expr>> {
        if !matches!(name, "yield_now" | "__yield_now" | "sleep_millis" | "spawn")
            || self.lookup(name).is_some()
            || self.signatures.contains_key(name)
            || self.mono.borrow().templates.contains_key(name)
        {
            return Ok(None);
        }
        if name == "spawn" {
            if !types.is_empty()
                || arguments.len() != 1
                || !matches!(arguments[0].kind, a::ExprKind::Call { .. })
            {
                return Err(error(
                    span,
                    "E0313",
                    "spawn requires one deferred direct call",
                ));
            }
            let old_site = self.spawn_site.replace(arguments[0].span);
            let checked = self.expr(&arguments[0], None, true);
            self.spawn_site = old_site;
            let call = checked?;
            let h::ExprKind::Call(function, arguments) = call.kind else {
                return Err(error(
                    span,
                    "E0950",
                    "spawn requires a direct owned-value call",
                ));
            };
            let classes = self.nominals.classes();
            if !type_resolution::task_result_type(&call.ty)
                || arguments.iter().any(|arg| match &arg.kind {
                    h::ExprKind::ArgumentView { place, .. } => {
                        let named = Self::task_root(place).is_some();
                        !named
                            || !matches!(place.ty, Type::Class { copy: false, .. })
                            || !place.ty.logical().task_capture(&classes)
                    }
                    _ => !arg.ty.task_capture(&classes),
                })
            {
                return Err(error(
                    span,
                    "E0950",
                    "spawn requires transferable values and a plain-data result",
                ));
            }
            let entry = h::Expr {
                kind: h::ExprKind::Value(Value::Integer(Integer::from_bits(
                    I::Usize,
                    function as u128,
                ))),
                ty: Type::Integer(I::Usize),
                span,
            };
            let argument_types = arguments
                .iter()
                .map(|arg| arg.ty.clone())
                .collect::<Vec<_>>();
            let arguments = h::Expr {
                kind: h::ExprKind::Tuple(arguments),
                ty: if argument_types.is_empty() {
                    Type::Unit
                } else {
                    Type::Tuple(argument_types)
                },
                span,
            };
            return Ok(Some(h::Expr {
                kind: h::ExprKind::Binary("task_spawn", Box::new(entry), Box::new(arguments)),
                ty: Type::Task(Box::new(call.ty)),
                span,
            }));
        }
        let sleep = name == "sleep_millis";
        if !types.is_empty() || arguments.len() != usize::from(sleep) {
            return Err(error(span, "E0313", "invalid task intrinsic arguments"));
        }
        let value = if sleep {
            self.expr(&arguments[0], Some(&Type::Integer(I::U64)), true)?
        } else {
            h::Expr {
                kind: h::ExprKind::Value(Value::Unit),
                ty: Type::Unit,
                span,
            }
        };
        Ok(Some(h::Expr {
            kind: h::ExprKind::Unary(
                if sleep { "task_sleep" } else { "task_yield" },
                Box::new(value),
            ),
            ty: Type::Unit,
            span,
        }))
    }
}
