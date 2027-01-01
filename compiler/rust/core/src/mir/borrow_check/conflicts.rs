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
                if !mutable && !writable_field(function, place, &resolved, bindings, &origins) {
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
                        && sequential(
                            function,
                            id,
                            *loan,
                            sites[*loan],
                            bindings,
                            &origins[*loan],
                            &resolved,
                            false,
                        )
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
                Operation::CapturePlace(source)
                    if function.locals[source.local].view == Some(Access::Readonly) =>
                {
                    let target = resolve(source, bindings, &origins);
                    if !writable_field(function, source, &target, bindings, &origins) {
                        errors.push(Error {
                            loan: None,
                            block: id,
                            message: "field refers to a readonly object",
                        });
                    }
                }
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
            if let Operation::Call(_, args)
            | Operation::CallStorage {
                arguments: args, ..
            }
            | Operation::CallView {
                arguments: args, ..
            } = operation
            {
                if let Some(loan) = stored_argument_overlap(function, args, bindings, &origins) {
                    errors.push(Error {
                        loan: Some(loan),
                        block: id,
                        message: "a mutable argument also occurs in another argument's fields",
                    });
                }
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
                            && sequential(
                                function,
                                id,
                                *loan,
                                sites[*loan],
                                bindings,
                                &origins[*loan],
                                &resolved,
                                true,
                            )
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
    site: Option<BlockId>,
    bindings: &Bindings,
    origin: &Origin,
    access: &Origin,
    replacement: bool,
) -> bool {
    // A branch or a returned parameter can select more than one place.
    // Prove the operation for every possible collision. This grants no
    // extra access through an argument temporary or a pending move.
    if origin.places.is_empty() || access.places.is_empty() {
        return false;
    }
    for owner in &origin.places {
        for path in &access.places {
            if overlaps(owner, path)
                && !sequential_path(f, id, loan, site, bindings, owner, path, replacement)
            {
                return false;
            }
        }
    }
    true
}

fn sequential_path(
    f: &Function,
    id: BlockId,
    loan: BlockId,
    site: Option<BlockId>,
    bindings: &Bindings,
    owner: &Place,
    path: &Place,
    replacement: bool,
) -> bool {
    let Some(site) = site else {
        return false;
    };
    let Terminator::Evaluate {
        operation: prior,
        destination: alias,
        ..
    } = &f.blocks[site].terminator
    else {
        return false;
    };
    let stored = (loan >= f.blocks.len()
        && matches!(prior, Operation::Call(..) | Operation::CallStorage { .. })
        || matches!(prior, Operation::StoreView(_)))
        && bindings.iter().any(|(slot, ids)| {
            ids.contains(&loan)
                && !slot.projections.is_empty()
                && slot
                    .projections
                    .iter()
                    .all(|p| matches!(p, Projection::Field(_)))
                && matches!(f.locals[slot.local].ty, Type::Class { .. })
                && !f.locals[slot.local].name.starts_with('<')
                && matches!(verify::place_type(f, slot), Some(Type::StoredView(_)))
        });
    let root = &f.locals[owner.local];
    let local = &f.locals[alias.local];
    // A read of a parent can recover its child, but a mutable parent
    // could replace the child. Never extend this proof to dynamic indices.
    let parent_read = !replacement
        && owner.projections.starts_with(&path.projections)
        && matches!(&f.blocks[id].terminator, Terminator::Evaluate {
            operation: Operation::Borrow(_), destination, ..
        } if f.locals[destination.local].view == Some(Access::Readonly));
    if owner.local != path.local
        || (!parent_read && !path.projections.starts_with(&owner.projections))
        || !owner
            .projections
            .iter()
            .all(|p| matches!(p, Projection::Field(_)))
        || !path
            .projections
            .iter()
            .all(|p| matches!(p, Projection::Field(_)))
        || (f.parameters.contains(&owner.local)
            && !(root.view == Some(Access::Mutable)
                && matches!(root.ty, Type::Class { copy: false, .. })))
        || (!f.parameters.contains(&owner.local) && root.view.is_some())
    {
        return false;
    }
    let ty = verify::place_type(f, owner);
    // Class handles stay in the pinned task frame across a direct wait.
    // Frame validation independently verifies the continuation contract.
    if f.async_effect && !matches!(ty, Some(Type::Class { copy: false, .. })) {
        return false;
    }
    if stored {
        if !matches!(ty, Some(Type::Class { copy: false, .. })) {
            return false;
        }
    } else if !matches!(prior, Operation::Borrow(_))
        || !alias.projections.is_empty()
        || local.name.is_empty()
        || local.name.starts_with('<')
        || local.view.is_none()
        || !matches!(
            local.ty,
            Type::Class { copy: false, .. } | Type::Record { copy: false, .. }
        )
        || ty.as_ref() != Some(&local.ty)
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
        // Comparing two handles observes identity without retaining either.
        (false, Operation::Identity(..)) => {
            if !matches!(
                verify::place_type(f, path),
                Some(Type::Class { copy: false, .. })
            ) {
                return false;
            }
        }
        (false, Operation::Borrow(_)) => {
            let name = f.locals[destination.local].name.as_str();
            if !matches!(
                verify::place_type(f, path),
                Some(Type::Class { copy: false, .. } | Type::Record { copy: false, .. })
            ) || name.is_empty()
                || (name.starts_with('<') && !matches!(name, "<pattern view>" | "<temporary>"))
            {
                return false;
            }
        }
        (true, Operation::Use(_) | Operation::Binary(..)) | (false, Operation::Copy(_)) => {
            if path.projections.len() <= owner.projections.len()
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
        if matches!(operation, Operation::CallIndirect(..)) {
            return false;
        }
        stored
            || matches!(
                operation,
                Operation::Borrow(_) | Operation::Copy(_) | Operation::CapturePlace(_)
            )
            || !dataflow::uses(&block.terminator).contains(&alias.local)
    })
}

