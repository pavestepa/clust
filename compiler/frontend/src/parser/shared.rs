//! Task-local shared bindings. Hidden scalar slots cannot be passed to another
//! task. Only finite, effect-free operations can observe or update the slots.
use super::*;

#[derive(Clone)]
pub(super) struct Cell {
    pub(super) name: String,
    fields: Vec<(String, String)>,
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
            (self.pos,self.last) = saved;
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
        let record = ty.is_none() && self.eat("{");
        let mut fields = Vec::new();
        loop {
            self.lines();
            let field = if record {
                let key = self.name()?;
                if fields.iter().any(|(f, _)| f == &key) {
                    return Err(self.error("duplicate shared field"));
                }
                self.expect(":")?;
                self.lines();
                key
            } else {
                String::new()
            };
            let value = self.expr(0, false, false)?;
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
            out.push(binding(
                slot.clone(),
                ty.clone(),
                value.clone(),
                value.span.synthetic(1),
                true,
            ));
            fields.push((field, slot));
            self.lines();
            if !record || !self.eat(",") {
                break;
            }
            self.lines();
            if self.at("}") {
                break;
            }
        }
        if record {
            self.expect("}")?;
        }
        self.statement_end()?;
        self.cells.push(Cell { name, fields });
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
        Ok(Expr {
            span: body.span,
            kind: ExprKind::Branch(body),
        })
    }
}

impl Cell {
    fn slot(&self, param: &str, e: &mut Expr) -> Result<()> {
        let field = match &e.kind {
            ExprKind::Name(n) if n == param => "",
            ExprKind::Member { value, name } if matches!(&value.kind,ExprKind::Name(n) if n==param) => {
                name
            }
            _ => {
                return Err(Diagnostic::new(
                    "E0201",
                    "expected shared callback parameter or field",
                    e.span,
                ))
            }
        };
        let Some((_, slot)) = self.fields.iter().find(|(f, _)| f == field) else {
            return Err(Diagnostic::new(
                "E0201",
                "unknown shared field or unsupported whole record access",
                e.span,
            ));
        };
        e.kind = ExprKind::Name(slot.clone());
        Ok(())
    }

    fn input(&self, param: &str, e: &mut Expr) -> Result<()> {
        match &mut e.kind {
            ExprKind::Literal(Literal::Integer(_) | Literal::Bool(_)) => Ok(()),
            ExprKind::Group(x) => self.input(param, x),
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
