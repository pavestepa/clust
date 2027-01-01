//! Consuming-parameter inference (NMM §11.1, §20.3).
//!
//! A non-Copy ordinary parameter is a borrow unless the body passes the
//! parameter root itself to an owning position: an aggregate or enum payload,
//! a stored assignment, or a consuming parameter of a callee. Field-only
//! uses can also select an entry that retains the caller's object. Aliases
//! of the parameter and `return param` are not consumption.
use super::*;
use crate::mir::loans::Access;

// The strongest requirement wins, including over recursive forwarding paths.
// Only Field can select a separate entry that retains the caller's object.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Default, Debug)]
pub(super) enum Demand {
    #[default]
    Borrow,
    Field,
    Owner,
}

#[derive(Clone, Default, PartialEq, Eq)]
pub(super) struct Facts {
    pub demands: BTreeMap<String, Vec<Demand>>,
    pub stores: BTreeMap<String, Store>,
}

/// A postcondition on normal return. A transparent setter may instead
/// install its input only when the boolean parameter is true. The other
/// arm either keeps the field or installs a second input.
#[derive(Clone, PartialEq, Eq)]
pub(super) struct Store {
    pub receiver: usize,
    pub field: usize,
    pub input: usize,
    pub guard: Option<usize>,
    pub other: Option<usize>,
    transparent: bool,
    pub effects: Vec<Effect>,
}

// In the summary, local indices denote formal parameter positions. Never
// cache caller locals or specialized entry IDs across inference passes.
#[derive(Clone)]
pub(super) struct Effect {
    pub section: usize,
    pub expr: h::Expr,
}

impl PartialEq for Effect {
    fn eq(&self, other: &Self) -> bool {
        // A source statement has a fixed scalar expression and position.
        self.section == other.section && self.expr.span == other.expr.span
    }
}
impl Eq for Effect {}

pub(super) fn map_effect(
    e: &mut h::Expr,
    declared: usize,
    map: &impl Fn(usize, bool) -> Option<h::ExprKind>,
) -> Option<()> {
    use h::ExprKind as K;
    match &mut e.kind {
        K::Local(i) | K::View(i) => e.kind = map(*i, false)?,
        K::Field(base, _) if matches!(e.ty, Type::Bool | Type::Integer(_)) => {
            let (K::Local(i) | K::View(i)) = base.kind else {
                return None;
            };
            base.kind = map(i, true)?;
        }
        K::Value(_) => {}
        K::Unary(_, value) | K::Cast(value) | K::ArgumentView { place: value, .. } => {
            map_effect(value, declared, map)?
        }
        K::Call(id, args)
            if *id < declared && matches!(e.ty, Type::Unit | Type::Bool | Type::Integer(_)) =>
        {
            for arg in args {
                map_effect(arg, declared, map)?;
            }
        }
        K::Binary(_, left, right)
        | K::Assign {
            place: left,
            value: right,
            ..
        } => {
            map_effect(left, declared, map)?;
            map_effect(right, declared, map)?;
        }
        _ => return None,
    }
    Some(())
}

