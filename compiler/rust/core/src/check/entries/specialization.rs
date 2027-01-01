use super::*;

impl Checker<'_> {
    pub(in super::super) fn class_parameter(&self, id: usize) -> bool {
        matches!(self.storage_sources.get(&id).map(Vec::as_slice),
          Some([h::Expr{kind:h::ExprKind::View(p),..}]) if self.storage_parameters.contains(p))
    }

    // Preserve the owned handoff for an unobserved forwarded input when
    // another task operation comes first. Live observers still require
    // a linked entry and MIR proves its wait on every normal path.
    fn forwarded_wait(&self) -> bool {
        let Some((block, index)) = self.continuations.last() else {
            return false;
        };
        let binding = &block.statements[*index];
        let a::StatementKind::Binding { pattern, .. } = &binding.kind else {
            return false;
        };
        let a::PatternKind::Binding { name, .. } = &pattern.kind else {
            return false;
        };
        self.value_uses
            .forwarded_wait(name, binding.span, block.span.end)
    }

    pub(in super::super) fn call_entry_modes(
        &mut self,
        signature: Signature,
        source: &[a::Expr],
        mut arguments: Vec<h::Expr>,
        span: Span,
        forced: Option<&[Option<Access>]>,
    ) -> Result<h::Expr> {
        for (argument, ty) in arguments.iter().zip(&signature.parameters) {
            if !self.class_subtype(ty, &argument.ty) {
                same(ty, &argument.ty, argument.span)?;
            }
        }
        let declaration = self.mono.borrow().bodies.get(&signature.id).cloned();
        for (index, argument) in arguments.iter_mut().enumerate() {
            if signature.modes[index] == Some(Access::Mutable) {
                if let Some(write) = self.indexed_write(&source[index])? {
                    *argument = self.expr(&write, Some(&signature.parameters[index]), true)?;
                }
            }
            if self.class_subtype(&signature.parameters[index], &argument.ty)
                && (!views::place(argument)
                    || declaration
                        .as_ref()
                        .is_some_and(|d| self.consuming_parameter(d, index)))
            {
                *argument = self.expr(&source[index], Some(&signature.parameters[index]), true)?;
            }
        }
        let parameters = arguments.iter().map(|a| a.ty.clone()).collect::<Vec<_>>();
        if declaration.as_ref().is_some_and(|d| d.unsafe_) && self.unsafe_depth == 0 {
            return Err(error(
                span,
                "E0500",
                "calling an unsafe function requires an explicit unsafe block",
            ));
        }
        // Preserve the ordinary class entry for linked owners. The MIR
        // suspension proof must bound its use by a join or cancellation.
        let spawning = self.spawn_site == Some(span)
            && !arguments.iter().any(|arg| {
                if !matches!(arg.ty, Type::Class { copy: false, .. }) {
                    return false;
                }
                match arg.kind {
                    h::ExprKind::Local(id) => {
                        arg.ty.contains_views()
                            || self.observed_owner(id, span)
                            || self
                                .value_uses
                                .get(&self.locals[id].name)
                                .is_some_and(|uses| {
                                    uses.iter()
                                        .any(|s| s.source == span.source && s.start >= span.end)
                                })
                    }
                    h::ExprKind::View(id) => {
                        !self.class_parameter(id)
                            || arg.ty.contains_views()
                            || self.forwarded_wait()
                            || self.observed_owner(id, span)
                            || self
                                .value_uses
                                .get(&self.locals[id].name)
                                .is_some_and(|uses| {
                                    uses.iter()
                                        .any(|s| s.source == span.source && s.start >= span.end)
                                })
                    }
                    h::ExprKind::Field(..) | h::ExprKind::StoredView(_) => {
                        Self::task_root(arg).is_some()
                    }
                    _ => false,
                }
            });
        let mut modes = if spawning {
            vec![None; signature.parameters.len()]
        } else {
            forced.map_or_else(|| signature.modes.clone(), |m| m.to_vec())
        };
        let mut prelude = Vec::new();
        let mut storage = Vec::new();
        if let Some(declaration) = &declaration {
            for (index, argument) in arguments.iter_mut().enumerate() {
                if !argument.ty.copyable()
                    && (spawning || self.consuming_parameter(declaration, index))
                {
                    // Recheck the body with a retained class input. Its normal
                    // storage and result contracts must still converge, and
                    // every nested sink must support that representation.
                    if !spawning
                        && forced.is_none()
                        && !declaration.unsafe_
                        && self.parameter_demand(declaration, index) == consume::Demand::Field
                        && (consume::base_name(&declaration.name).ends_with(".$init")
                            || matches!(signature.result, Type::Class { .. }))
                        && matches!(&argument.ty, Type::Class { name, copy: false, .. } if !name.starts_with('$'))
                        && views::place(argument)
                        && self.retained_name(&source[index], argument)
                    {
                        modes[index] = Some(Access::Readonly);
                    } else if views::view_root(argument) {
                        // Keep inference running: the caller parameter may itself
                        // become consuming in the next whole-program pass.
                        self.mono.borrow_mut().ownership_errors.push(error(
                            argument.span,
                            "NMM_NO_OWNER_TOKEN",
                            "a consuming parameter requires an owner; a borrowed path cannot transfer ownership",
                        ).with_note(declaration.parameters[index].span, "this parameter consumes ownership"));
                    } else {
                        modes[index] = None;
                        continue;
                    }
                }
                if modes[index].is_some() {
                    let access = if declaration.parameters[index].mutable {
                        Access::Mutable
                    } else {
                        Access::Readonly
                    };
                    modes[index] = Some(access);
                    self.borrow_argument(argument, access, &mut prelude, &mut storage)?;
                }
            }
        }
        // Linked synchronous jobs need a resumable entry without changing
        // the ABI of an ordinary direct call to the same declaration.
        let linked_job = self.spawn_site == Some(span)
            && !spawning
            && modes.iter().any(Option::is_some)
            && declaration.as_ref().is_some_and(|d| !d.async_effect);
        let selected =
            if linked_job || modes != signature.modes || parameters != signature.parameters {
                let key = format!("{}:{modes:?}:{parameters:?}:{linked_job}", signature.id);
                let mut mono = self.mono.borrow_mut();
                if let Some(entry) = mono.entries.get(&key) {
                    entry.clone()
                } else {
                    if mono.entry_counts.get(&signature.id).copied().unwrap_or(0) >= 256 {
                        return Err(error(span, "E0372", "entry specialization limit exceeded"));
                    }
                    let mut declaration = declaration.unwrap();
                    let id = mono.next_id;
                    mono.next_id += 1;
                    if linked_job {
                        std::rc::Rc::make_mut(&mut declaration).async_effect = true;
                    }
                    std::rc::Rc::make_mut(&mut declaration).name =
                        format!("{}$entry{id}", declaration.name);
                    let entry = Signature {
                        id,
                        modes,
                        parameters,
                        result: signature.result.clone(),
                    };
                    *mono.entry_counts.entry(signature.id).or_default() += 1;
                    mono.entries.insert(key, entry.clone());
                    mono.bodies.insert(id, declaration.clone());
                    mono.pending.push((entry.clone(), declaration));
                    entry
                }
            } else {
                signature
            };
        let info = {
            let mut mono = self.mono.borrow_mut();
            let known = mono
                .bodies
                .get(&selected.id)
                .and_then(|d| mono.result_contracts.get(&result_key(d, &selected)))
                .cloned();
            if known.as_ref().is_none_or(|info| !info.complete)
                && (!selected.result.copyable()
                    || selected.parameters.iter().any(|p| !p.copyable()))
            {
                mono.pending_results.insert(selected.id);
            }
            known
        };
        if let Some(info) = &info {
            for (index, required) in info.parameters.iter().enumerate() {
                if let Some(access) = info.modes[index] {
                    if self.result.contains_views() {
                        let place = match &arguments[index].kind {
                            h::ExprKind::ArgumentView { place, .. } => &**place,
                            _ => &arguments[index],
                        };
                        self.request_parameter_view(place);
                    }
                    if !matches!(arguments[index].kind, h::ExprKind::ArgumentView { .. }) {
                        if !views::place(&arguments[index]) {
                            return Err(error(
                                arguments[index].span,
                                "E0396",
                                "borrowed result requires an argument with an existing owner",
                            ));
                        }
                        let place = arguments[index].clone();
                        if access == Access::Mutable {
                            self.mutable_place(&place)?;
                        }
                        arguments[index] = h::Expr {
                            ty: place.ty.clone(),
                            span: place.span,
                            kind: h::ExprKind::ArgumentView {
                                place: Box::new(place),
                                access,
                            },
                        };
                    }
                }
                if arguments[index].ty == *required {
                    continue;
                }
                let (place, access) = match &arguments[index].kind {
                    h::ExprKind::ArgumentView { place, access } => {
                        ((**place).clone(), Some(*access))
                    }
                    _ => (arguments[index].clone(), None),
                };
                // Function-value probes have no runtime storage. Refine their
                // synthetic arguments to the entry's physical ABI instead of
                // treating them as incompatible caller-owned allocations.
                if let h::ExprKind::Local(id) | h::ExprKind::View(id) = place.kind {
                    if self.callable_parameters.contains(&id) {
                        self.locals[id].ty = required.clone();
                        arguments[index].ty = required.clone();
                        if let h::ExprKind::ArgumentView { place, .. } = &mut arguments[index].kind
                        {
                            place.ty = required.clone();
                        }
                        continue;
                    }
                }
                if !self.request_storage_mode(&place, required)? {
                    let value = self.expr(&source[index], Some(required), true)?;
                    self.same_storage_mode(required, &value.ty, value.span)?;
                    arguments[index] = if let Some(access) = access {
                        h::Expr {
                            ty: value.ty.clone(),
                            span: value.span,
                            kind: h::ExprKind::ArgumentView {
                                place: Box::new(value),
                                access,
                            },
                        }
                    } else {
                        value
                    };
                }
            }
        }
        let result = info
            .as_ref()
            .map_or_else(|| selected.result.clone(), |info| info.ty.clone());
        let call = h::Expr {
            kind: if let Some(contract) = info.as_ref().and_then(|info| info.view.clone()) {
                h::ExprKind::BorrowedCall {
                    function: selected.id,
                    arguments,
                    contract,
                }
            } else if let Some(info) = info.filter(|info| !info.storage.is_empty()) {
                h::ExprKind::StorageCall {
                    function: selected.id,
                    arguments,
                    contract: info.storage,
                }
            } else {
                h::ExprKind::Call(selected.id, arguments)
            },
            ty: result,
            span,
        };
        if prelude.is_empty() {
            Ok(call)
        } else {
            prelude.push(h::Statement::Evaluate(call.clone()));
            Ok(h::Expr {
                kind: h::ExprKind::Block(h::Block {
                    construction: vec![],
                    storage,
                    statements: prelude,
                    result: call.ty.clone(),
                    diverges: false,
                    span,
                }),
                ty: call.ty,
                span,
            })
        }
    }
}
