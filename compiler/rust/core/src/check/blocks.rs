use super::*;

impl Checker<'_> {
    pub(super) fn block(
        &mut self,
        source: &a::Block,
        expected: Option<&Type>,
        value_context: bool,
    ) -> Result<h::Block> {
        let storage_start = self.locals.len();
        self.continuations.push((source.clone(), 0));
        self.scopes.push(BTreeMap::new());
        self.promotions.push(Default::default());
        let mut statements = Vec::new();
        let mut result = Type::Unit;
        let mut diverges = false;
        for (index, statement) in source.statements.iter().enumerate() {
            self.continuations.last_mut().unwrap().1 = index;
            let last = index + 1 == source.statements.len();
            self.prepare_rebindings(statement, storage_start, &mut statements)?;
            if self.fresh_version(statement, storage_start, &mut statements)? {
                continue;
            }
            let mut checked = match &statement.kind {
                a::StatementKind::Binding {
                    mutable,
                    pattern,
                    ty,
                    value,
                } => {
                    if let a::PatternKind::Binding { name, .. } = &pattern.kind {
                        if *mutable
                            && self
                                .lookup(name)
                                .is_some_and(|id| self.readonly_parameters.contains(&id))
                        {
                            return Err(error(pattern.span, "E0317", "cannot redeclare a read-only parameter as mutable; use a different local name"));
                        }
                    }
                    if views::has_ref(pattern) {
                        statements.push(self.view_binding(pattern, value, ty.as_ref())?);
                        continue;
                    }
                    if !matches!(
                        pattern.kind,
                        a::PatternKind::Binding { by_ref: false, .. } | a::PatternKind::Wildcard
                    ) && uses::binds(pattern)
                        && self.needs_pattern_view(value)
                    {
                        statements.push(self.view_binding(
                            &views::inferred_pattern(pattern, *mutable),
                            value,
                            ty.as_ref(),
                        )?);
                        continue;
                    }
                    let ty = ty
                        .as_ref()
                        .map(|ty| resolve_type_with(ty, self.constants, self.nominals))
                        .transpose()?;
                    let hint = self.storage_hints.get(&storage::key(pattern.span)).cloned();
                    if let (Some(annotation), Some(hint)) = (&ty, &hint) {
                        same(annotation, hint, pattern.span)?;
                    }
                    let writable_index =
                        *mutable && matches!(value.kind, a::ExprKind::Index { .. });
                    let value = self.expr(value, hint.as_ref().or(ty.as_ref()), true)?;
                    if let Some(hint) = &hint {
                        let joined = storage::union(hint, &value.ty, pattern.span)?;
                        if joined != *hint {
                            self.storage_requests
                                .insert(storage::key(pattern.span), joined);
                        } else if value.ty != *hint && !self.request_storage_mode(&value, hint)? {
                            self.same_storage_mode(hint, &value.ty, value.span)?;
                        }
                    }
                    if let a::PatternKind::Binding {
                        name,
                        by_ref: false,
                        ..
                    } = &pattern.kind
                    {
                        if let Some((condition, first, second)) = Self::named_choice(&value) {
                            if *mutable {
                                self.mutable_place(first)?;
                                self.mutable_place(second)?;
                            }
                            let local =
                                self.local(name.clone(), value.ty.clone(), *mutable, pattern.span)?;
                            self.locals[local].view = Some(if *mutable {
                                crate::mir::loans::Access::Mutable
                            } else {
                                crate::mir::loans::Access::Readonly
                            });
                            self.storage_sources
                                .insert(local, vec![first.clone(), second.clone()]);
                            let arm = |place: &h::Expr| h::Block {
                                storage: vec![],
                                construction: vec![],
                                diverges: false,
                                result: Type::Unit,
                                span: place.span,
                                statements: vec![h::Statement::Evaluate(h::Expr {
                                    kind: h::ExprKind::Borrow {
                                        local,
                                        place: Box::new(place.clone()),
                                    },
                                    ty: Type::Unit,
                                    span: place.span,
                                })],
                            };
                            statements.push(h::Statement::Evaluate(h::Expr {
                                kind: h::ExprKind::If {
                                    condition: Box::new(condition.clone()),
                                    yes: arm(first),
                                    no: Some(arm(second)),
                                },
                                ty: Type::Unit,
                                span: value.span,
                            }));
                            continue;
                        }
                    }
                    // NMM §7.1: a binding of an existing non-Copy place is an alias
                    // (R, or W for `var`); it never becomes a move by absence of
                    // later uses. Ownership transfers only in owning contexts.
                    if (!value.ty.copyable() || matches!(value.ty, Type::Array(..)))
                        && (views::place(&value)
                            || (writable_index && self.pending_result_place(&value)))
                    {
                        let a::StatementKind::Binding {
                            value: source,
                            ty: annotation,
                            ..
                        } = &statement.kind
                        else {
                            unreachable!()
                        };
                        statements.push(self.view_binding(
                            &views::inferred_pattern(pattern, *mutable),
                            source,
                            annotation.as_ref(),
                        )?);
                        continue;
                    }
                    let value_diverges = expression_diverges(&value);
                    let id = self.locals.len();
                    self.locals.push(h::Local {
                        view: None,
                        name: "<binding value>".into(),
                        ty: value.ty.clone(),
                        mutable: false,
                        span: pattern.span,
                    });
                    let reference = h::Expr {
                        kind: h::ExprKind::Local(id),
                        ty: value.ty.clone(),
                        span: pattern.span,
                    };
                    self.storage_sources.insert(id, vec![value.clone()]);
                    let mut bindings = vec![h::Statement::Initialize(id, value)];
                    self.scopes.push(BTreeMap::new());
                    let first = self.locals.len();
                    let (_, irrefutable, _) = self.pattern(pattern, &reference, &mut bindings)?;
                    if !irrefutable {
                        return Err(error(
                            pattern.span,
                            "E0344",
                            "binding requires an irrefutable pattern",
                        ));
                    }
                    if *mutable {
                        for local in &mut self.locals[first..] {
                            local.mutable = true;
                        }
                    }
                    let names = self.scopes.pop().unwrap();
                    if matches!(pattern.kind, a::PatternKind::Binding { by_ref: false, .. }) {
                        self.storage_roots.extend(names.values().copied());
                        if let Some(&holder) = names.values().next() {
                            self.track_inputs(holder, id);
                        }
                    }
                    self.scopes.last_mut().unwrap().extend(names);
                    diverges |= value_diverges;
                    h::Statement::Evaluate(h::Expr {
                        kind: h::ExprKind::Block(h::Block {
                            construction: vec![],
                            storage: vec![],
                            statements: bindings,
                            result: Type::Unit,
                            diverges: value_diverges,
                            span: pattern.span,
                        }),
                        ty: Type::Unit,
                        span: pattern.span,
                    })
                }
                a::StatementKind::Promote(value) => {
                    let a::ExprKind::Name(name) = &value.kind else {
                        return Err(error(
                            value.span,
                            "E0317",
                            "owner promotion requires a local binding",
                        ));
                    };
                    let id = self.lookup(name).ok_or_else(|| {
                        error(
                            value.span,
                            "E0317",
                            "owner promotion requires an existing owner",
                        )
                    })?;
                    if self.locals[id].view.is_some() {
                        return Err(error(
                            value.span,
                            "E0317",
                            "cannot promote a borrowed binding",
                        )
                        .with_note(
                            self.locals[id].span,
                            format!(
                                "`{name}` refers to a value owned elsewhere; declare it as `var {name}` here (for a parameter, `var {name}: T`) to change it"
                            ),
                        ));
                    }
                    if self.readonly_parameters.contains(&id) {
                        return Err(error(
                            value.span,
                            "E0317",
                            "cannot promote a read-only parameter; use a different local name",
                        ));
                    }
                    self.promotions.last_mut().unwrap().insert(id);
                    self.promoted_locals.insert(id);
                    // A read checks initialization and overlapping exclusive loans.
                    // Subsequent writes are checked against shared loans by COLI.
                    let ty = self.locals[id].ty.clone();
                    if ty.copyable() {
                        // Copying the value out is enough and adds no view, so
                        // the function stays eligible for worker mobility.
                        h::Statement::Evaluate(h::Expr {
                            kind: h::ExprKind::Local(id),
                            ty,
                            span: value.span,
                        })
                    } else {
                        self.promotion_borrow(id, ty, value.span, statement.span)
                    }
                }
                a::StatementKind::Expression(value) => {
                    let checked = self.expr(
                        value,
                        if last && value_context {
                            expected
                        } else {
                            None
                        },
                        last && value_context,
                    )?;
                    if !diverges && last && value_context {
                        if let Some(expected) = expected {
                            self.request_storage_mode(&checked, expected)?;
                        }
                        result = checked.ty.clone();
                    }
                    diverges |= expression_diverges(&checked);
                    h::Statement::Evaluate(checked)
                }
                a::StatementKind::Return(value) => {
                    let expected = self.actual_result.as_ref().unwrap_or(&self.result).clone();
                    let value = value
                        .as_ref()
                        .map(|v| self.expr(v, Some(&expected), true))
                        .transpose()?;
                    if let Some(value) = &value {
                        if !expression_diverges(value) {
                            same(&self.result, &value.ty, value.span)?;
                            self.request_storage_mode(value, &expected)?;
                            if !self.actual_result.as_ref().is_some_and(|previous| {
                                previous.contains_views()
                                    && !value.ty.contains_views()
                                    && !self.mono.borrow().pending_results.is_empty()
                            }) {
                                self.actual_result =
                                    Some(if let Some(previous) = &self.actual_result {
                                        storage::union(previous, &value.ty, value.span)?
                                    } else {
                                        value.ty.clone()
                                    });
                            }
                        }
                    }
                    if value.is_none() && expected != Type::Unit {
                        return Err(error(
                            statement.span,
                            "E0304",
                            "return without value requires unit result",
                        ));
                    }
                    diverges = true;
                    h::Statement::Return(value)
                }
                a::StatementKind::Break | a::StatementKind::Continue => {
                    if self.loops == 0 {
                        return Err(error(
                            statement.span,
                            "E0305",
                            "loop control outside a loop",
                        ));
                    }
                    diverges = true;
                    if matches!(statement.kind, a::StatementKind::Break) {
                        h::Statement::Break
                    } else {
                        h::Statement::Continue
                    }
                }
                a::StatementKind::Unsafe(source) => {
                    self.unsafe_depth += 1;
                    let checked = self.block(source, None, false);
                    self.unsafe_depth -= 1;
                    let block = checked?;
                    diverges |= block.diverges;
                    h::Statement::Evaluate(h::Expr {
                        ty: block.result.clone(),
                        span: statement.span,
                        kind: h::ExprKind::Block(block),
                    })
                }
            };
            // A named owner can originate one or more lexical levels
            // below its observer. Extend only storage, never name lookup.
            if let h::Statement::Evaluate(h::Expr {
                kind: h::ExprKind::Borrow { local, place },
                ..
            }) = &checked
            {
                if *local < storage_start
                    && self.versionable(*local)
                    && matches!(place.kind, h::ExprKind::Local(_) | h::ExprKind::View(_))
                {
                    if let Some(owner) = self.forwarded_root(place, self.locals.len()) {
                        if *local < owner
                            && self.locals[owner].view.is_none()
                            && self.locals[owner].ty == place.ty
                        {
                            let anchor = self.lifted.entry(owner).or_insert(*local);
                            *anchor = (*anchor).min(*local);
                        }
                    }
                }
            }
            // The assignment owns the old-field cleanup. Establish the new
            // identity only on its normal successor, never before evaluation.
            self.guarded_store(statement, &mut checked)?;
            self.join_installations(&mut checked)?;
            let retained = self.field_binding(statement, &checked)?;
            statements.push(checked);
            statements.extend(retained);
        }
        self.scopes.pop();
        self.promotions.pop();
        self.continuations.pop();
        if value_context && !diverges {
            if let Some(expected) = expected {
                same(expected, &result, source.span)?;
            }
        }
        Ok(h::Block {
            construction: vec![],
            storage: (storage_start..self.locals.len())
                .filter(|id| {
                    self.lifted
                        .get(id)
                        .is_none_or(|anchor| *anchor >= storage_start)
                })
                .collect(),
            statements,
            result,
            diverges,
            span: source.span,
        })
    }

    /// A short read loan checks that a promoted owner without a copy is
    /// initialized and has no overlapping exclusive loan.
    fn promotion_borrow(
        &mut self,
        id: usize,
        ty: Type,
        value: Span,
        statement: Span,
    ) -> h::Statement {
        let temporary = self.locals.len();
        self.locals.push(h::Local {
            name: "<promotion check>".into(),
            ty: ty.clone(),
            mutable: false,
            view: Some(crate::mir::loans::Access::Readonly),
            span: value,
        });
        let borrow = h::Expr {
            kind: h::ExprKind::Borrow {
                local: temporary,
                place: Box::new(h::Expr {
                    kind: h::ExprKind::Local(id),
                    ty,
                    span: value,
                }),
            },
            ty: Type::Unit,
            span: value,
        };
        h::Statement::Evaluate(h::Expr {
            kind: h::ExprKind::Block(h::Block {
                construction: vec![],
                storage: vec![temporary],
                statements: vec![h::Statement::Evaluate(borrow)],
                result: Type::Unit,
                diverges: false,
                span: statement,
            }),
            ty: Type::Unit,
            span: statement,
        })
    }
}

