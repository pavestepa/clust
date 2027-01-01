//! Each live handle protects its own set of places. A second spawn is an
//! access at publication. Waiting on it never releases the first handle.
use super::*;
use std::collections::{BTreeMap, BTreeSet};

type Paths = BTreeSet<Place>;

// Follow whole-parameter reborrows. Every other use must go through a
// named field to narrow the contract. A call receiving the entire object,
// an unknown projection or an opaque entry keeps the whole-object contract.
fn fields(f: &Function, param: usize) -> Option<BTreeSet<usize>> {
    let mut aliases = BTreeSet::from([param]);
    loop {
        let n = aliases.len();
        for block in &f.blocks {
            if let Terminator::Evaluate {
                operation: Operation::Borrow(p) | Operation::CapturePlace(p),
                destination,
                ..
            } = &block.terminator
            {
                if aliases.contains(&p.local)
                    && p.projections == [Projection::Dereference]
                    && destination.projections.is_empty()
                {
                    aliases.insert(destination.local);
                }
            }
        }
        if n == aliases.len() {
            break;
        }
    }
    let mut found = BTreeSet::new();
    let mut record = |p: &Place| {
        if aliases.contains(&p.local) {
            let [Projection::Dereference, Projection::Field(i), ..] = p.projections.as_slice()
            else {
                return None;
            };
            found.insert(*i);
        }
        Some(())
    };
    for block in &f.blocks {
        let term = &block.terminator;
        match term {
            Terminator::Evaluate {
                operation,
                destination,
                ..
            } => {
                if !destination.projections.is_empty() {
                    record(destination)?;
                }
                match operation {
                    Operation::Borrow(p) | Operation::CapturePlace(p)
                        if p.projections == [Projection::Dereference]
                            && destination.projections.is_empty() => {}
                    Operation::Borrow(p)
                    | Operation::CapturePlace(p)
                    | Operation::Move(p)
                    | Operation::Copy(p)
                    | Operation::StoreView(p)
                    | Operation::LoadView(p)
                    | Operation::TagPlace(p) => record(p)?,
                    Operation::Identity(a, b) => {
                        record(a)?;
                        record(b)?;
                    }
                    // Direct arguments have already been staged. Passing a
                    // root to any other operation may expose all its fields.
                    _ => {
                        let mut inputs = dataflow::Locals::new();
                        dataflow::operation_uses(operation, &mut inputs);
                        if !inputs.is_disjoint(&aliases) {
                            return None;
                        }
                    }
                }
            }
            Terminator::CheckPlace { place, .. } => record(place)?,
            _ if !dataflow::uses(term).is_disjoint(&aliases) => return None,
            _ => {}
        }
    }
    (!found.is_empty()).then_some(found)
}

struct Held {
    paths: Paths,
    writable: bool,
}

struct Analysis<'a> {
    parent: &'a Function,
    flow: borrow_check::Provenance,
    children: BTreeMap<usize, Held>,
}

