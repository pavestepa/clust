use super::*;

pub fn check(function: &Function) -> (Vec<Error>, bool) {
    let (errors, pairs, dynamic) = analyze(function);
    (errors, !pairs.is_empty() || !dynamic.is_empty())
}

/// Overlapping array elements accepted on the condition that their indices
/// differ; `disjoint::insert_checks` turns them into runtime checks.
pub fn disjoint_pairs(function: &Function) -> Vec<disjoint::Pair> {
    // disjoint::accept requires an earlier borrow passed by address to a
    // direct call. No other operation can create a runtime index check.
    if !function.blocks.iter().any(|b| {
        matches!(&b.terminator,
        Terminator::Evaluate {operation: Operation::Call(_,args),..}
            if args.iter().any(|arg| matches!(arg,Operand::Address(_))))
    }) {
        return Vec::new();
    }
    analyze(function).1
}

/// Overlaps accepted under the dynamic-index modes of the exclusivity experiment.
pub fn dynamic_overlaps(function: &Function) -> Vec<exclusivity::Dynamic> {
    if !exclusivity::dynamic_indices() {
        return Vec::new();
    }
    analyze(function).2
}

fn analyze(function: &Function) -> (Vec<Error>, Vec<disjoint::Pair>, Vec<exclusivity::Dynamic>) {
    let mut pairs = Vec::new();
    let single_active = exclusivity::single_active();
    let dynamic_indices = exclusivity::dynamic_indices();
    let mut dynamic = Vec::new();
    if function
        .locals
        .iter()
        .all(|local| local.view.is_none() && !local.ty.contains_views())
    {
        return (Vec::new(), pairs, dynamic);
    }
    let count = function.blocks.len();
    let flow = reachability::analyze(function);
    let provenance = provenance_analysis::on_flow(function, &flow);
    let orders =
        (!function.drop_reads.is_empty()).then(|| drop_borrows::orders(function, &provenance));
    let Provenance {
        incoming,
        origins,
        sites,
    } = provenance;
    let parameter_loans = parameter_loans(function);
    let live = dataflow::live_on(function, &flow);
    // Loan IDs also include synthetic loans for returned components.
    // Index their source blocks once instead of rescanning every loan per block.
    let mut cyclic = vec![false; count];
    for (loan, origin) in origins.iter().enumerate() {
        if let Some(site) = sites[loan] {
            cyclic[site] |= origin.parents.contains(&loan);
        }
    }
    let mut errors = Vec::new();
    for (id, block) in function.blocks.iter().enumerate() {
        if cyclic[id] {
            errors.push(Error {
                loan: None,
                block: id,
                message: "cyclic reborrowing across loop iterations is not yet supported",
            });
        }
        let Some(bindings) = &incoming[id] else {
            continue;
        };
        let mut holders = BTreeMap::<BlockId, BTreeSet<LocalId>>::new();
        for local in &live.live_in[id] {
            for loan in bindings
                .iter()
                .filter(|(place, _)| place.local == *local)
                .flat_map(|(_, loans)| loans)
            {
                holders.entry(*loan).or_default().insert(*local);
            }
        }
        loop {
            let old = holders.clone();
            for (loan, readers) in &old {
                for origin in &origins[*loan].places {
                    for (_, loans) in bindings
                        .iter()
                        .filter(|(stored, _)| compatible_prefix(origin, stored))
                    {
                        for loan in loans {
                            holders.entry(*loan).or_default().extend(readers);
                        }
                    }
                }
            }
            if holders == old {
                break;
            }
        }
        let active = holders.keys().copied().collect::<BTreeSet<_>>();
        if let Terminator::EndStorage { locals, .. } = &block.terminator {
            for loan in &active {
                if origins[*loan].places.iter().any(|p| {
                    locals.contains(&p.local)
                        && !orders.as_ref().is_some_and(|orders| {
                            holders[loan].iter().all(|holder| {
                                locals.contains(holder)
                                    && function.drop_reads.contains(holder)
                                    && orders.cleans_before(function, id, *holder, p.local)
                            })
                        })
                        && !(function.parameters.contains(&p.local)
                            && (function.locals[p.local].view.is_some()
                                || p.projections.contains(&Projection::Dereference)))
                }) {
                    errors.push(Error {
                        loan: Some(*loan),
                        block: id,
                        message: "borrow outlives its local target",
                    });
                }
            }
        }
        let mut access = |place: &Place, kind: Access, mutation: bool| {
            let resolved = resolve(place, bindings, &origins);
            if resolved.places.is_empty() {
                errors.push(Error {
                    loan: None,
                    block: id,
                    message: "borrow has no initialized origin",
                });
                return;
            }
            if mutation {
                let mutable = if matches!(place.projections.first(), Some(Projection::Dereference))
                {
                    function.locals[place.local].view == Some(Access::Mutable)
                } else {
                    function.locals[place.local].mutable
                };
                if !mutable {
                    errors.push(Error {
                        loan: None,
                        block: id,
                        message: "mutable access requires a mutable origin",
                    });
                }
            }
            for loan in &active {
                if resolved.ancestors.contains(loan) {
                    continue;
                }
                let capability = if *loan >= count {
                    Some(
                        parameter_loans
                            .get(*loan - count)
                            .map_or(Access::Readonly, |loan| loan.2),
                    )
                } else {
                    let Terminator::Evaluate {
                        destination,
                        operation,
                        ..
                    } = &function.blocks[*loan].terminator
                    else {
                        unreachable!()
                    };
                    // An assignment target is captured before its right side
                    // is evaluated (two-phase); it is not an active reference.
                    if matches!(operation, Operation::CapturePlace(_)) {
                        continue;
                    }
                    if matches!(operation, Operation::StoreView(_)) {
                        Some(Access::Readonly)
                    } else {
                        function.locals[destination.local].view
                    }
                };
                // The single-active-reference rule makes reads exclusive too,
                // except for `Cell<T>` and weak targets.
                let exclusive = kind == Access::Mutable
                    || capability == Some(Access::Mutable)
                    || (single_active && !loan_exempt(function, *loan, count, &parameter_loans));
                if !exclusive {
                    continue;
                }
                let overlapping: Vec<_> = resolved
                    .places
                    .iter()
                    .flat_map(|a| origins[*loan].places.iter().map(move |b| (a, b)))
                    .filter(|(a, b)| overlaps(a, b))
                    .collect();
                if overlapping.is_empty() {
                    continue;
                }
                // Two arguments of one call that differ only by array indices
                // are accepted with a runtime check.
                if !single_active && *loan < count {
                    if let Some(accepted) = disjoint::accept(function, *loan, id, &overlapping) {
                        pairs.extend(accepted);
                        continue;
                    }
                }
                if exclusive && dynamic_indices && *loan < count && !overlapping.is_empty() {
                    let pairs: Vec<_> = overlapping
                        .iter()
                        .map(|(a, b)| exclusivity::index_pair(a, b))
                        .collect();
                    if pairs.iter().all(Option::is_some) {
                        for (left, right) in pairs.into_iter().flatten() {
                            dynamic.push(exclusivity::Dynamic {
                                block: id,
                                loan: *loan,
                                left,
                                right,
                            });
                        }
                        continue;
                    }
                }
                if exclusive && !overlapping.is_empty() {
                    if !single_active
                        && sequential(function, id, *loan, &origins[*loan], &resolved, false)
                    {
                        continue;
                    }
                    if std::env::var_os("CLUST_EXCLUSIVITY_TRACE").is_some() {
                        eprintln!(
                            "exclusivity: {} block {id} {:?} kind={kind:?} loan {loan} {:?} locals {:?}",
                            function.name,
                            function.blocks[id].terminator,
                            function.blocks.get(*loan).map(|b| &b.terminator),
                            function.locals.iter().map(|l| (&l.name, l.view)).collect::<Vec<_>>()
                        );
                    }
                    errors.push(Error {
                        loan: Some(*loan),
                        block: id,
                        message: "access conflicts with a borrow that is used later",
                    });
                    break;
                }
            }
        };
        if let Terminator::Evaluate {
            operation,
            destination,
            ..
        } = &block.terminator
        {
            match operation {
                Operation::Identity(a, b) => {
                    access(a, Access::Readonly, false);
                    access(b, Access::Readonly, false);
                }
                Operation::StoreView(source) => access(source, Access::Readonly, false),
                Operation::LoadView(source) => access(source, Access::Readonly, false),
                Operation::Borrow(source) => access(
                    source,
                    function.locals[destination.local]
                        .view
                        .unwrap_or(Access::Readonly),
                    function.locals[destination.local].view == Some(Access::Mutable),
                ),
                Operation::Copy(source) | Operation::TagPlace(source) => {
                    access(source, Access::Readonly, false)
                }
                Operation::Move(source) => access(source, Access::Mutable, false),
                Operation::Unary("raw_addr", Operand::Address(source)) => {
                    access(source, Access::Readonly, false)
                }
                Operation::Unary("raw_addr_mut", Operand::Address(source)) => {
                    access(source, Access::Mutable, true)
                }
                _ => (),
            }
            if matches!(operation, Operation::Move(Place { projections, .. }) if projections.first() == Some(&Projection::Dereference))
            {
                errors.push(Error {
                    loan: None,
                    block: id,
                    message: "cannot move ownership out of a borrowed value",
                });
            }
            let owns_operand = |operand: &Operand| matches!(operand, Operand::Local(local) if function.locals[*local].view.is_some());
            let transfers_view = match operation {
                Operation::Use(value) | Operation::CompleteClass(value) => owns_operand(value),
                Operation::Aggregate(values)
                | Operation::Enum(_, values)
                | Operation::Call(_, values)
                | Operation::Spawn(_, values)
                | Operation::CallIndirect(_, values, _)
                | Operation::CallStorage {
                    arguments: values, ..
                }
                | Operation::CallView {
                    arguments: values, ..
                } => values.iter().any(owns_operand),
                _ => false,
            };
            if transfers_view {
                errors.push(Error {
                    loan: None,
                    block: id,
                    message: "cannot transfer a borrowed result into owning storage",
                });
            }
            // Root writes initialize/rebind a slot, not necessarily a mutable binding.
            // They still end the previous owner's lifetime and conflict with live loans.
            if !matches!(
                operation,
                Operation::Borrow(_)
                    | Operation::CapturePlace(_)
                    | Operation::CallView { .. }
                    | Operation::LoadView(_)
                    | Operation::StoreView(_)
            ) {
                let resolved = resolve(destination, bindings, &origins);
                for loan in &active {
                    if *loan < count
                        && matches!(
                            &function.blocks[*loan].terminator,
                            Terminator::Evaluate {
                                operation: Operation::CapturePlace(_),
                                ..
                            }
                        )
                    {
                        continue;
                    }
                    if !resolved.ancestors.contains(loan)
                        && resolved
                            .places
                            .iter()
                            .any(|a| origins[*loan].places.iter().any(|b| overlaps(a, b)))
                    {
                        if !single_active
                            && sequential(function, id, *loan, &origins[*loan], &resolved, true)
                        {
                            continue;
                        }
                        errors.push(Error {
                            loan: Some(*loan),
                            block: id,
                            message: "replacement conflicts with a borrow that is used later",
                        });
                        break;
                    }
                }
                if matches!(
                    destination.projections.first(),
                    Some(Projection::Dereference)
                ) && function.locals[destination.local].view != Some(Access::Mutable)
                {
                    errors.push(Error {
                        loan: None,
                        block: id,
                        message: "cannot write through a readonly borrow",
                    });
                }
            }
        }
    }
    (errors, pairs, dynamic)
}