fn store(
    f: &h::Function,
    declaration: &a::Function,
    names: &BTreeMap<usize, usize>,
    mono: &std::cell::RefCell<generics::Monomorphization>,
) -> Option<Store> {
    use h::ExprKind as K;
    if declaration.unsafe_
        || !declaration.generics.is_empty()
        || declaration.name.contains("$g")
        || f.result != Type::Unit
        || base_name(&declaration.name).ends_with(".$init")
    {
        return None;
    }
    let position = |mut value: &h::Expr| {
        while let K::ArgumentView { place, .. } | K::StoreView(place) = &value.kind {
            value = place;
        }
        let (K::Local(id) | K::View(id)) = &value.kind else {
            return None;
        };
        f.parameters
            .iter()
            .position(|p| p == names.get(id).unwrap_or(id))
    };
    let mapping = |args: &[h::Expr]| {
        args.iter()
            .map(|arg| {
                let index = position(arg)?;
                let param = &f.locals[f.parameters[index]];
                Some(StoreParameter {
                    index,
                    receiver: param.view == Some(Access::Mutable)
                        && matches!(param.ty, Type::Class { .. }),
                    input: matches!(param.ty, Type::Class { copy: false, .. }),
                    flag: param.ty == Type::Bool && param.view.is_none(),
                })
            })
            .collect::<Vec<_>>()
    };
    let transparent = !f.async_effect;
    let leaf = |value: &h::Expr| -> Option<Store> {
        if let K::Call(id, args) = &value.kind {
            let m = mono.borrow();
            let name = base_name(&m.bodies.get(id)?.name);
            let store = m.consuming.borrow().stores.get(name)?.clone();
            return store.forwarded(&mapping(args), args.len() == 2 && transparent);
        }
        let K::Assign {
            place,
            operator: "=",
            value,
        } = &value.kind
        else {
            return None;
        };
        let K::Field(base, field) = &place.kind else {
            return None;
        };
        let receiver = position(base)?;
        let input = position(value)?;
        let holder = &f.locals[f.parameters[receiver]];
        (receiver != input
            && holder.view == Some(Access::Mutable)
            && matches!(holder.ty, Type::Class { .. })
            && matches!(
                f.locals[f.parameters[input]].ty,
                Type::Class { copy: false, .. }
            ))
        .then_some(Store {
            receiver,
            field: *field,
            input,
            guard: None,
            other: None,
            effects: vec![],
            transparent,
        })
    };
    let statements = &declaration.body.as_ref()?.statements;
    if transparent
        && f.parameters.len() >= 3
        && statements.iter().any(|s| {
            matches!(
                s.kind,
                a::StatementKind::Expression(a::Expr {
                    kind: a::ExprKind::If { .. },
                    ..
                })
            )
        })
    {
        let body = f
            .body
            .statements
            .get(f.body.statements.len().checked_sub(statements.len())?..)?;
        let split = body.iter().position(|s| {
            matches!(
                s,
                h::Statement::Evaluate(h::Expr {
                    kind: K::If { .. },
                    ..
                })
            )
        })?;
        let h::Statement::Evaluate(h::Expr {
            kind: K::If { condition, yes, no },
            ..
        }) = &body[split]
        else {
            return None;
        };
        let guard = position(condition)?;
        if f.locals[f.parameters[guard]].ty != Type::Bool
            || f.locals[f.parameters[guard]].view.is_some()
        {
            return None;
        }
        let arm = |block: &[h::Statement]| {
            block.iter().enumerate().find_map(|(i, s)| {
                let h::Statement::Evaluate(e) = s else {
                    return None;
                };
                leaf(e).filter(|s| s.guard.is_none()).map(|s| (i, s))
            })
        };
        let (at, mut effect) = arm(&yes.statements)?;
        let other = no.as_ref().map_or(&[][..], |b| b.statements.as_slice());
        let mut skip = other.len();
        if let Some((index, second)) = arm(other) {
            if second.receiver != effect.receiver || second.field != effect.field {
                return None;
            }
            if second.input == effect.input
                && body.len() == 1
                && yes.statements.len() == 1
                && other.len() == 1
            {
                effect.transparent = false;
                return Some(effect);
            }
            if !second.transparent || second.input == effect.input {
                return None;
            }
            effect.other = Some(second.input);
            skip = index;
        }
        if !effect.transparent {
            return None;
        }
        effect.guard = Some(guard);
        for (i, p) in f.parameters.iter().enumerate() {
            if i == effect.receiver || i == guard || i == effect.input || Some(i) == effect.other {
                continue;
            }
            if f.locals[*p].view != Some(Access::Mutable)
                || !matches!(f.locals[*p].ty, Type::Bool | Type::Integer(_))
            {
                return None;
            }
        }
        // Only scalar computations can move with the branch. Reject control
        // flow, additional stores, ownership operations and hidden calls.
        let sections = [
            &body[..split],
            &yes.statements[..at],
            &yes.statements[at + 1..],
            &other[..skip],
            other.get(skip + 1..).unwrap_or_default(),
            &body[split + 1..],
        ];
        for (section, part) in sections.into_iter().enumerate() {
            for s in part {
                let h::Statement::Evaluate(e) = s else {
                    return None;
                };
                let mut expr = e.clone();
                map_effect(&mut expr, mono.borrow().declared_entries, &|id, field| {
                    let index = f
                        .parameters
                        .iter()
                        .position(|p| p == names.get(&id).unwrap_or(&id))?;
                    if field {
                        if index != effect.receiver {
                            return None;
                        }
                    } else if index == effect.receiver
                        || index == guard
                        || index == effect.input
                        || Some(index) == effect.other
                    {
                        return None;
                    }
                    Some(K::Local(index))
                })?;
                effect.effects.push(Effect { section, expr });
            }
        }
        return Some(effect);
    }
    let (_, prefix) = declaration.body.as_ref()?.statements.split_last()?;
    // A direct call with no arguments can suspend or fail, but cannot
    // return early from this function or rebind one of its parameters.
    if !prefix.iter().all(|s| {
        matches!(&s.kind, a::StatementKind::Expression(a::Expr {
        kind:a::ExprKind::Call{callee,arguments,..},..
    }) if arguments.is_empty() && matches!(callee.kind,a::ExprKind::Name(_)))
    }) {
        return None;
    }
    let transparent = prefix.is_empty() && !f.async_effect;
    let h::Statement::Evaluate(expr) = f.body.statements.last()? else {
        return None;
    };
    match &expr.kind {
        K::Call(id, args) => {
            let mut m = mono.borrow_mut();
            let target = base_name(&m.bodies.get(id)?.name).to_owned();
            m.forwarding.push(Forward::Store {
                target,
                caller: base_name(&declaration.name).to_owned(),
                positions: mapping(args),
                transparent: transparent && args.len() == f.parameters.len(),
            });
            None
        }
        _ => leaf(expr).map(|mut effect| {
            effect.transparent &= transparent;
            effect
        }),
    }
}