impl Checker<'_> {
    /// An already owned slot keeps its layout on assignment. If the source
    /// name is read again, bind it to the installed object for this scope.
    /// The ordinary loan checker still guards replacement and scope exit.
    fn field_binding(
        &mut self,
        source: &a::Statement,
        checked: &h::Statement,
    ) -> Result<Option<h::Statement>> {
        let (a::StatementKind::Expression(source), h::Statement::Evaluate(expr)) =
            (&source.kind, checked)
        else {
            return Ok(None);
        };
        use h::ExprKind as K;
        let installed;
        let (place, value, rhs) = match (&source.kind, &expr.kind) {
            (
                a::ExprKind::Assign { value: rhs, .. },
                K::Assign {
                    place,
                    operator: "=",
                    value,
                },
            ) => (place, value.as_ref(), rhs.as_ref()),
            (
                a::ExprKind::Call {
                    arguments: inputs, ..
                },
                K::Call(id, args),
            ) => {
                let mono = self.mono.borrow();
                let Some(body) = mono.bodies.get(id) else {
                    return Ok(None);
                };
                let facts = mono.consuming.borrow();
                let Some(effect) = facts.stores.get(consume::base_name(&body.name)) else {
                    return Ok(None);
                };
                if effect.guard.is_some() {
                    return Ok(None);
                }
                let (
                    Some(h::Expr {
                        kind:
                            K::ArgumentView {
                                place: holder,
                                access: crate::mir::loans::Access::Mutable,
                            },
                        ..
                    }),
                    Some(value),
                ) = (args.get(effect.receiver), args.get(effect.input))
                else {
                    return Ok(None);
                };
                let Some(rhs) = inputs.iter().find(|item| item.span == value.span) else {
                    return Ok(None);
                };
                let Some(fields) = self.nominals.fields(&holder.ty) else {
                    return Ok(None);
                };
                let Some(field) = fields.get(effect.field) else {
                    return Ok(None);
                };
                installed = Box::new(h::Expr {
                    kind: K::Field(holder.clone(), effect.field),
                    ty: field.ty.clone(),
                    span: holder.span,
                });
                (&installed, value, rhs)
            }
            _ => return Ok(None),
        };
        self.installed_binding(place, value, rhs)
    }

    fn installed_binding(
        &mut self,
        place: &h::Expr,
        value: &h::Expr,
        rhs: &a::Expr,
    ) -> Result<Option<h::Statement>> {
        let (h::ExprKind::Field(base, _), h::ExprKind::Local(id)) = (&place.kind, &value.kind)
        else {
            return Ok(None);
        };
        if !matches!(&value.ty, Type::Class { name, copy: false, .. } if !name.starts_with('$'))
            || !matches!(base.ty, Type::Class { .. })
            || place.ty != value.ty
            || !self.field_view_needed(rhs)
        {
            return Ok(None);
        }
        let mut root = &**base;
        while let h::ExprKind::Field(parent, _) = &root.kind {
            root = parent;
        }
        let h::ExprKind::Local(holder) = root.kind else {
            return Ok(None);
        };
        let owner = &self.locals[*id];
        if holder == *id
            || owner.name.starts_with('<')
            || self.lookup(&owner.name) != Some(*id)
            || self.storage_parameters.contains(id)
            || self.storage_parameters.contains(&holder)
        {
            return Ok(None);
        }
        let mutable = self.writable_local(*id);
        let local = self.local(owner.name.clone(), value.ty.clone(), mutable, value.span)?;
        self.locals[local].view = Some(if mutable {
            crate::mir::loans::Access::Mutable
        } else {
            crate::mir::loans::Access::Readonly
        });
        self.storage_sources.insert(local, vec![place.clone()]);
        self.installations.insert(local, *id);
        Ok(Some(h::Statement::Evaluate(h::Expr {
            kind: h::ExprKind::Borrow {
                local,
                place: Box::new(place.clone()),
            },
            ty: Type::Unit,
            span: value.span,
        })))
    }
}

