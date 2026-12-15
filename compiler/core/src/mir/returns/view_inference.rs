use super::*;

pub fn infer(program: &Program) -> Result<Vec<Option<Contract>>, Error> {
    let mut summaries = vec![Fact::default(); program.functions.len()];
    // One synchronous round per dependency distance, as before. Only callers
    // of changed summaries can observe different inputs in the next round.
    let mut callers = vec![Vec::new(); summaries.len()];
    for (id, f) in program.functions.iter().enumerate() {
        for block in &f.blocks {
            let Terminator::Evaluate { operation, .. } = &block.terminator else {
                continue;
            };
            match operation {
                Operation::CallIndirect(_, _, contract) => {
                    for &target in &contract.targets {
                        callers[target].push(id);
                    }
                }
                _ => {
                    if let Some(target) = suspension::callee(operation) {
                        callers[target].push(id);
                    }
                }
            }
        }
    }
    let mut dirty = vec![true; summaries.len()];
    for _ in 0..512 {
        let mut changes = Vec::new();
        for (id, f) in program.functions.iter().enumerate() {
            if std::mem::take(&mut dirty[id]) {
                let fact = analyze(f, &summaries);
                if fact != summaries[id] {
                    changes.push((id, fact));
                }
            }
        }
        if changes.is_empty() {
            return summaries
                .into_iter()
                .enumerate()
                .map(|(id, fact)| {
                    let f = &program.functions[id];
                    if fact.origins.is_empty() {
                        return Ok(None);
                    }
                    if fact.owned {
                        return Err(Error {
                            origin: None,
                            function: id,
                            message:
                                "one entry cannot return both an owned value and a borrowed value",
                        });
                    }
                    let mut origins = BTreeSet::new();
                    for place in fact.origins {
                        let parameter = place.local;
                        let Some(_) = f.parameters.get(parameter).filter(|p| {
                            f.locals[**p].view.is_some()
                                || place.projections.contains(&Projection::Dereference)
                        }) else {
                            let local = f
                                .parameters
                                .get(parameter)
                                .copied()
                                .unwrap_or_else(|| parameter - f.parameters.len());
                            return Err(Error {
                                origin: f.locals.get(local).map(|l| l.span),
                                function: id,
                                message:
                                    "returned borrow depends on an owner destroyed by this function",
                            });
                        };
                        origins.insert(Origin {
                            parameter,
                            path: place.projections,
                        });
                    }
                    Ok(Some(Contract {
                        access: if fact.readonly {
                            loans::Access::Readonly
                        } else {
                            loans::Access::Mutable
                        },
                        origins,
                    }))
                })
                .collect();
        }
        for (id, fact) in changes {
            summaries[id] = fact;
            for &caller in &callers[id] {
                dirty[caller] = true;
            }
        }
    }
    Err(Error {
        origin: None,
        function: 0,
        message: "recursive result provenance exceeds the supported analysis limit",
    })
}