impl Analysis<'_> {
    // Resolve staging addresses at their actual use. Include every target
    // of stored descriptors below the selected paths, including alternatives.
    fn paths(&self, pc: usize, p: &Place, fields: Option<&BTreeSet<usize>>) -> Paths {
        let mut work = Vec::new();
        for root in self.flow.places(pc, p) {
            if let Some(fields) = fields {
                for &field in fields {
                    let mut path = root.clone();
                    path.projections.push(Projection::Field(field));
                    work.push(path);
                }
            } else {
                work.push(root);
            }
        }
        let mut result = Paths::new();
        while let Some(path) = work.pop() {
            if !result.insert(path.clone()) {
                continue;
            }
            if self.parent.locals[path.local].ty.contains_views()
                || self.parent.locals[path.local].view.is_some()
            {
                for targets in self.flow.components(pc, &path).into_values() {
                    work.extend(targets);
                }
            }
        }
        result
    }

    fn overlap(&self, a: &Place, b: &Place) -> bool {
        let external = |p: &Place| {
            self.parent.parameters.contains(&p.local)
                && (self.parent.locals[p.local].view.is_some()
                    || self.parent.locals[p.local].ty.contains_views())
        };
        if external(a)
            && external(b)
            && (a.local != b.local
                || a.projections.contains(&Projection::Dereference)
                || b.projections.contains(&Projection::Dereference))
        {
            return true;
        }
        loans::overlaps(a, b)
    }

    fn intersects(&self, held: &Held, paths: &Paths) -> bool {
        paths
            .iter()
            .any(|a| held.paths.iter().any(|b| self.overlap(a, b)))
    }

    fn touches(&self, held: &Held, pc: usize, p: &Place) -> bool {
        let local = &self.parent.locals[p.local];
        if local.view.is_none() && !local.ty.contains_views() {
            return held.paths.iter().any(|other| self.overlap(other, p));
        }
        let paths = self.paths(pc, p, None);
        paths.is_empty() || self.intersects(held, &paths)
    }

    fn inputs(&self, child: &Function, site: usize, args: &[Operand]) -> Option<Held> {
        if child.result_view.is_some()
            || child.result.contains_views()
            || args.len() != child.parameters.len()
        {
            return None;
        }
        let mut paths = Paths::new();
        let mut writable = false;
        let mut count = 0;
        for (&param, arg) in child.parameters.iter().zip(args) {
            let local = &child.locals[param];
            if let Some(access) = local.view {
                let Operand::Address(p) = arg else {
                    return None;
                };
                if !matches!(local.ty, Type::Class { copy: false, .. }) || !frame_class(&local.ty) {
                    return None;
                }
                let roots = self.paths(site, p, fields(child, param).as_ref());
                if roots.is_empty() {
                    return None;
                }
                paths.extend(roots);
                count += 1;
                writable |= access == loans::Access::Mutable;
            } else if !scalar(&local.ty) || matches!(arg, Operand::Address(_)) {
                return None;
            }
        }
        if count == 0 || (writable && count != 1) {
            return None;
        }
        Some(Held { paths, writable })
    }

    fn independent(
        &self,
        held: &Held,
        pc: usize,
        handle: usize,
        op: &Operation,
        dst: &Place,
    ) -> bool {
        let f = self.parent;
        if matches!(op, Operation::CallIndirect(..))
            || matches!(op,Operation::Unary(name,_)|Operation::Binary(name,..) if name.starts_with("raw_") || name.starts_with("atomic_"))
            || matches!(f.locals[dst.local].ty, Type::Pointer { .. })
        {
            return false;
        }
        let allowed = |p: &Place, read: bool| {
            p.local != handle
                && !matches!(f.locals[p.local].ty, Type::Pointer { .. })
                && ((read && !held.writable) || !self.touches(held, pc, p))
        };
        match op {
            Operation::Spawn(_, args) => {
                if let Some(other) = self.children.get(&pc) {
                    if (held.writable || other.writable) && self.intersects(held, &other.paths) {
                        return false;
                    }
                }
                args.iter().all(|arg| match arg {
                    Operand::Address(_) => self.children.contains_key(&pc),
                    Operand::Local(i) => allowed(&Place::local(*i), false),
                    Operand::Constant(_) => true,
                })
            }
            // Forming a root address does not access the payload. Every
            // operation using that address is checked at its own program point.
            Operation::Borrow(p) | Operation::CapturePlace(p)
                if p.projections.is_empty() || p.projections == [Projection::Dereference] =>
            {
                p.local != handle
            }
            Operation::Borrow(p) | Operation::LoadView(p) => {
                allowed(p, f.locals[dst.local].view == Some(loans::Access::Readonly))
            }
            Operation::Copy(p) | Operation::TagPlace(p) => allowed(p, true),
            Operation::Identity(a, b) => allowed(a, true) && allowed(b, true),
            Operation::Move(p) | Operation::StoreView(p) | Operation::CapturePlace(p) => {
                allowed(p, false)
            }
            Operation::Call(_, args)
            | Operation::CallView {
                arguments: args, ..
            }
            | Operation::CallStorage {
                arguments: args, ..
            } => args.iter().all(|arg| match arg {
                Operand::Address(p) => {
                    allowed(p, f.locals[p.local].view == Some(loans::Access::Readonly))
                }
                Operand::Local(i) => allowed(&Place::local(*i), false),
                Operand::Constant(_) => true,
            }),
            _ => {
                let mut inputs = dataflow::Locals::new();
                dataflow::operation_uses(op, &mut inputs);
                inputs.into_iter().all(|i| allowed(&Place::local(i), false))
            }
        }
    }

    fn verify(&self, program: &Program, site: usize, held: &Held) -> bool {
        let parent = self.parent;
        let Terminator::Evaluate {
            destination, next, ..
        } = &parent.blocks[site].terminator
        else {
            return false;
        };
        let mut seen = vec![None; parent.blocks.len()];
        let mut work = vec![(*next, destination.local)];
        let mut waited = false;
        while let Some((pc, mut handle)) = work.pop() {
            if let Some(prior) = seen[pc] {
                if prior != handle {
                    return false;
                }
                continue;
            }
            seen[pc] = Some(handle);
            let touches = |p: &Place| self.touches(held, pc, p);
            let next = match &parent.blocks[pc].terminator {
                Terminator::Goto(next) => next,
                Terminator::Branch { condition, yes, no } => {
                    match condition {
                        Operand::Constant(_) => {}
                        Operand::Local(i)
                            if *i != handle && (!held.writable || !touches(&Place::local(*i))) => {}
                        _ => return false,
                    }
                    work.push((*no, handle));
                    yes
                }
                Terminator::EndStorage { locals, next } => {
                    if locals.iter().any(|&i| {
                        i == handle
                            || (parent.locals[i].view.is_none() && touches(&Place::local(i)))
                    }) {
                        return false;
                    }
                    next
                }
                Terminator::CheckPlace { place, next, .. } => {
                    if place.local == handle || touches(place) {
                        return false;
                    }
                    next
                }
                Terminator::Evaluate {
                    destination,
                    operation,
                    next,
                    ..
                } => {
                    let dest = destination.local;
                    if dest == handle || touches(destination) {
                        return false;
                    }
                    // Only the bundled wait functions have a contract to drain
                    // every task argument before returning to the borrower.
                    if let Operation::Call(target, args) = operation {
                        if program.functions[*target]
                            .name
                            .starts_with("$core_task_wait_")
                            && args
                                .iter()
                                .any(|a| matches!(a, Operand::Local(i) if *i == handle))
                        {
                            waited = true;
                            continue;
                        }
                    }
                    // A readiness query only observes this handle. Keep the
                    // linked loan active until the actual join or cancellation.
                    if matches!(operation, Operation::Unary("task_ready", Operand::Address(p))
                        if p.local == handle && p.projections.is_empty())
                    {
                        work.push((*next, handle));
                        continue;
                    }
                    if let Operation::Unary("task_join" | "task_cancel", Operand::Local(i)) =
                        operation
                    {
                        if *i == handle {
                            if !destination.projections.is_empty() {
                                return false;
                            }
                            waited = true;
                            continue;
                        }
                    }
                    let transfer = matches!(operation,Operation::Use(Operand::Local(i)) if *i==handle)
                        || matches!(operation,Operation::Move(p) if p.local==handle && p.projections.is_empty());
                    if transfer {
                        if !destination.projections.is_empty()
                            || !matches!(parent.locals[dest].ty, Type::Task(_))
                        {
                            return false;
                        }
                        handle = dest;
                    } else if !self.independent(held, pc, handle, operation, destination) {
                        return false;
                    }
                    next
                }
                _ => return false,
            };
            work.push((*next, handle));
        }
        waited
    }
}

// One independent walk per publication avoids the Cartesian product of
// sibling states. A branch that never published a sibling owes no wait.
pub(super) fn violation(program: &Program, parent: &Function) -> Option<usize> {
    let mut facts = None;
    for (pc, block) in parent.blocks.iter().enumerate() {
        let Terminator::Evaluate {
            operation: Operation::Spawn(target, args),
            ..
        } = &block.terminator
        else {
            continue;
        };
        let child = &program.functions[*target];
        if !task_borrows(child) {
            continue;
        }
        let state = facts.get_or_insert_with(|| Analysis {
            parent,
            flow: borrow_check::provenance(parent),
            children: BTreeMap::new(),
        });
        let Some(held) = state.inputs(child, pc, args) else {
            return Some(pc);
        };
        state.children.insert(pc, held);
    }
    let state = facts?;
    state
        .children
        .iter()
        .find_map(|(&pc, held)| (!state.verify(program, pc, held)).then_some(pc))
}
