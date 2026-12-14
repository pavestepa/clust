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
        if value.ty == Type::Str && matches!(method.as_str(), "len" | "at") {
            if !types.is_empty() || arguments.len() != usize::from(method == "at") {
                return Err(error(span, "E0313", "string.len() and string.at(index) require zero and one arguments respectively"));
            }
            let (kind, ty) = if method == "len" {
                (h::ExprKind::Unary("str_byte_len", Box::new(value)),Type::Integer(I::Usize))
            } else {
                let index = self.expr(&arguments[0],Some(&Type::Integer(I::Usize)),true)?;
                (h::ExprKind::Binary("str_byte_at", Box::new(value),Box::new(index)),Type::Integer(I::U8))
            };
            if let Some(expected) = expected { same(expected,&ty,span)?; }
            return Ok(Some(h::Expr{ kind,ty,span }));
        }
        if let Type::Array(element, _) = &value.ty {
            if method == "copy" {
                if !types.is_empty() || !arguments.is_empty() {
                    return Err(error(span, "E0313", "array.copy() takes no arguments"));
                }
                if !self.nominals.explicit_copy(element) {
                    return Err(error(span, "E0373", "array.copy() requires Copy elements"));
                }
                if !element.copyable() {
                    return Err(error(
                        span,
                        "E0900",
                        "array copying for non-Clone elements is not lowered yet",
                    ));
                }
                if let Some(expected) = expected {
                    same(expected, &value.ty, span)?;
                }
                // Materialize a value expression so a subsequent binding cannot
                // infer a loan of the receiver. Evaluate the receiver once.
                let ty = value.ty.clone();
                return Ok(Some(h::Expr {
                    kind: h::ExprKind::Block(h::Block {
                        statements: vec![h::Statement::Evaluate(value)],
                        result: ty.clone(),
                        construction: vec![],
                        storage: vec![],
                        diverges: false,
                        span,
                    }),
                    ty,
                    span,
                }));
            }
        }
        if let Type::Task(result) = &value.ty {
            if !matches!(method.as_str(), "join" | "cancel")
                || !types.is_empty()
                || !arguments.is_empty()
            {
                return Err(error(
                    span,
                    "E0313",
                    "Task supports join() and cancel() without arguments",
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
            if !element.copyable() {
                return Err(error(span, "E0900", "array copying for non-Clone elements is not lowered yet"));
            }
        }
        let mut candidate = format!("{}.{}", self.nominals.origin(name), method);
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