// A successful return often just copies a scalar or returns a constant.
// Trace only unique successful predecessors. Stop at joins, entry parameters,
// indirect reads and calls with origins, where full propagation is required.
fn direct_result(f: &Function, flow: &reachability::Flow, summaries: &[Fact]) -> Option<Fact> {
    #[derive(Clone, Copy)]
    enum Predecessor {
        Unseen,
        Unique(BlockId),
        Multiple,
    }
    let mut pred = vec![Predecessor::Unseen; f.blocks.len()];
    let mut seen = vec![false; f.blocks.len()];
    let mut pending = vec![f.entry];
    let mut returns = Vec::new();
    while let Some(id) = pending.pop() {
        if std::mem::replace(&mut seen[id], true) {
            continue;
        }
        let term = &f.blocks[id].terminator;
        if let Terminator::Return(value) = term {
            returns.push((id, value));
        }
        for &next in &flow.successors[id] {
            if matches!(term,Terminator::Evaluate{next:success,..} if *success!=next) {
                continue;
            }
            if next != f.entry {
                pred[next] = match pred[next] {
                    Predecessor::Unseen => Predecessor::Unique(id),
                    _ => Predecessor::Multiple,
                };
            }
            pending.push(next);
        }
    }
    let mut result = Fact::default();
    for &(mut id, value) in &returns {
        let mut local = match value {
            Operand::Constant(_) => {
                result.owned = true;
                continue;
            }
            Operand::Local(local) => *local,
            Operand::Address(_) => return None,
        };
        loop {
            let Predecessor::Unique(previous) = pred[id] else {
                return None;
            };
            id = previous;
            let block = &f.blocks[id];
            let Terminator::Evaluate {
                operation,
                destination,
                ..
            } = &block.terminator
            else {
                continue;
            };
            if destination.local != local || !destination.projections.is_empty() {
                continue;
            }
            match operation {
                Operation::Use(Operand::Local(source)) => local = *source,
                Operation::Use(Operand::Constant(_))
                | Operation::Copy(_)
                | Operation::Binary(..)
                | Operation::Unary(..)
                | Operation::Cast(..)
                | Operation::Aggregate(_)
                | Operation::Enum(..) => {
                    result.owned = true;
                    break;
                }
                // A direct call with an empty origin set cannot depend on
                // argument bindings in this round. Bottom stays bottom until
                // its callee changes and dirties this caller again.
                Operation::Call(target, _) if summaries[*target].origins.is_empty() => {
                    result.owned |= summaries[*target].owned;
                    result.readonly |= summaries[*target].readonly;
                    break;
                }
                _ => return None,
            }
        }
    }
    Some(result)
}

