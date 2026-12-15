//! Local cells use private scalar slots. Published integer cells use a snapshot
//! and a conditional commit. Only finite, isolated edits can be retried.
use super::*;

#[derive(Clone)]
pub(super) struct Cell {
    pub(super) name: String,
    fields: Vec<(String, String)>,
    pub(super) published: bool,
}

fn binding(name: String, ty: Option<Type>, value: Expr, span: Span, mutable: bool) -> Statement {
    Statement {
        span,
        kind: StatementKind::Binding {
            pattern: Pattern {
                span,
                kind: PatternKind::Binding {
                    name,
                    mutable,
                    by_ref: false,
                },
            },
            mutable,
            ty,
            value,
        },
    }
}

impl Parser {
    // Bound the lookahead to this binding's lexical block. Uses as a receiver
    // are always local, unless a separate bare use can publish the handle.
    fn publishes(&self, name: &str) -> bool {
        let mut depth = 0;
        for pair in self.tokens[self.pos..].windows(2) {
            match &pair[0].kind {
                TokenKind::Symbol("{") => depth += 1,
                TokenKind::Symbol("}") if depth == 0 => break,
                TokenKind::Symbol("}") => depth -= 1,
                TokenKind::Word(n)
                    if n == name && !matches!(pair[1].kind, TokenKind::Symbol("." | ":")) =>
                {
                    return true
                }
                _ => {}
            }
        }
        false
    }

    // A snapshot has one scalar lane per leaf. Keep the entire field path
    // in the type key, so identical leaf names in different records are safe.
    pub(super) fn shared_fields<T>(
        &mut self,
        prefix: &str,
        out: &mut Vec<(String, T)>,
        leaf: fn(&mut Self) -> Result<T>,
    ) -> Result<()> {
        self.nested(|p| {
            p.expect("{")?;
            let mut keys = std::collections::BTreeSet::new();
            loop {
                p.lines();
                let key = p.name()?;
                if !keys.insert(key.clone()) {
                    return Err(p.error("duplicate shared field"));
                }
                let path = if prefix.is_empty() {
                    key
                } else {
                    format!("{prefix}.{key}")
                };
                p.expect(":")?;
                p.lines();
                if p.at("{") {
                    p.shared_fields(&path, out, leaf)?;
                } else {
                    out.push((path, leaf(p)?));
                }
                p.lines();
                if !p.eat(",") {
                    break;
                }
                p.lines();
                if p.at("}") {
                    break;
                }
            }
            p.expect("}")?;
            Ok(())
        })
    }

    pub(super) fn shared_binding(&mut self, out: &mut Vec<Statement>) -> Result<bool> {
        if !self.word("let")
            || !matches!(
                self.tokens.get(self.pos + 1).map(|t| &t.kind),
                Some(TokenKind::Word(_))
            )
        {
            return Ok(false);
        }
        let saved = (self.pos, self.last);
        let start = self.bump().span;
        let Ok(name) = self.name() else {
            (self.pos, self.last) = saved;
            return Ok(false);
        };
        let typed = self.eat(":");
        self.lines();
        if !typed {
            if !self.eat("=") {
                (self.pos, self.last) = saved;
                return Ok(false);
            }
            self.lines();
        }
        if !self.word("shared")
            || self
                .tokens
                .get(self.pos + 1)
                .is_some_and(|t| matches!(t.kind, TokenKind::Symbol("(" | "." | ";")))
        {
            (self.pos, self.last) = saved;
            return Ok(false);
        }
        self.bump();
        if self.cells.iter().any(|c| c.name == name) {
            return Err(self.error("duplicate shared binding"));
        }
        let ty = if typed {
            let ty = self.ty()?;
            if !matches!(&ty.kind,TypeKind::Named{path,arguments} if arguments.is_empty() && path.len()==1 && matches!(path[0].as_str(),"bool"|"i8"|"i16"|"i32"|"i64"|"u8"|"u16"|"u32"|"u64"))
            {
                return Err(self.error("local shared requires a scalar type"));
            }
            self.expect("=")?;
            self.lines();
            self.expect_word("shared")?;
            Some(ty)
        } else {
            None
        };
        self.lines();
        let published = self.publishes(&name);
        let record = ty.is_none() && self.at("{");
        let mut initial = vec![];
        if record {
            self.shared_fields("", &mut initial, |p| p.expr(0, false, false))?;
        } else {
            initial.push((String::new(), self.expr(0, false, false)?));
        }
        let mut values = vec![];
        let mut shape = String::new();
        let mut fields = Vec::new();
        for (field, value) in initial {
            if !matches!(
                value.kind,
                ExprKind::Literal(Literal::Integer(_) | Literal::Bool(_))
            ) {
                return Err(self.error("shared initializers require integer or bool literals"));
            }
            let slot = format!(
                "$shared_{}_{}_{}",
                start.source.0,
                start.start,
                fields.len()
            );
            if published {
                let payload = if let Some(Type {
                    kind: TypeKind::Named { path, .. },
                    ..
                }) = &ty
                {
                    path[0].as_str()
                } else if matches!(&value.kind, ExprKind::Literal(Literal::Integer(n)) if n.ends_with("u64"))
                {
                    "u64"
                } else if matches!(&value.kind, ExprKind::Literal(Literal::Integer(_))) {
                    "i32"
                } else {
                    "bool"
                };
                if record {
                    shape.push_str(&format!("${field}${payload}"));
                } else {
                    shape.push_str(payload);
                }
                values.push(value);
            } else {
                let site = value.span.synthetic(1);
                out.push(binding(slot.clone(), ty.clone(), value, site, true));
            }
            fields.push((field, slot));
        }
        self.statement_end()?;
        if published {
            let value = if record {
                Expr {
                    kind: ExprKind::Tuple(values),
                    span: start.synthetic(27),
                }
            } else {
                values.remove(0)
            };
            let init = call(&format!("$shared_new_{shape}"), vec![value], start);
            out.push(binding(name.clone(), None, init, start, false));
        }
        self.cells.push(Cell {
            name,
            fields,
            published,
        });
        Ok(true)
    }