pub(super) fn base_name(name: &str) -> &str {
    let name = name
        .rsplit_once("$entry")
        .filter(|(_, suffix)| !suffix.is_empty() && suffix.bytes().all(|b| b.is_ascii_digit()))
        .map_or(name, |(base, _)| base);
    name.rsplit_once("$g")
        .filter(|(_, suffix)| !suffix.is_empty() && suffix.bytes().all(|b| b.is_ascii_digit()))
        .map_or(name, |(base, _)| base)
}

fn root(value: &h::Expr, names: &BTreeMap<usize, usize>) -> Option<usize> {
    match &value.kind {
        h::ExprKind::View(id) => Some(names.get(id).copied().unwrap_or(*id)),
        h::ExprKind::ArgumentView { place, .. } | h::ExprKind::Take(place) => root(place, names),
        _ => None,
    }
}

struct Walk<'a> {
    names: &'a BTreeMap<usize, usize>,
    table: &'a BTreeMap<String, Vec<Demand>>,
    bodies: &'a BTreeMap<usize, generics::Body>,
    consumed: BTreeMap<usize, Demand>,
    forwards: Vec<(usize, usize, usize)>,
}

impl Walk<'_> {
    fn sink(&mut self, value: &h::Expr) {
        if let Some(id) = root(value, self.names) {
            self.consumed.insert(id, Demand::Owner);
        }
    }

    fn call(&mut self, callee: usize, arguments: &[h::Expr], first: usize) {
        let Some(body) = self.bodies.get(&callee) else {
            return;
        };
        let flags = self.table.get(base_name(&body.name));
        for (i, argument) in arguments.iter().enumerate() {
            let pos = first + i;
            if let Some(local) = root(argument, self.names) {
                let demand = flags
                    .and_then(|row| row.get(pos))
                    .copied()
                    .unwrap_or_default();
                if demand != Demand::Borrow {
                    let prior = self.consumed.entry(local).or_default();
                    *prior = (*prior).max(demand);
                }
                self.forwards.push((local, callee, pos));
            }
        }
    }

    fn statements(&mut self, statements: &[h::Statement]) {
        for statement in statements {
            match statement {
                h::Statement::Initialize(_, value)
                | h::Statement::Evaluate(value)
                | h::Statement::Return(Some(value)) => self.expr(value),
                _ => {}
            }
        }
    }

    fn expr(&mut self, value: &h::Expr) {
        use h::ExprKind as K;
        match &value.kind {
            K::Unary("storage_detach" | "task_join" | "task_cancel", v) | K::StoreView(v) => {
                // Aggregate storage and raw allocation detachment both consume O.
                self.sink(v);
                self.expr(v);
            }
            K::StoredView(v)
            | K::Take(v)
            | K::Tag(v)
            | K::Unary(_, v)
            | K::Cast(v)
            | K::Payload(v, _)
            | K::Field(v, _) => self.expr(v),
            K::ArgumentView { place, .. } | K::Borrow { place, .. } => self.expr(place),
            K::StorageCall {
                function,
                arguments,
                ..
            }
            | K::BorrowedCall {
                function,
                arguments,
                ..
            }
            | K::Call(function, arguments) => {
                self.call(*function, arguments, 0);
                arguments.iter().for_each(|a| self.expr(a));
            }
            K::New {
                constructor,
                arguments,
            } => {
                // Class lowering removes the synthetic receiver from New.
                // Consumption flags and forwarding edges use signature slots.
                self.call(*constructor, arguments, 1);
                arguments.iter().for_each(|a| self.expr(a));
            }
            K::CallIndirect(callee, arguments, contract) => {
                for target in &contract.targets {
                    self.call(*target, arguments, 0);
                }
                self.expr(callee);
                arguments.iter().for_each(|a| self.expr(a));
            }
            K::Binary("task_spawn", _, arguments) => {
                if let K::Tuple(values) = &arguments.kind {
                    for value in values {
                        // A scoped task uses the staged class address only
                        // until its checked wait. It does not own the input.
                        if !value.ty.copyable() && !matches!(value.kind, K::ArgumentView { .. }) {
                            self.sink(value);
                        }
                        self.expr(value);
                    }
                }
            }
            K::Identity(a, b) | K::Binary(_, a, b) | K::Index(a, b) => {
                self.expr(a);
                self.expr(b);
            }
            K::Block(block) => self.block(block),
            K::Enum { fields, .. } | K::Tuple(fields) | K::Array(fields) => {
                for field in fields {
                    self.sink(field);
                    self.expr(field);
                }
            }
            K::Match(arms) => {
                for arm in arms {
                    self.statements(&arm.guard_bindings);
                    self.expr(&arm.condition);
                    self.statements(&arm.bindings);
                    if let Some(guard) = &arm.guard {
                        self.expr(guard);
                    }
                    self.block(&arm.body);
                }
            }
            K::Assign {
                operator,
                place,
                value,
            } => {
                self.expr(place);
                if *operator == "="
                    && matches!(&place.kind, K::Field(base,_) if matches!(base.ty, Type::Class { .. }))
                {
                    let source = match &value.kind {
                        K::StoreView(source) => &**source,
                        _ => &**value,
                    };
                    if let Some(local) = root(source, self.names) {
                        self.consumed.entry(local).or_insert(Demand::Field);
                    }
                    self.expr(source);
                } else {
                    if *operator == "=" {
                        self.sink(value);
                    }
                    self.expr(value);
                }
            }
            K::If { condition, yes, no } => {
                self.expr(condition);
                self.block(yes);
                if let Some(no) = no {
                    self.block(no);
                }
            }
            K::While { condition, body } => {
                self.expr(condition);
                self.block(body);
            }
            K::View(_) | K::Local(_) | K::Value(_) => {}
        }
    }

    fn block(&mut self, block: &h::Block) {
        self.statements(&block.statements);
    }
}