pub(super) fn analyze(f: &Function, summaries: &[Fact]) -> Fact {
    let provenance = std::cell::OnceCell::new();
    let flow = reachability::analyze(f);
    if let Some(result) = direct_result(f, &flow, summaries) {
        return result;
    }
    let mut initial = BTreeMap::new();
    for p in &f.parameters {
        if f.locals[*p].view.is_none() {
            initial.insert(*p, Fact::owned());
        }
    }
    let mut incoming = vec![None::<BTreeMap<usize, Fact>>; f.blocks.len()];
    incoming[f.entry] = Some(initial);
    let mut queue = VecDeque::from([f.entry]);
    let mut result = Fact::default();
    while let Some(id) = queue.pop_front() {
        let mut state = incoming[id].as_ref().unwrap().clone();
        let borrowed = |p: &Place, readonly: bool| {
            let mut fact = Fact {
                readonly,
                ..Fact::default()
            };
            for origin in provenance
                .get_or_init(|| borrow_check::provenance(f))
                .places(id, p)
            {
                // An unresolved call result can still occupy a value temporary
                // in the first checker pass. Follow its inferred value origins.
                if let Some(value) = state
                    .get(&origin.local)
                    .filter(|v| !v.owned && !v.origins.is_empty())
                {
                    fact.merge(&value.clone().project(&origin.projections));
                } else {
                    fact.origins.insert(origin);
                }
            }
            fact.normalize();
            fact
        };
        let read = |p: &Place| {
            if p.projections.first() == Some(&Projection::Dereference) {
                borrowed(p, f.locals[p.local].view == Some(loans::Access::Readonly))
            } else {
                state
                    .get(&p.local)
                    .cloned()
                    .unwrap_or_default()
                    .project(&p.projections)
            }
        };
        let operand = |v: &Operand| match v {
            Operand::Local(l) => read(&Place::local(*l)),
            Operand::Constant(_) => Fact::owned(),
            Operand::Address(p) => borrowed(
                p,
                f.locals[p.local]
                    .view
                    .map_or(!f.locals[p.local].mutable, |a| a == loans::Access::Readonly),
            ),
        };
        match &f.blocks[id].terminator {
            Terminator::Return(value) => result.merge(&operand(value)),
            Terminator::Evaluate {
                operation,
                destination,
                ..
            } if destination.projections.is_empty() => {
                let fact = match operation {
                    Operation::StorageView {
                        arguments,
                        contract,
                    } => {
                        let mut result = operand(&arguments[0]);
                        result.readonly = contract.access == loans::Access::Readonly;
                        result
                    }
                    Operation::Move(p) => read(p),
                    Operation::Use(v) | Operation::CompleteClass(v) => operand(v),
                    Operation::Call(callee, args)
                    | Operation::CallStorage {
                        function: callee,
                        arguments: args,
                        ..
                    }
                    | Operation::CallView {
                        function: callee,
                        arguments: args,
                        ..
                    } => {
                        let summary = &summaries[*callee];
                        let mut value = Fact {
                            owned: summary.owned,
                            readonly: summary.readonly,
                            origins: BTreeSet::new(),
                        };
                        // Summary roots use parameter positions, independent of
                        // the callee's local numbering.
                        for origin in &summary.origins {
                            if let Some(arg) = args.get(origin.local) {
                                if origin.projections.contains(&Projection::Dereference) {
                                    let mut place = match arg {
                                        Operand::Local(p) => Place::local(*p),
                                        Operand::Address(p) => p.clone(),
                                        Operand::Constant(_) => continue,
                                    };
                                    place.projections.extend_from_slice(&origin.projections);
                                    value.merge(&borrowed(&place, true));
                                } else {
                                    value.merge(&operand(arg).project(&origin.projections));
                                }
                            }
                        }
                        value
                    }
                    Operation::CallIndirect(_, args, contract) => {
                        let mut value = Fact::default();
                        if contract.targets.is_empty() {
                            value = Fact::owned();
                        }
                        for callee in &contract.targets {
                            let summary = &summaries[*callee];
                            let mut next = Fact {
                                owned: summary.owned,
                                readonly: summary.readonly,
                                origins: BTreeSet::new(),
                            };
                            for origin in &summary.origins {
                                if let Some(arg) = args.get(origin.local) {
                                    if origin.projections.contains(&Projection::Dereference) {
                                        let mut place = match arg {
                                            Operand::Local(p) => Place::local(*p),
                                            Operand::Address(p) => p.clone(),
                                            Operand::Constant(_) => continue,
                                        };
                                        place.projections.extend_from_slice(&origin.projections);
                                        next.merge(&borrowed(&place, true));
                                    } else {
                                        next.merge(&operand(arg).project(&origin.projections));
                                    }
                                }
                            }
                            value.merge(&next);
                        }
                        value
                    }
                    Operation::Borrow(p) | Operation::CapturePlace(p) => borrowed(
                        p,
                        f.locals[destination.local].view == Some(loans::Access::Readonly),
                    ),
                    _ => Fact::owned(),
                };
                state.insert(destination.local, fact);
            }
            _ => {}
        }
        for next in &flow.successors[id] {
            let next = *next;
            // A failed operation does not establish a result value. The result
            // analysis follows successful paths; provenance separately models panic.
            if matches!(&f.blocks[id].terminator, Terminator::Evaluate {next: success, ..} if *success != next)
            {
                continue;
            }
            let Some(joined) = &mut incoming[next] else {
                incoming[next] = Some(state.clone());
                queue.push_back(next);
                continue;
            };
            let mut changed = false;
            for (local, fact) in &state {
                match joined.entry(*local) {
                    std::collections::btree_map::Entry::Vacant(slot) => {
                        slot.insert(fact.clone());
                        changed = true;
                    }
                    std::collections::btree_map::Entry::Occupied(mut slot)
                        if slot.get() != fact =>
                    {
                        let old = slot.get().clone();
                        slot.get_mut().merge(fact);
                        changed |= *slot.get() != old;
                    }
                    _ => {}
                }
            }
            if changed {
                queue.push_back(next);
            }
        }
    }
    // Normalize externally observable roots to parameter positions for calls;
    // local roots remain distinguishable beyond the parameter position range.
    result.origins = result
        .origins
        .into_iter()
        .map(|mut p| {
            if let Some(index) = p
                .projections
                .iter()
                .position(|p| matches!(p, Projection::Index(_)))
            {
                p.projections.truncate(index);
            }
            p.local = f
                .parameters
                .iter()
                .position(|id| *id == p.local)
                .unwrap_or(f.parameters.len() + p.local);
            p
        })
        .collect();
    result
}
