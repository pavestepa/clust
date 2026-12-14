use super::*;

impl Rewrite<'_> {
    pub(super) fn block(&mut self, block: &mut Block) {
        self.scopes.push(BTreeSet::new());
        let mut literals = Vec::new();
        for (index, statement) in block.statements.iter_mut().enumerate() {
            match &mut statement.kind {
                StatementKind::Binding {
                    pattern, ty, value, ..
                } => {
                    if let Some(ty) = ty {
                        self.ty(ty);
                    }
                    self.expr(value);
                    if let Some(ty) = ty {
                        lower_array_literal(ty, value);
                    }
                    if let Some(id) = self.array_binding(pattern, ty.as_ref(), value) {
                        literals.push((index, id));
                    }
                    self.pattern(pattern);
                }
                StatementKind::Promote(value) | StatementKind::Expression(value) => {
                    self.expr(value)
                }
                StatementKind::Return(Some(value)) => {
                    self.expr(value);
                    self.array_result(value);
                    if let Some(ty) = &self.result_type {
                        lower_array_literal(ty, value);
                    }
                }
                StatementKind::Unsafe(block) => self.block(block),
                _ => {}
            }
        }
        for (index, id) in literals {
            if let StatementKind::Binding { value, .. } = &mut block.statements[index].kind {
                if let Some(ty) = self.arrays.vector(id, value.span) {
                    lower_array_literal(&ty, value);
                }
            }
        }
        self.arrays.leave(self.scopes.len() - 1);
        self.scopes.pop();
    }
}

impl Rewrite<'_> {
    pub(super) fn expr(&mut self, value: &mut Expr) {
        fn expression_path(value: &Expr) -> Option<Vec<String>> {
            match &value.kind {
                ExprKind::Name(name) => Some(vec![name.clone()]),
                ExprKind::Member { value, name } => {
                    let mut path = expression_path(value)?;
                    path.push(name.clone());
                    Some(path)
                }
                _ => None,
            }
        }
        if let Some(mut path) = expression_path(value) {
            let original = path.clone();
            self.path(&mut path, value.span);
            if path != original {
                let mut rewritten = Expr {
                    kind: ExprKind::Name(path[0].clone()),
                    span: value.span,
                };
                for name in path.into_iter().skip(1) {
                    rewritten = Expr {
                        kind: ExprKind::Member {
                            value: Box::new(rewritten),
                            name,
                        },
                        span: value.span,
                    };
                }
                *value = rewritten;
                return;
            }
        }
        match &mut value.kind {
            ExprKind::Closure(function) => self.function(function),
            ExprKind::Name(name) => self.name(name),
            ExprKind::Literal(_) => {}
            ExprKind::Group(value)
            | ExprKind::Unary { value, .. }
            | ExprKind::Member { value, .. } => self.expr(value),
            ExprKind::Specialize { value, arguments } => {
                self.expr(value);
                self.arguments(arguments);
            }
            ExprKind::Tuple(values) | ExprKind::Array(values) => {
                for value in values {
                    self.expr(value);
                }
            }
            ExprKind::Construct { ty, fields } => {
                self.ty(ty);
                for (_, value) in fields {
                    self.expr(value);
                }
            }
            ExprKind::New { ty, arguments } => {
                self.ty(ty);
                for value in arguments {
                    self.expr(value);
                }
            }
            ExprKind::Call {
                callee,
                types,
                arguments,
            } => {
                self.expr(callee);
                self.arguments(types);
                for value in arguments.iter_mut() {
                    self.expr(value);
                }
                self.array_receiver(callee, arguments);
                if let ExprKind::Name(name) = &callee.kind {
                    if !self.scopes.iter().any(|scope| scope.contains(name)) {
                        if let Some(params) = self.arrays.parameters.get(name).cloned() {
                            for (i, ty) in params {
                                if let Some(arg) = arguments.get_mut(i) {
                                    self.expect_array(arg, &ty);
                                    lower_array_literal(&ty, arg);
                                }
                            }
                        }
                    }
                }
            }
            ExprKind::Index { value, index } => {
                self.expr(value);
                self.expr(index);
            }
            ExprKind::Binary { left, right, .. } => {
                self.expr(left);
                self.expr(right);
            }
            ExprKind::Assign { place, value, .. } => {
                self.expr(place);
                self.expr(value);
            }
            ExprKind::Cast { value, ty } => {
                self.expr(value);
                self.ty(ty);
            }
            ExprKind::If {
                condition,
                then_block,
                else_branch,
            } => {
                self.expr(condition);
                self.block(then_block);
                if let Some(branch) = else_branch {
                    self.expr(branch);
                }
            }
            ExprKind::While { condition, body } => {
                self.expr(condition);
                self.block(body);
            }
            ExprKind::Branch(block) => self.block(block),
            ExprKind::Match { value, arms } => {
                self.expr(value);
                for arm in arms {
                    self.scopes.push(BTreeSet::new());
                    self.pattern(&mut arm.pattern);
                    if let Some(guard) = &mut arm.guard {
                        self.expr(guard);
                    }
                    self.expr(&mut arm.value);
                    self.scopes.pop();
                }
            }
        }
    }
}

// A typed array literal owns a growable buffer. Use the same checked
// constructor and push operations as hand-written library code.
fn lower_array_literal(ty: &Type, value: &mut Expr) {
    let TypeKind::Named { path, arguments } = &ty.kind else {
        return;
    };
    if path != &["$core_vec"] {
        return;
    }
    let [TypeArgument::Type(element)] = arguments.as_slice() else {
        return;
    };
    let ExprKind::Array(items) = &mut value.kind else {
        return;
    };
    let span = value.span;
    let name = format!("$array_{}_{}", span.source.0, span.start);
    let local = |site| Expr {
        kind: ExprKind::Name(name.clone()),
        span: site,
    };
    let mut statements = vec![Statement {
        span: span.synthetic(1),
        kind: StatementKind::Binding {
            mutable: true,
            pattern: Pattern {
                kind: PatternKind::Binding {
                    name: name.clone(),
                    by_ref: false,
                    mutable: true,
                },
                span: span.synthetic(2),
            },
            ty: None,
            value: Expr {
                kind: ExprKind::New {
                    ty: ty.clone(),
                    arguments: Vec::new(),
                },
                span: span.synthetic(3),
            },
        },
    }];
    for mut item in std::mem::take(items) {
        lower_array_literal(element, &mut item);
        let site = item.span;
        let method = Expr {
            kind: ExprKind::Member {
                value: Box::new(local(site.synthetic(8))),
                name: "push".into(),
            },
            span: site.synthetic(9),
        };
        let call = Expr {
            kind: ExprKind::Call {
                callee: Box::new(method),
                types: Vec::new(),
                arguments: vec![item],
            },
            span: site.synthetic(10),
        };
        statements.push(Statement {
            kind: StatementKind::Expression(call),
            span: site.synthetic(11),
        });
    }
    statements.push(Statement {
        kind: StatementKind::Expression(local(span.synthetic(4))),
        span: span.synthetic(5),
    });
    value.kind = ExprKind::Branch(Block { statements, span });
}