/// Loans of `Cell<T>` and weak targets keep shared reads.
fn loan_exempt(
    function: &Function,
    loan: BlockId,
    count: usize,
    parameter_loans: &[(Place, Place, Access)],
) -> bool {
    let ty = if loan >= count {
        parameter_loans
            .get(loan - count)
            .and_then(|loan| verify::place_type(function, &loan.1))
    } else {
        match &function.blocks[loan].terminator {
            Terminator::Evaluate { destination, .. } => {
                Some(function.locals[destination.local].ty.clone())
            }
            _ => None,
        }
    };
    ty.is_some_and(|ty| exclusivity::exempt(function, &ty))
}

/// Match validation.cl only after the normal loan check finds an overlap.
/// The alias keeps its target alive but does not reserve access between uses.
/// A separate temporary loan protects each call argument for the whole call.
fn sequential(
    f: &Function,
    id: BlockId,
    loan: BlockId,
    origin: &Origin,
    access: &Origin,
    replacement: bool,
) -> bool {
    if f.async_effect
        || loan >= f.blocks.len()
        || origin.places.len() != 1
        || access.places.len() != 1
    {
        return false;
    }
    let Terminator::Evaluate {
        operation: Operation::Borrow(_),
        destination: alias,
        ..
    } = &f.blocks[loan].terminator
    else {
        return false;
    };
    let owner = origin.places.first().unwrap();
    let path = access.places.first().unwrap();
    let root = &f.locals[owner.local];
    let local = &f.locals[alias.local];
    if !alias.projections.is_empty()
        || !owner.projections.is_empty()
        || owner.local != path.local
        || f.parameters.contains(&owner.local)
        || local.name.is_empty()
        || local.name.starts_with('<')
        || local.view.is_none()
        || root.view.is_some()
        || root.ty != local.ty
        || !matches!(
            root.ty,
            Type::Class { copy: false, .. } | Type::Record { copy: false, .. }
        )
    {
        return false;
    }
    let Terminator::Evaluate {
        operation,
        destination,
        ..
    } = &f.blocks[id].terminator
    else {
        return false;
    };
    match (replacement, operation) {
        (false, Operation::Borrow(_)) => {
            let name = f.locals[destination.local].name.as_str();
            if !path.projections.is_empty()
                || name.is_empty()
                || (name.starts_with('<') && !matches!(name, "<pattern view>" | "<temporary>"))
            {
                return false;
            }
        }
        (true, Operation::Use(_) | Operation::Binary(..)) | (false, Operation::Copy(_)) => {
            if !matches!(path.projections.as_slice(), [Projection::Field(_)])
                || !matches!(
                    verify::place_type(f, path),
                    Some(Type::Integer(_) | Type::Bool | Type::Char | Type::F32 | Type::F64)
                )
            {
                return false;
            }
        }
        _ => return false,
    }
    // Require explicit reborrows for calls, including after MIR transforms.
    f.blocks.iter().all(|block| {
        let Terminator::Evaluate { operation, .. } = &block.terminator else {
            return true;
        };
        if suspension::wait(operation) || matches!(operation, Operation::CallIndirect(..)) {
            return false;
        }
        matches!(
            operation,
            Operation::Borrow(_) | Operation::Copy(_) | Operation::CapturePlace(_)
        ) || !dataflow::uses(&block.terminator).contains(&alias.local)
    })
}