/// Record parameters of a checked body that are consumed, growing the shared
/// table monotonically. A `var` parameter cannot be consumed (NMM §11.2).
pub(super) fn record(
    function: &h::Function,
    declaration: &a::Function,
    mono: &std::cell::RefCell<generics::Monomorphization>,
    names: &BTreeMap<usize, usize>,
) -> Result<()> {
    let consuming = mono.borrow().consuming.clone();
    if let Some(effect) = store(function, declaration, names, mono) {
        consuming
            .borrow_mut()
            .stores
            .insert(base_name(&declaration.name).to_owned(), effect);
    }
    let (consumed, forwards) = {
        let mono = mono.borrow();
        let mut walk = Walk {
            names,
            table: &consuming.borrow().demands,
            bodies: &mono.bodies,
            consumed: BTreeMap::new(),
            forwards: vec![],
        };
        walk.block(&function.body);
        (walk.consumed, walk.forwards)
    };
    let name = base_name(&declaration.name).to_owned();
    for (index, &local) in function.parameters.iter().enumerate() {
        let Some(access) = function.locals[local].view else {
            continue;
        };
        if function.locals[local].ty.copyable()
            || declaration.parameters.get(index).is_none_or(|p| p.receiver)
        {
            continue;
        }
        let demand = consumed.get(&local).copied().unwrap_or_default();
        if access == Access::Readonly && demand != Demand::Owner {
            let mut m = mono.borrow_mut();
            for &(_, callee, pos) in forwards.iter().filter(|(k, ..)| *k == local) {
                let target = base_name(&m.bodies[&callee].name).to_owned();
                m.forwarding.push(Forward::Demand {
                    target: (target, pos),
                    caller: (name.clone(), index),
                    arity: function.parameters.len(),
                });
            }
        }
        if demand == Demand::Borrow {
            continue;
        }
        if access == Access::Mutable {
            return Err(error(
                function.locals[local].span,
                "E0398",
                "a `var` parameter is a mutable borrow and cannot be consumed",
            ));
        }
        let mut flags = consuming.borrow_mut();
        let entry = flags
            .demands
            .entry(name.clone())
            .or_insert_with(|| vec![Demand::Borrow; function.parameters.len()]);
        entry[index] = entry[index].max(demand);
    }
    Ok(())
}