impl Checker<'_> {
    pub(super) fn track_inputs(&mut self, holder: usize, temp: usize) {
        use h::ExprKind as K;
        // A live task is also an observer. Retain the roots behind its
        // arguments across lexical scopes, even at their last named use.
        if matches!(self.locals[holder].ty, Type::Task(_)) {
            if let Some(h::Expr {
                kind: K::Binary("task_spawn", _, inputs),
                ..
            }) = self.storage_sources.get(&temp).and_then(|v| v.first())
            {
                if let K::Tuple(args) = &inputs.kind {
                    let mut owners = args
                        .iter()
                        .filter_map(|arg| match &arg.kind {
                            K::ArgumentView { place, .. } => self
                                .forwarded_root(place, temp)
                                .or_else(|| Self::task_root(place)),
                            _ => None,
                        })
                        .collect::<Vec<_>>();
                    let mut next = 0;
                    while next < owners.len() {
                        for &(alias, owner) in &self.retained_inputs {
                            if owners[next] == alias && !owners.contains(&owner) {
                                owners.push(owner);
                            }
                        }
                        next += 1;
                    }
                    self.retained_inputs
                        .extend(owners.into_iter().map(|id| (holder, id)));
                }
            }
            return;
        }
        if !matches!(self.locals[holder].ty, Type::Class { .. })
            || (self.locals[holder].view.is_none() && !self.locals[holder].ty.contains_views())
        {
            return;
        }
        let Some(value) = self.storage_sources.get(&temp).and_then(|v| v.first()) else {
            return;
        };
        let args = match &value.kind {
            K::BorrowedCall { arguments, .. } if arguments.len() > 1 => arguments,
            K::New { arguments, .. } | K::StorageCall { arguments, .. } | K::Call(_, arguments) => {
                arguments
            }
            _ => return,
        };
        for arg in args {
            if let K::ArgumentView { place, .. } = &arg.kind {
                if let K::Local(owner) = place.kind {
                    self.retained_inputs.push((holder, owner));
                }
            }
        }
    }

    pub(super) fn observed_owner(&self, id: usize, span: Span) -> bool {
        self.has_observer(id, span)
            || self.retained_inputs.iter().any(|&(holder, owner)| {
                let local = &self.locals[holder];
                owner == id
                    && self.lookup(&local.name) == Some(holder)
                    && (self.value_uses.get(&local.name).is_some_and(|uses| {
                        uses.iter()
                            .any(|s| s.source == span.source && s.start >= span.end)
                    }) || self.has_observer(holder, span))
            })
    }

    fn versionable(&self, id: usize) -> bool {
        !self.storage_parameters.contains(&id)
            && !self.parameter_views.contains(&id)
            && !self.class_parameter(id)
            && self.writable_local(id)
            && matches!(&self.locals[id].ty,Type::Class{name,copy:false,..} if !name.starts_with('$'))
    }

    // One writable name spans all exits, including the zero-trip path of
    // a loop. Entering a branch never constructs the replacement eagerly.
    fn prepare_rebindings(
        &mut self,
        statement: &a::Statement,
        start: usize,
        out: &mut Vec<h::Statement>,
    ) -> Result<()> {
        use a::ExprKind as K;
        fn collect<'a>(
            expr: &'a a::Expr,
            hidden: &mut Vec<&'a String>,
            targets: &mut Vec<(&'a String, Span, Option<&'a a::Expr>)>,
        ) {
            match &expr.kind {
                K::If {
                    then_block,
                    else_branch,
                    ..
                } => {
                    visit(then_block, hidden, targets);
                    if let Some(other) = else_branch {
                        collect(other, hidden, targets);
                    }
                }
                K::While { body, .. } | K::Branch(body) => visit(body, hidden, targets),
                K::Assign {
                    place,
                    operator: "=",
                    value,
                } => {
                    if let K::Name(name) = &place.kind {
                        if !hidden.contains(&name) {
                            let inner =
                                matches!(&value.kind,K::Name(other) if hidden.contains(&other));
                            targets.push((name, place.span, inner.then_some(value)));
                        }
                    }
                }
                _ => {}
            }
        }
        fn visit<'a>(
            block: &'a a::Block,
            hidden: &mut Vec<&'a String>,
            targets: &mut Vec<(&'a String, Span, Option<&'a a::Expr>)>,
        ) {
            let scope = hidden.len();
            for statement in &block.statements {
                match &statement.kind {
                    a::StatementKind::Binding { pattern, .. } => {
                        if let a::PatternKind::Binding { name, .. } = &pattern.kind {
                            hidden.push(name);
                        }
                    }
                    a::StatementKind::Expression(expr) => collect(expr, hidden, targets),
                    _ => {}
                }
            }
            hidden.truncate(scope);
        }
        let a::StatementKind::Expression(expr) = &statement.kind else {
            return Ok(());
        };
        if !matches!(expr.kind, K::If { .. } | K::While { .. } | K::Branch(_)) {
            return Ok(());
        }
        let mut targets = vec![];
        collect(expr, &mut vec![], &mut targets);
        for (name, span, inner) in targets {
            let Some(id) = self.lookup(name) else {
                continue;
            };
            if id < start
                || self.locals[id].view.is_some()
                || !self.versionable(id)
                || (!self.observed_owner(id, span)
                    && !inner.is_some_and(|rhs| self.field_view_needed(rhs)))
            {
                continue;
            }
            let ty = self.locals[id].ty.clone();
            let slot = self.local(name.clone(), ty.clone(), true, span)?;
            self.locals[slot].view = Some(crate::mir::loans::Access::Mutable);
            let original = h::Expr {
                kind: h::ExprKind::Local(id),
                span,
                ty,
            };
            self.storage_sources.insert(slot, vec![original.clone()]);
            out.push(h::Statement::Evaluate(h::Expr {
                kind: h::ExprKind::Borrow {
                    local: slot,
                    place: Box::new(original),
                },
                span,
                ty: Type::Unit,
            }));
        }
        Ok(())
    }

    fn fresh_version(
        &mut self,
        statement: &a::Statement,
        start: usize,
        out: &mut Vec<h::Statement>,
    ) -> Result<bool> {
        let a::StatementKind::Expression(expr) = &statement.kind else {
            return Ok(false);
        };
        let a::ExprKind::Assign {
            place,
            operator: "=",
            value,
        } = &expr.kind
        else {
            return Ok(false);
        };
        let a::ExprKind::Name(name) = &place.kind else {
            return Ok(false);
        };
        if !matches!(value.kind, a::ExprKind::New { .. })
            && !matches!(&value.kind,a::ExprKind::Call{callee,arguments,..} if arguments.is_empty() && matches!(callee.kind,a::ExprKind::Name(..)))
        {
            return Ok(false);
        }
        let Some(id) = self.lookup(name) else {
            return Ok(false);
        };
        let outer = id < start;
        if !self.versionable(id)
            || (self.locals[id].view.is_none() && (outer || !self.observed_owner(id, expr.span)))
        {
            return Ok(false);
        }
        let ty = self.locals[id].ty.clone();
        let init = self.expr(value, Some(&ty), true)?;
        self.same_storage_mode(&ty, &init.ty, init.span)?;
        let slot = if outer {
            let slot = self.locals.len();
            self.locals.push(h::Local {
                name: "<rebound owner>".into(),
                ty: ty.clone(),
                span: place.span,
                mutable: true,
                view: None,
            });
            self.lifted.insert(slot, id);
            slot
        } else {
            self.local(name.clone(), ty.clone(), true, place.span)?
        };
        self.storage_roots.insert(slot);
        self.storage_sources.insert(slot, vec![init.clone()]);
        out.push(h::Statement::Initialize(slot, init));
        if outer {
            let replacement = h::Expr {
                kind: h::ExprKind::Local(slot),
                span: place.span,
                ty,
            };
            self.storage_sources
                .entry(id)
                .or_default()
                .push(replacement.clone());
            out.push(h::Statement::Evaluate(h::Expr {
                kind: h::ExprKind::Borrow {
                    local: id,
                    place: Box::new(replacement),
                },
                ty: Type::Unit,
                span: expr.span,
            }));
        }
        Ok(true)
    }

    // A choice of existing handles has two possible origins. Keep the
    // branch-local effects of a more complex expression in its original HIR.
    fn named_choice(value: &h::Expr) -> Option<(&h::Expr, &h::Expr, &h::Expr)> {
        use h::ExprKind as K;
        if !matches!(&value.ty, Type::Class {name,copy:false,..} if !name.starts_with('$')) {
            return None;
        }
        let K::If {
            condition,
            yes,
            no: Some(no),
        } = &value.kind
        else {
            return None;
        };
        fn local(block: &h::Block) -> Option<&h::Expr> {
            let [h::Statement::Evaluate(e)] = block.statements.as_slice() else {
                return None;
            };
            (block.storage.is_empty()
                && !block.diverges
                && matches!(e.kind, K::Local(_) | K::View(_)))
            .then_some(e)
        }
        let (first, second) = (local(yes)?, local(no)?);
        (value.ty == first.ty && value.ty == second.ty).then_some((condition, first, second))
    }

    // A one-sided consuming call would destroy the input on its untaken
    // path. For a transparent setter, lower its typed store at the caller.
    // The guard is evaluated once. All other arguments must be plain locals.
    fn guarded_store(&mut self, source: &a::Statement, checked: &mut h::Statement) -> Result<()> {
        use h::ExprKind as K;
        if let h::Statement::Evaluate(h::Expr {
            kind:
                K::Assign {
                    place,
                    operator: "=",
                    value,
                },
            span,
            ..
        }) = &*checked
        {
            if let K::Field(base, _) = &place.kind {
                if matches!(base.kind, K::Local(_)) {
                    if let Some((condition, first, second)) = Self::named_choice(value) {
                        if matches!(first.kind, K::Local(_)) && matches!(second.kind, K::Local(_)) {
                            *checked = self.store_choice(
                                *span,
                                place,
                                condition,
                                [Some(first), Some(second)],
                            )?;
                        }
                    }
                }
            }
            return Ok(());
        }
        let (
            a::StatementKind::Expression(a::Expr {
                kind:
                    a::ExprKind::Call {
                        arguments: inputs, ..
                    },
                ..
            }),
            h::Statement::Evaluate(h::Expr {
                kind: K::Call(id, args),
                span,
                ..
            }),
        ) = (&source.kind, &*checked)
        else {
            return Ok(());
        };
        let effect = {
            let mono = self.mono.borrow();
            let Some(body) = mono.bodies.get(id) else {
                return Ok(());
            };
            let facts = mono.consuming.borrow();
            let Some(effect) = facts.stores.get(consume::base_name(&body.name)) else {
                return Ok(());
            };
            effect.clone()
        };
        let Some(flag) = effect.guard else {
            return Ok(());
        };
        let mut extra = std::collections::BTreeSet::new();
        for (i, arg) in args.iter().enumerate() {
            if i == flag || i == effect.receiver || i == effect.input || Some(i) == effect.other {
                continue;
            }
            let K::ArgumentView {
                place,
                access: crate::mir::loans::Access::Mutable,
            } = &arg.kind
            else {
                return Ok(());
            };
            let K::Local(id) = place.kind else {
                return Ok(());
            };
            if !extra.insert(id) || !matches!(place.ty, Type::Bool | Type::Integer(_)) {
                return Ok(());
            }
        }
        let K::ArgumentView {
            place: holder,
            access: crate::mir::loans::Access::Mutable,
        } = &args[effect.receiver].kind
        else {
            return Ok(());
        };
        let K::Local(root) = holder.kind else {
            return Ok(());
        };
        let Some(field) = self
            .nominals
            .fields(&holder.ty)
            .and_then(|fs| fs.get(effect.field).cloned())
        else {
            return Ok(());
        };
        let place = h::Expr {
            kind: K::Field(holder.clone(), effect.field),
            ty: field.ty,
            span: holder.span,
        };
        let condition = &args[flag];
        fn independent(e: &h::Expr) -> bool {
            if !e.ty.copyable() {
                return false;
            }
            match &e.kind {
                K::Local(_) | K::View(_) | K::Value(_) => true,
                K::ArgumentView { place, .. } | K::Unary(_, place) => independent(place),
                K::Binary(_, x, y) => independent(x) && independent(y),
                K::Call(_, args) => args.iter().all(independent),
                _ => false,
            }
        }
        if condition.ty != Type::Bool || !independent(condition) {
            return Ok(());
        }
        let mut arms = [None, None];
        let mut needed = false;
        for (arm, slot) in [Some(effect.input), effect.other].into_iter().enumerate() {
            let Some(slot) = slot else { continue };
            let value = &args[slot];
            let K::Local(owner) = value.kind else {
                return Ok(());
            };
            if root == owner || self.storage_parameters.contains(&owner) || value.ty != place.ty {
                return Ok(());
            }
            let Some(rhs) = inputs.iter().find(|e| e.span == value.span) else {
                return Ok(());
            };
            needed |= self.field_view_needed(rhs);
            arms[arm] = Some(value);
        }
        if !needed {
            return Ok(());
        }
        let mut choice = self.store_choice(*span, &place, condition, arms)?;
        if !effect.effects.is_empty() {
            let h::Statement::Evaluate(h::Expr {
                kind: K::If {
                    yes, no: Some(no), ..
                },
                ..
            }) = &mut choice
            else {
                unreachable!()
            };
            for (branch, section) in [(yes, 1), (no, 3)] {
                let mut before = vec![];
                for op in &effect.effects {
                    if ![0, section, section + 1, 5].contains(&op.section) {
                        continue;
                    }
                    let mut e = op.expr.clone();
                    consume::map_effect(&mut e, usize::MAX, &|i, _| {
                        let K::ArgumentView { place, .. } = &args.get(i)?.kind else {
                            return None;
                        };
                        Some(place.kind.clone())
                    })
                    .expect("validated effect parameter");
                    if op.section <= section {
                        before.push(h::Statement::Evaluate(e));
                    } else {
                        branch.statements.push(h::Statement::Evaluate(e));
                    }
                }
                before.append(&mut branch.statements);
                branch.statements = before;
            }
        }
        *checked = choice;
        Ok(())
    }

    fn store_choice(
        &mut self,
        span: Span,
        place: &h::Expr,
        condition: &h::Expr,
        arms: [Option<&h::Expr>; 2],
    ) -> Result<h::Statement> {
        use h::ExprKind as K;
        let mut arm = |input: Option<&h::Expr>| -> Result<h::Block> {
            let start = self.locals.len();
            let mut statements = vec![];
            if let Some(value) = input {
                let K::Local(owner) = value.kind else {
                    unreachable!()
                };
                let rhs = a::Expr {
                    kind: a::ExprKind::Name(self.locals[owner].name.clone()),
                    span: value.span,
                };
                statements.push(h::Statement::Evaluate(h::Expr {
                    kind: K::Assign {
                        place: Box::new(place.clone()),
                        operator: "=",
                        value: Box::new(value.clone()),
                    },
                    ty: Type::Unit,
                    span,
                }));
                self.scopes.push(BTreeMap::new());
                let installed = self.installed_binding(place, value, &rhs);
                self.scopes.pop();
                statements.extend(installed?);
            }
            Ok(h::Block {
                storage: (start..self.locals.len()).collect(),
                construction: vec![],
                statements,
                result: Type::Unit,
                diverges: false,
                span,
            })
        };
        Ok(h::Statement::Evaluate(h::Expr {
            kind: K::If {
                condition: Box::new(condition.clone()),
                yes: arm(arms[0])?,
                no: Some(arm(arms[1])?),
            },
            ty: Type::Unit,
            span,
        }))
    }

    // Every normal predecessor defines the same outer view slot. On an
    // untaken store it still points at the original owner. No tag, copy
    // or change to the physical representation of the holder is needed.
    fn join_installations(&mut self, statement: &mut h::Statement) -> Result<()> {
        use h::ExprKind as K;
        let h::Statement::Evaluate(h::Expr {
            kind: K::If { yes, no, .. },
            ty: Type::Unit,
            span,
            ..
        }) = statement
        else {
            return Ok(());
        };
        let mut sources = BTreeMap::<usize, [Option<usize>; 2]>::new();
        for (arm, block) in [Some(&*yes), no.as_ref()].into_iter().enumerate() {
            let Some(block) = block else { continue };
            if block.diverges {
                continue;
            }
            for stmt in &block.statements {
                // A nested join defines its outer slots on both exits.
                // Inspect one normal exit and ignore its arm-local aliases.
                let (slice, site) = match stmt {
                    h::Statement::Evaluate(h::Expr {
                        kind:
                            K::If {
                                yes, no: Some(no), ..
                            },
                        span,
                        ..
                    }) => (
                        if yes.diverges {
                            &no.statements[..]
                        } else {
                            &yes.statements[..]
                        },
                        Some(*span),
                    ),
                    _ => (std::slice::from_ref(stmt), None),
                };
                for step in slice {
                    let h::Statement::Evaluate(h::Expr {
                        kind: K::Borrow { local, .. },
                        ..
                    }) = step
                    else {
                        continue;
                    };
                    if site.is_some_and(|s| self.locals[*local].span != s) {
                        continue;
                    }
                    if let Some(&owner) = self.installations.get(local) {
                        if self.lookup(&self.locals[owner].name) == Some(owner) {
                            sources.entry(owner).or_default()[arm] = Some(*local);
                        }
                    }
                }
            }
        }
        for (owner, inputs) in sources {
            let original = self.locals[owner].clone();
            let mutable = self.writable_local(owner);
            let local = self.local(original.name, original.ty.clone(), mutable, *span)?;
            self.locals[local].view = Some(if mutable {
                crate::mir::loans::Access::Mutable
            } else {
                crate::mir::loans::Access::Readonly
            });
            self.installations.insert(local, owner);
            let other = no.get_or_insert_with(|| h::Block {
                storage: vec![],
                construction: vec![],
                statements: vec![],
                result: Type::Unit,
                diverges: false,
                span: *span,
            });
            for (arm, block) in [&mut *yes, other].into_iter().enumerate() {
                if block.diverges {
                    continue;
                }
                let place = h::Expr {
                    kind: inputs[arm].map_or(K::Local(owner), K::View),
                    ty: original.ty.clone(),
                    span: *span,
                };
                self.storage_sources
                    .entry(local)
                    .or_default()
                    .push(place.clone());
                block.statements.push(h::Statement::Evaluate(h::Expr {
                    kind: K::Borrow {
                        local,
                        place: Box::new(place),
                    },
                    ty: Type::Unit,
                    span: *span,
                }));
            }
        }
        Ok(())
    }
}