/// Reborrowing an entire holder does not explicitly load its fields. Follow
/// component loans at the call itself, independent of argument order.
fn stored_argument_overlap(
    f: &Function,
    args: &[Operand],
    bindings: &Bindings,
    origins: &[Origin],
) -> Option<BlockId> {
    if args.len() < 2 || !bindings.keys().any(|slot| !slot.projections.is_empty()) {
        return None;
    }
    for (i, arg) in args.iter().enumerate() {
        let Operand::Address(place) = arg else {
            continue;
        };
        if f.locals[place.local].view != Some(Access::Mutable) {
            continue;
        }
        let exclusive = resolve(place, bindings, origins);
        for (j, other) in args.iter().enumerate() {
            if i == j {
                continue;
            }
            let holder = match other {
                Operand::Address(p) => p.clone(),
                Operand::Local(id) => Place::local(*id),
                _ => continue,
            };
            let mut work = resolve(&holder, bindings, origins).places;
            let mut seen = BTreeSet::new();
            while let Some(path) = work.pop_first() {
                for (field, loans) in bindings {
                    if field.projections.len() <= path.projections.len()
                        || !compatible_prefix(&path, field)
                    {
                        continue;
                    }
                    for &loan in loans {
                        if !seen.insert(loan) {
                            continue;
                        }
                        for target in &origins[loan].places {
                            if exclusive.places.iter().any(|p| overlaps(p, target)) {
                                return Some(loan);
                            }
                            work.insert(target.clone());
                        }
                    }
                }
            }
        }
    }
    None
}

/// A loaded class descriptor can be used for a write only when it leads
/// back to a single writable local. Named readonly aliases and returned
/// readonly views cannot be used to acquire write permission.
fn writable_field(
    f: &Function,
    place: &Place,
    target: &Origin,
    bindings: &Bindings,
    origins: &[Origin],
) -> bool {
    let source = &f.locals[place.local];
    if source.view != Some(Access::Readonly)
        || source.name != "<temporary>"
        || !matches!(source.ty, Type::Class { copy: false, .. })
        || target.places.len() != 1
    {
        return false;
    }
    let owner = target.places.first().unwrap();
    if !f.locals[owner.local].mutable
        || f.locals[owner.local].view.is_some()
        || f.parameters.contains(&owner.local)
        || !owner
            .projections
            .iter()
            .all(|p| matches!(p, Projection::Field(_)))
    {
        return false;
    }
    let Some(loans) = bindings.get(&Place::local(place.local)) else {
        return false;
    };
    loans.len()==1 && loans.iter().all(|loan| {
        (*loan >= f.blocks.len() || matches!(f.blocks[*loan].terminator, Terminator::Evaluate{operation:Operation::StoreView(_),..}))
        && origins[*loan].parents.iter().all(|parent| {
            matches!(f.blocks.get(*parent).map(|b| &b.terminator),
                Some(Terminator::Evaluate{operation:Operation::Borrow(_),destination,..})
                if f.locals[destination.local].name=="<temporary>" || f.locals[destination.local].view==Some(Access::Mutable))
        })
    })
}
