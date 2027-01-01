use super::*;

impl Checker<'_> {
    pub(in super::super) fn instance_call(
        &mut self,
        callee: &a::Expr,
        types: &[a::TypeArgument],
        arguments: &[a::Expr],
        expected: Option<&Type>,
        span: Span,
    ) -> Result<Option<h::Expr>> {
        let (receiver, method) = match &callee.kind {
            a::ExprKind::Member { value, name } => {
                if let a::ExprKind::Name(name) = &value.kind {
                    if self.lookup(name).is_none() && self.nominals.contains(name) {
                        return Ok(None);
                    }
                }
                if matches!(value.kind, a::ExprKind::Specialize { .. }) {
                    return Ok(None);
                }
                ((**value).clone(), name.clone())
            }
            a::ExprKind::Name(name)
                if self.lookup(name).is_none() && self.lookup("this").is_some() =>
            {
                (
                    a::Expr {
                        kind: a::ExprKind::Name("this".into()),
                        span,
                    },
                    name.clone(),
                )
            }
            _ => return Ok(None),
        };
        let value = self.expr(&receiver, None, true)?;
        if method == "clone"
            || (method == "__clone_element" && self.member_owner.as_deref() == Some("$core_vec"))
        {
            if !types.is_empty() || !arguments.is_empty() {
                return Err(error(span, "E0313", "clone() takes no arguments"));
            }
            let cloned = self.clone_value(value, span, method == "clone", 0)?;
            if let Some(expected) = expected {
                same(expected, &cloned.ty, span)?;
            }
            return Ok(Some(cloned));
        }
        if value.ty == Type::Str {
            if let Some(result) = self.string_method(&method, &value, types, arguments, span)? {
                if let Some(expected) = expected {
                    same(expected, &result.ty, span)?;
                }
                return Ok(Some(result));
            }
        }
        // The vector method has already checked T: Copy at its public call
        // site. Its abstract body audit uses a marker without that bound.
        if (method == "copy" && matches!(value.ty, Type::Array(..)))
            || (method == "__copy_element" && self.member_owner.as_deref() == Some("$core_vec"))
        {
            if !types.is_empty()
                || !arguments.is_empty()
                || (!self.nominals.explicit_copy(&value.ty)
                    && !(method == "__copy_element" && self.mono.borrow().auditing))
            {
                return Err(error(
                    span,
                    "E0373",
                    "array.copy() requires Copy elements and no arguments",
                ));
            }
            if let Some(expected) = expected {
                same(expected, &value.ty, span)?;
            }
            let ty = value.ty.clone();
            let kind = if ty.copyable() {
                h::ExprKind::Block(h::Block {
                    statements: vec![h::Statement::Evaluate(value)],
                    result: ty.clone(),
                    construction: vec![],
                    storage: vec![],
                    diverges: false,
                    span,
                })
            } else {
                let mut copies = self.nominals.explicit_copies.borrow_mut();
                if !copies.contains(&ty) {
                    copies.push(ty.clone());
                }
                h::ExprKind::Unary("explicit_copy", Box::new(value))
            };
            return Ok(Some(h::Expr { kind, ty, span }));
        }
        if let Type::Task(result) = &value.ty {
            if method == "is_finished" && types.is_empty() && arguments.is_empty() {
                if let Some(expected) = expected {
                    same(expected, &Type::Bool, span)?;
                }
                return Ok(Some(h::Expr {
                    kind: h::ExprKind::Unary("task_ready", Box::new(value)),
                    ty: Type::Bool,
                    span,
                }));
            }
            if !matches!(method.as_str(), "join" | "cancel")
                || !types.is_empty()
                || !arguments.is_empty()
            {
                return Err(error(
                    span,
                    "E0313",
                    "Task supports is_finished(), join() and cancel() without arguments",
                ));
            }
            if views::view_root(&value) {
                self.mono.borrow_mut().ownership_errors.push(error(
                    span,
                    "E0382",
                    "joining a task requires its owner",
                ));
            }
            let ty = if method == "cancel" {
                Type::Unit
            } else {
                (**result).clone()
            };
            if let Some(expected) = expected {
                same(expected, &ty, span)?;
            }
            return Ok(Some(h::Expr {
                kind: h::ExprKind::Unary(
                    if method == "cancel" {
                        "task_cancel"
                    } else {
                        "task_join"
                    },
                    Box::new(value),
                ),
                ty,
                span,
            }));
        }
        let (Type::Record { name, .. } | Type::Class { name, .. } | Type::Enum { name, .. }) =
            &value.ty
        else {
            return Ok(None);
        };
        if method == "copy" && self.nominals.origin(name) == "$core_vec" {
            let args = self.nominals.arguments(name);
            let [records::Argument::Type(element)] = args.as_slice() else {
                return Err(error(span, "E0313", "expected an array element type"));
            };
            if !self.nominals.explicit_copy(element) {
                return Err(error(span, "E0373", "array.copy() requires Copy elements"));
            }
        }
        let mut candidate = format!("{}.{}", self.nominals.origin(name), method);
        if self.nominals.origin(name) == "$core_vec" {
            if method == "__index_write" {
                return Err(error(
                    span,
                    "E0351",
                    "use a subscript to update an array element",
                ));
            }
            if method == "$index_write" {
                candidate = "$core_vec.__index_write".into();
            }
        }
        if let Some(owner) = &self.member_owner {
            let private = class_bases::helper(owner, &self.nominals.origin(name), &method, true);
            if self.signatures.contains_key(&private)
                || self.mono.borrow().templates.contains_key(&private)
            {
                candidate = private;
            }
        }
        let receiver_method = self
            .signatures
            .get(&candidate)
            .is_some_and(|s| s.modes.first().is_some_and(Option::is_some))
            || self
                .mono
                .borrow()
                .templates
                .get(&candidate)
                .is_some_and(|f| f.parameters.first().is_some_and(|p| p.receiver));
        if !receiver_method {
            return Ok(None);
        }
        let mut supplied = self
            .nominals
            .arguments(name)
            .into_iter()
            .map(|a| match a {
                records::Argument::Type(ty) => {
                    a::TypeArgument::Type(generics::substitute::ast_type(&ty, span))
                }
                records::Argument::Const(n) => a::TypeArgument::Const(a::Expr {
                    kind: a::ExprKind::Literal(a::Literal::Integer(n.to_string())),
                    span,
                }),
            })
            .collect::<Vec<_>>();
        supplied.extend_from_slice(types);
        let mut args = vec![receiver];
        args.extend_from_slice(arguments);
        let call = a::Expr {
            kind: a::ExprKind::Call {
                callee: Box::new(a::Expr {
                    kind: a::ExprKind::Name(candidate),
                    span,
                }),
                types: supplied,
                arguments: args,
            },
            span,
        };
        self.expr(&call, expected, true).map(Some)
    }
}
