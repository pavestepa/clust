use super::*;

impl Parser {
    fn lambda_signature(&self) -> bool {
        let mut depth = 0;
        let mut typed = false;
        let mut empty = true;
        for (index, token) in self.tokens[self.pos..].iter().enumerate() {
            match token.kind {
                TokenKind::Symbol("(") => depth += 1,
                TokenKind::Symbol(")") => {
                    depth -= 1;
                    if depth == 0 {
                        let next = self.tokens[self.pos + index + 1..]
                            .iter()
                            .filter(|token| token.kind != TokenKind::Newline)
                            .map(|token| &token.kind)
                            .next();
                        return (typed || empty) && next == Some(&TokenKind::Symbol("=>"));
                    }
                }
                TokenKind::Symbol(":") if depth == 1 => typed = true,
                TokenKind::Newline => {}
                TokenKind::Eof => return false,
                _ => empty = false,
            }
        }
        false
    }

    pub(super) fn prefix(&mut self, soft: bool, before_body: bool) -> Result<Expr> {
        self.unsupported()?;
        let start = self.current().span;
        let named_closure = self.eat_word("fn");
        if named_closure && self.strict {
            return Err(Diagnostic::new(
                DEPRECATED_SYNTAX,
                "`fn(...)` closures are no longer supported; use `(x: T) => R { ... }`",
                start,
            ));
        }
        let mutable_lambda = !named_closure && self.eat_word("var");
        let lambda = !named_closure && self.at("(") && self.lambda_signature();
        if mutable_lambda && !lambda {
            return Err(self.error("var expression requires a typed lambda"));
        }
        let kind = if named_closure || lambda {
            let parameters = self.parameters(false)?;
            let has_result = if lambda {
                self.lines();
                self.expect("=>")?;
                self.lines();
                true
            } else {
                self.eat(":") || self.eat("->")
            };
            let async_effect = has_result && self.eat_word("async");
            if async_effect {
                self.lines();
            }
            let array_result = if has_result {
                self.async_array_result(false)
            } else {
                None
            };
            let result = if let Some(result) = array_result {
                result
            } else if has_result && !self.at("{") {
                self.ty()?
            } else {
                Type {
                    kind: TypeKind::Tuple(vec![]),
                    span: self.last,
                }
            };
            let constructor = self.constructor;
            self.constructor = false;
            let cells = std::mem::take(&mut self.cells);
            let body = self.block()?;
            self.cells = cells;
            self.constructor = constructor;
            ExprKind::Closure(Box::new(Function {
                name: "$closure".into(),
                generics: vec![],
                parameters,
                result,
                span: start.join(body.span),
                body: Some(body),
                c_abi: false,
                capture_mutability: lambda.then_some(mutable_lambda),
                async_effect,
                unsafe_: false,
            }))
        } else if let Some(value) = self.literal() {
            ExprKind::Literal(value)
        } else if let TokenKind::Symbol(operator @ ("-" | "!" | "*" | "&")) = self.current().kind {
            if !self.internal && operator == "&" {
                return Err(self.error("raw pointers require the native Clust compiler and are unsupported by the Rust frontend"));
            }
            if self.strict && operator == "*" {
                return Err(Diagnostic::new(
                    DEPRECATED_SYNTAX,
                    NO_VIEWS,
                    self.current().span,
                ));
            }
            self.bump();
            let operator = if operator == "&" && self.eat_word("var") {
                "&var"
            } else {
                operator
            };
            self.lines();
            let value = self.expr(12, soft, before_body)?;
            ExprKind::Unary {
                operator,
                value: Box::new(value),
            }
        } else if self.eat("(") {
            self.lines();
            if self.eat(")") {
                ExprKind::Tuple(Vec::new())
            } else {
                let first = self.expr(0, true, false)?;
                if self.eat(",") {
                    let mut values = vec![first];
                    values.extend(self.expression_list(")")?);
                    ExprKind::Tuple(values)
                } else {
                    self.expect(")")?;
                    ExprKind::Group(Box::new(first))
                }
            }
        } else if self.eat("[") {
            ExprKind::Array(self.expression_list("]")?)
        } else if self.eat("{") {
            ExprKind::Array(self.expression_list("}")?)
        } else if self.eat_word("new") {
            return Err(self.error("use Type.new(...) to construct a class"));
        } else if self.eat_word("if") {
            if self.word("let") {
                return Err(Diagnostic::new(
                    "E0107",
                    "if let is not supported; use match",
                    self.current().span,
                ));
            }
            let condition = Box::new(self.expr(0, false, true)?);
            let then_block = self.block_with_tail(true)?;
            let (saved, last) = (self.pos, self.last);
            self.lines();
            let else_branch = if self.eat_word("else") {
                self.lines();
                Some(Box::new(if self.word("if") {
                    self.expr(0, false, before_body)?
                } else {
                    let block = self.block_with_tail(true)?;
                    Expr {
                        span: block.span,
                        kind: ExprKind::Branch(block),
                    }
                }))
            } else {
                self.pos = saved;
                self.last = last;
                None
            };
            ExprKind::If {
                condition,
                then_block,
                else_branch,
            }
        } else if self.eat_word("loop") {
            let condition = Box::new(Expr {
                kind: ExprKind::Literal(Literal::Bool(true)),
                span: self.last,
            });
            let body = self.block()?;
            ExprKind::While { condition, body }
        } else if self.eat_word("for") {
            return self.for_loop(start);
        } else if self.eat_word("while") {
            if self.word("let") {
                return Err(Diagnostic::new(
                    "E0107",
                    "while let is not supported; use match",
                    self.current().span,
                ));
            }
            let condition = Box::new(self.expr(0, false, true)?);
            let body = self.block()?;
            ExprKind::While { condition, body }
        } else if self.eat_word("match") {
            let value = Box::new(self.expr(0, false, true)?);
            self.lines();
            self.expect("{")?;
            self.lines();
            let mut arms = Vec::new();
            while !self.at("}") {
                let start = self.current().span;
                let pattern = self.pattern()?;
                let guard = if self.eat_word("if") {
                    Some(self.expr(0, false, true)?)
                } else {
                    None
                };
                self.expect("=>")?;
                self.lines();
                let value = if self.at("{") {
                    let block = self.block_with_tail(true)?;
                    Expr {
                        span: block.span,
                        kind: ExprKind::Branch(block),
                    }
                } else {
                    self.expr(0, false, false)?
                };
                arms.push(Arm {
                    pattern,
                    guard,
                    value,
                    span: start.join(self.last),
                });
                self.lines();
                if !self.eat(",") {
                    break;
                }
                self.lines();
            }
            self.expect("}")?;
            ExprKind::Match { value, arms }
        } else if self.eat_word("self") {
            ExprKind::Name("this".into())
        } else {
            let name = self.name()?;
            if let Some(cell) = self.cells.iter().rev().find(|c| c.name == name).cloned() {
                if !cell.published || self.at(".") {
                    return self.shared_operation(cell, start);
                }
            }
            ExprKind::Name(name)
        };
        Ok(Expr {
            kind,
            span: start.join(self.last),
        })
    }
}
