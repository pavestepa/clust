use super::*;

impl Parser {
    pub(in super::super) fn function(
        &mut self,
        method: bool,
        signature: bool,
        c_abi: bool,
    ) -> Result<Function> {
        let start = self.current().span;
        let unsafe_ = self.eat_word("unsafe");
        if unsafe_ && !c_abi {
            return Err(self.error("unsafe functions must be implemented in Rust and imported"));
        }
        if method {
            if self.eat_word("fn") && (self.word("new") || self.word("drop")) {
                return Err(self.error("new and drop must omit fn"));
            }
        } else {
            self.expect_word("fn")?;
        }
        let name = self.name()?;
        let generics = self.generics()?;
        if c_abi && !generics.is_empty() {
            return Err(self.error("C functions cannot be generic"));
        }
        let parameters = self.parameters(method)?;
        let colon = self.eat(":");
        let arrow = !colon && self.eat("->");
        if arrow && self.strict {
            return Err(Diagnostic::new(
                DEPRECATED_SYNTAX,
                "use `: T` for result types; `->` is no longer supported",
                self.last,
            ));
        }
        if colon || arrow {
            self.lines();
        }
        let async_effect = colon && self.eat_word("async");
        if async_effect {
            self.lines();
        }
        if async_effect && c_abi {
            return Err(self.error("foreign functions cannot have an async effect"));
        }
        let array_result = if async_effect {
            self.async_array_result(signature)
        } else {
            None
        };
        let result = if let Some(result) = array_result {
            result
        } else if (colon || arrow)
            && !(async_effect && (self.at("{") || self.at(";") || self.at("}")))
        {
            self.lines();
            self.ty()?
        } else {
            Type {
                kind: TypeKind::Tuple(Vec::new()),
                span: self.last,
            }
        };
        let declaration_only = if c_abi {
            signature || !self.at("{")
        } else {
            signature && !self.at("{")
        };
        let body = if declaration_only {
            None
        } else {
            let checkpoint = self.cells.len();
            for param in &parameters {
                if let Some(Type {
                    kind: TypeKind::Named { path, .. },
                    ..
                }) = &param.ty
                {
                    if path.first().is_some_and(|s| s.starts_with("$shared_")) {
                        let PatternKind::Binding { name, .. } = &param.pattern.kind else {
                            return Err(self.error("shared parameter requires a name"));
                        };
                        if param.mutable || c_abi {
                            return Err(
                                self.error("shared parameters require ordinary immutable bindings")
                            );
                        }
                        self.cells.push(super::super::shared::Cell::parameter(
                            name.clone(),
                            param.span,
                            &path[0],
                        ));
                    }
                }
            }
            let body = self.block()?;
            self.cells.truncate(checkpoint);
            Some(body)
        };
        Ok(Function {
            name,
            generics,
            parameters,
            result,
            body,
            c_abi,
            capture_mutability: None,
            async_effect,
            unsafe_,
            span: start.join(self.last),
        })
    }
}

impl Parser {
    pub(in super::super) fn parameters(&mut self, method: bool) -> Result<Vec<Parameter>> {
        self.expect("(")?;
        self.lines();
        let mut parameters = Vec::new();
        while !self.at(")") {
            self.unsupported()?;
            let start = self.current().span;
            let mutable = self.eat_word("var");
            let receiver = self.eat_word("self");
            let (pattern, ty) = if receiver {
                if !method || !parameters.is_empty() {
                    return Err(self.error("receiver must be the first parameter of a method"));
                }
                (
                    Pattern {
                        kind: PatternKind::Binding {
                            name: "this".into(),
                            by_ref: true,
                            mutable,
                        },
                        span: self.last,
                    },
                    None,
                )
            } else {
                let pattern = self.pattern()?;
                self.expect(":")?;
                self.lines();
                let ty = if self.eat_word("shared") {
                    let payload = if self.eat("{") {
                        let mut shape = String::new();
                        let mut names = std::collections::BTreeSet::new();
                        loop {
                            self.lines();
                            let field = self.name()?;
                            if !names.insert(field.clone()) {
                                return Err(self.error("duplicate shared field"));
                            }
                            self.expect(":")?;
                            let ty = self.name()?;
                            shape.push_str(&format!("${field}${ty}"));
                            self.lines();
                            if !self.eat(",") {
                                break;
                            }
                            self.lines();
                            if self.at("}") {
                                break;
                            }
                        }
                        self.expect("}")?;
                        shape
                    } else {
                        self.name()?
                    };
                    Type {
                        kind: TypeKind::Named {
                            path: vec![format!("$shared_{payload}")],
                            arguments: vec![],
                        },
                        span: self.last,
                    }
                } else {
                    self.ty()?
                };
                (pattern, Some(ty))
            };
            parameters.push(Parameter {
                pattern,
                mutable,
                ty,
                receiver,
                span: start.join(self.last),
            });
            self.lines();
            if !self.eat(",") {
                break;
            }
            self.lines();
        }
        self.expect(")")?;
        Ok(parameters)
    }
}