/// Transfer only direct parameter roots recognized by the normal body
/// checker. In particular a field, a fresh local and a mutable borrow are
/// never promoted by propagation.
#[derive(Clone)]
pub(super) enum Forward {
    Demand {
        target: (String, usize),
        caller: (String, usize),
        arity: usize,
    },
    Store {
        target: String,
        caller: String,
        positions: Vec<Option<StoreParameter>>,
        transparent: bool,
    },
}

#[derive(Clone, Copy)]
pub(super) struct StoreParameter {
    index: usize,
    receiver: bool,
    input: bool,
    flag: bool,
}

impl Store {
    fn forwarded(&self, positions: &[Option<StoreParameter>], plain: bool) -> Option<Store> {
        let param = |i: usize| positions.get(i).copied().flatten();
        let receiver = param(self.receiver)?;
        let input = param(self.input)?;
        if !receiver.receiver || !input.input || receiver.index == input.index {
            return None;
        }
        let transparent = self.transparent && plain && positions.iter().all(Option::is_some);
        let mut next = Store {
            receiver: receiver.index,
            field: self.field,
            input: input.index,
            guard: None,
            other: None,
            effects: vec![],
            transparent,
        };
        if let Some(flag) = self.guard {
            let mapped = param(flag)?;
            if !transparent
                || !mapped.flag
                || positions
                    .iter()
                    .flatten()
                    .map(|p| p.index)
                    .collect::<std::collections::BTreeSet<_>>()
                    .len()
                    != positions.len()
            {
                return None;
            }
            next.guard = Some(mapped.index);
            for e in &self.effects {
                let mut item = e.clone();
                map_effect(&mut item.expr, usize::MAX, &|id, _| {
                    Some(h::ExprKind::Local(param(id)?.index))
                })?;
                next.effects.push(item);
            }
            if let Some(index) = self.other {
                let other = param(index)?;
                if !other.input || other.index == input.index || other.index == receiver.index {
                    return None;
                }
                next.other = Some(other.index);
            }
        }
        Some(next)
    }
}

// Solve the monotone ownership bits in one worklist, including recursive
// components. The next ordinary pass still rebuilds and checks each changed
// entry mode. No provisional HIR is published.
pub(super) fn propagate(consuming: &Consuming, edges: Vec<Forward>) {
    let mut facts = consuming.borrow_mut();
    let mut reverse = BTreeMap::<_, Vec<_>>::new();
    let mut callers = BTreeMap::<_, Vec<_>>::new();
    for edge in edges {
        match edge {
            Forward::Demand {
                target,
                caller,
                arity,
            } => {
                reverse.entry(target).or_default().push((caller, arity));
            }
            Forward::Store {
                target,
                caller,
                positions,
                transparent,
            } => {
                callers
                    .entry(target)
                    .or_default()
                    .push((caller, positions, transparent));
            }
        }
    }
    // Only a proven direct store seeds the worklist. Pure forwarding cycles
    // have no such seed. Reordered arguments compose once per edge.
    let mut pending: Vec<_> = facts.stores.keys().cloned().collect();
    while let Some(target) = pending.pop() {
        let effect = facts.stores[&target].clone();
        for (caller, positions, transparent) in callers.get(&target).into_iter().flatten() {
            if facts.stores.contains_key(caller) {
                continue;
            }
            if let Some(store) = effect.forwarded(positions, *transparent) {
                facts.stores.insert(caller.clone(), store);
                pending.push(caller.clone());
            }
        }
    }
    let table = &mut facts.demands;
    let mut work: Vec<_> = reverse.keys().cloned().collect();
    while let Some(key) = work.pop() {
        let demand = table
            .get(&key.0)
            .and_then(|row| row.get(key.1))
            .copied()
            .unwrap_or_default();
        if demand == Demand::Borrow {
            continue;
        }
        for (caller, arity) in reverse.get(&key).into_iter().flatten() {
            let bits = table
                .entry(caller.0.clone())
                .or_insert_with(|| vec![Demand::Borrow; *arity]);
            if let Some(bit) = bits.get_mut(caller.1) {
                if demand > *bit {
                    *bit = demand;
                    work.push(caller.clone());
                }
            }
        }
    }
}

mod parameters;
pub(super) use self::parameters::parameter_modes;
