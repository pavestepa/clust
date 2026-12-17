//! Consuming-parameter inference (NMM §11.1, §20.3).
//!
//! A non-Copy ordinary parameter is a borrow unless the body passes the
//! parameter root itself to an owning position: an aggregate or enum payload,
//! a stored assignment, or a consuming parameter of a callee. Such a parameter
//! gets an owned entry and callers must supply an owner token. Aliases of the
//! parameter and `return param` are not consumption.
use super::*;
use crate::mir::loans::Access;
use std::collections::BTreeSet;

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
    table: &'a BTreeMap<String, Vec<bool>>,
    bodies: &'a BTreeMap<usize, generics::Body>,
    consumed: BTreeSet<usize>,
    forwards: Vec<(usize, usize, usize)>,
}

impl Walk<'_> {
    fn sink(&mut self, value: &h::Expr) {
        if let Some(id) = root(value, self.names) {
            self.consumed.insert(id);
        }
    }

    fn call(&mut self, callee: usize, arguments: &[h::Expr], first: usize) {
        let Some(body) = self.bodies.get(&callee) else {
            return;
        };
        let flags = self.table.get(base_name(&body.name));
        for (i, argument) in arguments.iter().enumerate() {
            let pos = first + i;
            if flags.and_then(|row| row.get(pos)) == Some(&true) {
                self.sink(argument);
            } else if let Some(local) = root(argument, self.names) {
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
                        if !value.ty.copyable() {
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
                if *operator == "=" {
                    self.sink(value);
                }
                self.expr(place);
                self.expr(value);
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
    let (consumed, forwards) = {
        let mono = mono.borrow();
        let mut walk = Walk {
            names,
            table: &consuming.borrow(),
            bodies: &mono.bodies,
            consumed: BTreeSet::new(),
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
        if !consumed.contains(&local) {
            if access == Access::Readonly {
                let mut m = mono.borrow_mut();
                for &(_, callee, pos) in forwards.iter().filter(|(k, ..)| *k == local) {
                    let target = base_name(&m.bodies[&callee].name).to_owned();
                    m.forwarding.push(Forward {
                        target: (target, pos),
                        caller: (name.clone(), index),
                        arity: function.parameters.len(),
                    });
                }
            }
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
            .entry(name.clone())
            .or_insert_with(|| vec![false; function.parameters.len()]);
        entry[index] = true;
    }
    Ok(())
}

/// Transfer only direct parameter roots recognized by the normal body
/// checker. In particular a field, a fresh local and a mutable borrow are
/// never promoted by propagation.
#[derive(Clone)]
pub(super) struct Forward {
    target: (String, usize),
    caller: (String, usize),
    arity: usize,
}

// Solve the monotone ownership bits in one worklist, including recursive
// components. The next ordinary pass still rebuilds and checks each changed
// entry mode. No provisional HIR is published.
pub(super) fn propagate(consuming: &Consuming, edges: Vec<Forward>) {
    let mut table = consuming.borrow_mut();
    let mut reverse = BTreeMap::<_, Vec<_>>::new();
    for edge in edges {
        reverse
            .entry(edge.target)
            .or_default()
            .push((edge.caller, edge.arity));
    }
    let mut work: Vec<_> = reverse
        .keys()
        .filter(|(name, pos)| table.get(name).and_then(|bits| bits.get(*pos)) == Some(&true))
        .cloned()
        .collect();
    while let Some(key) = work.pop() {
        for (caller, arity) in reverse.remove(&key).unwrap_or_default() {
            let bits = table
                .entry(caller.0.clone())
                .or_insert_with(|| vec![false; arity]);
            if let Some(bit) = bits.get_mut(caller.1) {
                if !std::mem::replace(bit, true) {
                    work.push(caller);
                }
            }
        }
    }
}

mod parameters;
pub(super) use self::parameters::parameter_modes;