    pub(super) fn shared_operation(&mut self, cell: Cell, start: Span) -> Result<Expr> {
        self.expect(".")?;
        let edit = self.eat_word("edit");
        if !edit {
            self.expect_word("read")?;
        }
        self.expect("(")?;
        self.lines();
        let param = self.name()?;
        self.expect("=>")?;
        self.lines();
        let mut body = if edit {
            let mut block = self.block()?;
            cell.edit(&param, &mut block)?;
            block
        } else {
            let mut value = self.expr(0, true, false)?;
            cell.input(&param, &mut value)?;
            let name = format!("$snapshot_{}_{}", start.source.0, start.start);
            Block {
                span: start,
                statements: vec![
                    binding(name.clone(), None, value, start.synthetic(1), false),
                    Statement {
                        span: start.synthetic(2),
                        kind: StatementKind::Expression(Expr {
                            span: start.synthetic(3),
                            kind: ExprKind::Name(name),
                        }),
                    },
                ],
            }
        };
        self.lines();
        body.span = start.join(self.expect(")")?);
        if cell.published {
            cell.transaction(&mut body, edit);
        }

        Ok(Expr {
            span: body.span,
            kind: ExprKind::Branch(body),
        })
    }
}

impl Cell {
    fn slot(&self, param: &str, e: &mut Expr) -> Result<()> {
        let mut path = vec![];
        let mut base = &*e;
        while let ExprKind::Member { value, name } = &base.kind {
            path.push(name.as_str());
            base = value;
        }
        if !matches!(&base.kind,ExprKind::Name(n) if n==param) {
            return Err(Diagnostic::new(
                "E0201",
                "expected shared callback parameter or field",
                e.span,
            ));
        }
        path.reverse();
        let field = path.join(".");
        let Some((_, slot)) = self.fields.iter().find(|(f, _)| f == &field) else {
            return Err(Diagnostic::new(
                "E0201",
                "unknown shared field or unsupported whole record access",
                e.span,
            ));
        };
        e.kind = if self.published && !field.is_empty() {
            let index = self.fields.iter().position(|(f, _)| f == &field).unwrap();
            ExprKind::Member {
                value: Box::new(Expr {
                    kind: ExprKind::Name(self.fields[0].1.clone()),
                    span: e.span.synthetic(29),
                }),
                name: index.to_string(),
            }
        } else {
            ExprKind::Name(slot.clone())
        };
        Ok(())
    }

