use super::*;

impl Parser {
    pub(super) fn block(&mut self) -> Result<Block> {
        self.block_with_tail(false)
    }
}

impl Parser {
    pub(super) fn block_with_tail(&mut self, allow_tail: bool) -> Result<Block> {
        self.nested(|p| {
            p.lines();
            let start = p.expect("{")?;
            let mut statements = Vec::new();
            let checkpoint = p.cells.len();
            p.separators();
            while !p.at("}") {
                if p.at_eof() {
                    return Err(p.error("unterminated block"));
                }
                if !p.shared_binding(&mut statements)? {
                    let statement = p.statement(allow_tail)?;
                    if let StatementKind::Binding {
                        pattern:
                            Pattern {
                                kind: PatternKind::Binding { name, .. },
                                ..
                            },
                        ..
                    } = &statement.kind
                    {
                        if p.cells.iter().any(|c| &c.name == name) {
                            return Err(p.error("cannot shadow a shared binding"));
                        }
                        if let StatementKind::Binding {
                            value:
                                Expr {
                                    kind: ExprKind::Name(original),
                                    ..
                                },
                            mutable: false,
                            ..
                        } = &statement.kind
                        {
                            if let Some(mut cell) = p
                                .cells
                                .iter()
                                .find(|c| &c.name == original && c.published)
                                .cloned()
                            {
                                cell.name = name.clone();
                                p.cells.push(cell);
                            }
                        }
                    }
                    statements.push(statement);
                }
                p.separators();
            }
            p.cells.truncate(checkpoint);
            let end = p.expect("}")?;
            Ok(Block {
                statements,
                span: start.join(end),
            })
        })
    }
}

impl Parser {
    pub(super) fn statement(&mut self, allow_tail: bool) -> Result<Statement> {
        self.unsupported()?;
        let start = self.current().span;
        let kind = if self.word("let") || self.word("var") {
            let mutable = self.eat_word("var");
            if !mutable {
                self.bump();
            }
            let pattern = self.pattern()?;
            if mutable && self.eat(";") {
                let PatternKind::Binding {
                    name,
                    by_ref: false,
                    mutable: false,
                } = pattern.kind
                else {
                    return Err(self.error("owner promotion requires a single binding name"));
                };
                return Ok(Statement {
                    kind: StatementKind::Promote(Expr {
                        kind: ExprKind::Name(name),
                        span: pattern.span,
                    }),
                    span: start.join(self.last),
                });
            }
            let ty = if self.eat(":") {
                self.lines();
                Some(self.ty()?)
            } else {
                None
            };
            self.expect("=")?;
            self.lines();
            let value = self.expr(0, false, false)?;
            self.statement_end()?;
            StatementKind::Binding {
                mutable,
                pattern,
                ty,
                value,
            }
        } else if self.eat_word("return") {
            if self.constructor {
                return Err(self.error("constructors cannot return early"));
            }
            let value = if self.newline() || self.at(";") || self.at("}") || self.at_eof() {
                None
            } else {
                Some(self.expr(0, false, false)?)
            };
            self.statement_end()?;
            StatementKind::Return(value)
        } else if self.eat_word("break") {
            self.statement_end()?;
            StatementKind::Break
        } else if self.eat_word("continue") {
            self.statement_end()?;
            StatementKind::Continue
        } else if self.eat_word("unsafe") {
            if !self.eat("*") {
                return Err(self.error("use unsafe* { ... } for raw pointer operations"));
            }
            StatementKind::Unsafe(self.block()?)
        } else {
            let value = self.expr(0, false, false)?;
            if !matches!(
                value.kind,
                ExprKind::If { .. }
                    | ExprKind::While { .. }
                    | ExprKind::Match { .. }
                    | ExprKind::Branch(_)
            ) {
                if allow_tail {
                    let saved = (self.pos, self.last);
                    self.lines();
                    if !self.at("}") {
                        (self.pos, self.last) = saved;
                        self.statement_end()?;
                    }
                } else {
                    self.statement_end()?;
                }
            }
            StatementKind::Expression(value)
        };
        Ok(Statement {
            kind,
            span: start.join(self.last),
        })
    }
}