    fn input(&self, param: &str, e: &mut Expr) -> Result<()> {
        match &mut e.kind {
            ExprKind::Literal(Literal::Integer(_) | Literal::Bool(_)) => Ok(()),
            ExprKind::Group(x)
            | ExprKind::Unary {
                operator: "!" | "-" | "~",
                value: x,
            } => self.input(param, x),
            ExprKind::Call {
                callee, arguments, ..
            } if matches!(&callee.kind,ExprKind::Name(n) if !n.starts_with('$') && n!=param) => {
                for arg in arguments {
                    self.input(param, arg)?;
                }
                let span = e.span;
                let inner = std::mem::replace(
                    e,
                    Expr {
                        kind: ExprKind::Tuple(vec![]),
                        span,
                    },
                );
                *e = call("$shared_pure", vec![inner], span);
                Ok(())
            }
            ExprKind::Binary { left, right, .. } => {
                self.input(param, left)?;
                self.input(param, right)
            }
            _ => self.slot(param, e),
        }
    }

    fn edit(&self, param: &str, block: &mut Block) -> Result<()> {
        for statement in &mut block.statements {
            match &mut statement.kind {
                StatementKind::Expression(Expr {
                    kind: ExprKind::Assign { place, value, .. },
                    ..
                }) => {
                    self.slot(param, place)?;
                    self.input(param, value)?;
                }
                StatementKind::Expression(Expr {
                    kind:
                        ExprKind::If {
                            condition,
                            then_block,
                            else_branch: None,
                        },
                    ..
                }) => {
                    if !matches!(&condition.kind,ExprKind::Name(n) if n!=param) {
                        self.input(param, condition)?;
                    }
                    self.edit(param, then_block)?;
                }
                _ => {
                    return Err(Diagnostic::new(
                        "E0201",
                        "shared edit permits only scalar updates and conditions",
                        statement.span,
                    ))
                }
            }
        }
        Ok(())
    }
}

fn call(name: &str, arguments: Vec<Expr>, span: Span) -> Expr {
    Expr {
        span,
        kind: ExprKind::Call {
            callee: Box::new(Expr {
                span,
                kind: ExprKind::Name(name.into()),
            }),
            types: vec![],
            arguments,
        },
    }
}

impl Cell {
    pub(super) fn parameter(name: String, span: Span, key: &str) -> Self {
        let shape = key.trim_start_matches("$shared_");
        let names = if shape.starts_with('$') {
            shape.split('$').skip(1).step_by(2).collect()
        } else {
            vec![""]
        };
        Self {
            name,
            fields: names
                .into_iter()
                .map(|field| (field.into(), format!("$draft_{}", span.start)))
                .collect(),
            published: true,
        }
    }

    fn transaction(&self, body: &mut Block, edit: bool) {
        let span = body.span;
        let draft = self.fields[0].1.clone();
        let old = format!("$before_{}", span.start);
        let var = |name: &str, i| Expr {
            kind: ExprKind::Name(name.into()),
            span: span.synthetic(i),
        };
        let load = call(
            "$shared_load",
            vec![var(&self.name, 11)],
            span.synthetic(12),
        );
        if !edit {
            body.statements
                .insert(0, binding(draft, None, load, span.synthetic(13), false));
            return;
        }
        let mut statements = vec![
            binding(old.clone(), None, load, span.synthetic(13), false),
            binding(draft.clone(), None, var(&old, 14), span.synthetic(15), true),
        ];
        statements.append(&mut body.statements);
        let commit = call(
            "$shared_commit",
            vec![var(&self.name, 16), var(&old, 17), var(&draft, 18)],
            span.synthetic(19),
        );
        let expr = |kind, i| Statement {
            span: span.synthetic(i),
            kind: StatementKind::Expression(Expr {
                kind,
                span: span.synthetic(i),
            }),
        };
        statements.push(expr(
            ExprKind::If {
                condition: Box::new(commit),
                then_block: Block {
                    statements: vec![Statement {
                        kind: StatementKind::Break,
                        span: span.synthetic(20),
                    }],
                    span: span.synthetic(21),
                },
                else_branch: None,
            },
            22,
        ));
        body.statements.push(expr(
            ExprKind::While {
                condition: Box::new(Expr {
                    kind: ExprKind::Literal(Literal::Bool(true)),
                    span: span.synthetic(23),
                }),
                body: Block {
                    statements,
                    span: span.synthetic(24),
                },
            },
            25,
        ));
    }
}
