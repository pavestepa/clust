//! Closed def-use chains and storage proofs for native array owners.
use super::*;
use crate::mir::{loans::Access, Place, Projection};
use std::collections::BTreeSet;

pub(super) struct Graph<'a> {
    pub(super) f: &'a Function,
    pub(super) functions: &'a [Function],
    defs: Vec<Vec<usize>>,
    uses: Vec<Vec<usize>>,
}

pub(super) struct Column {
    pub calls: BTreeMap<usize, (usize, usize)>,
    pub loads: BTreeMap<usize, usize>,
    pub width: usize,
}

pub(super) struct Site {
    pub(super) borrow: usize,
    pub(super) call: usize,
    pub(super) target: usize,
    pub(super) argument: usize,
}

fn direct(arg: &Operand, local: usize) -> bool {
    matches!(arg, Operand::Address(p) if p.local==local && p.projections==[Projection::Dereference])
}

impl<'a> Graph<'a> {
    pub(super) fn new(f: &'a Function, functions: &'a [Function]) -> Self {
        let mut defs = vec![vec![]; f.locals.len()];
        let mut uses = defs.clone();
        for (i, b) in f.blocks.iter().enumerate() {
            if let T::Evaluate { destination, .. } = &b.terminator {
                defs[destination.local].push(i);
            }
            for local in mir::dataflow::uses(&b.terminator) {
                uses[local].push(i);
            }
        }
        Self {
            f,
            functions,
            defs,
            uses,
        }
    }

    pub(super) fn op(&self, block: usize) -> Option<(&Op, usize)> {
        match &self.f.blocks[block].terminator {
            T::Evaluate {
                operation,
                destination,
                ..
            } if destination.projections.is_empty() => Some((operation, destination.local)),
            _ => None,
        }
    }

    fn single(&self, k: usize) -> Option<usize> {
        let &[b] = self.defs[k].as_slice() else {
            return None;
        };
        Some(b)
    }

    // Only the built-in empty constructor followed by a linear sequence
    // of ownership transfers can establish the empty initial state.
    pub(super) fn fresh(&self, alloc: usize) -> Option<(usize, usize)> {
        let (Op::AllocateClass(_), receiver) = self.op(alloc)? else {
            return None;
        };
        if self.single(receiver)? != alloc || self.uses[receiver].len() != 2 {
            return None;
        }
        let T::Evaluate { next: init, .. } = self.f.blocks[alloc].terminator else {
            return None;
        };
        let (Op::Call(target, args), _) = self.op(init)? else {
            return None;
        };
        if !self.functions[*target].name.starts_with("$core_vec.$init$")
            || !matches!(args.as_slice(), [Operand::Address(p)] if *p==Place::local(receiver))
        {
            return None;
        }
        let T::Evaluate { next: mut def, .. } = self.f.blocks[init].terminator else {
            return None;
        };
        let (Op::CompleteClass(Operand::Local(src)), mut k) = self.op(def)? else {
            return None;
        };
        if *src != receiver {
            return None;
        }
        for _ in 0..32 {
            if self.single(k)? != def
                || self.f.locals[k].view.is_some()
                || self.f.locals[k].ty != self.f.locals[receiver].ty
            {
                return None;
            }
            let &[use_site] = self.uses[k].as_slice() else {
                return Some((def, k));
            };
            let (op, dst) = self.op(use_site)?;
            match op {
                Op::Move(p) if *p == Place::local(k) => (),
                Op::Use(Operand::Local(s)) if *s == k => (),
                _ => return Some((def, k)),
            }
            k = dst;
            def = use_site;
        }
        None
    }

    pub(super) fn sites(&self, root: usize) -> Option<Vec<Site>> {
        let mut sites = Vec::new();
        for &borrow in &self.uses[root] {
            let (Op::Borrow(p), alias) = self.op(borrow)? else {
                return None;
            };
            if *p != Place::local(root) || self.single(alias)? != borrow {
                return None;
            }
            let &[call] = self.uses[alias].as_slice() else {
                return None;
            };
            let (op, _) = self.op(call)?;
            let (target, args) = match op {
                Op::Call(id, args)
                | Op::CallView {
                    function: id,
                    arguments: args,
                    ..
                } => (*id, args),
                _ => return None,
            };
            let argument = args.iter().position(|a| direct(a, alias))?;
            if args.iter().filter(|a| direct(a, alias)).count() != 1 {
                return None;
            }
            sites.push(Site {
                borrow,
                call,
                target,
                argument,
            });
        }
        Some(sites)
    }

    pub(super) fn source_parameter(&self, arg: &Operand) -> Option<usize> {
        let Operand::Address(p) = arg else {
            return None;
        };
        let mut k = p.local;
        if !direct(arg, k) {
            return None;
        }
        for _ in 0..16 {
            if !self.f.byte_buffer(k) || self.f.locals[k].view != Some(Access::Readonly) {
                return None;
            }
            if self.f.parameters.contains(&k) && self.defs[k].is_empty() {
                return Some(k);
            }
            let (Op::Borrow(p), _) = self.op(self.single(k)?)? else {
                return None;
            };
            if p.projections != [Projection::Dereference] {
                return None;
            }
            k = p.local;
        }
        None
    }

    fn copied_element(&self, call: usize) -> Option<()> {
        let (_, slot) = self.op(call)?;
        let copied = self.uses[slot].iter().all(|&b| {
            matches!(self.op(b),Some((Op::Copy(p),_)) if p.local==slot && p.projections==[Projection::Dereference])
        });
        (self.single(slot)? == call && copied).then_some(())
    }

    // A random access can require materialization while observing a single
    // column. Every pointer returned by at must end in that exact projection.
    pub(super) fn column(&self, root: usize, sites: &[Site]) -> Option<Column> {
        let Type::Tuple(fields) = self.f.vector_element(root)? else {
            return None;
        };
        if !(2..=32).contains(&fields.len())
            || !fields.iter().all(|t| matches!(t, Type::Integer(_)))
        {
            return None;
        }
        let mut selected = None;
        let mut loads = BTreeMap::new();
        let mut calls = vec![];
        let mut push = false;
        for site in sites {
            if site.argument != 0 {
                return None;
            }
            let callee = &self.functions[site.target];
            let name = &callee.name;
            if name.starts_with("$core_vec.len$") {
                continue;
            }
            let (op, slot) = self.op(site.call)?;
            if name.starts_with("$core_vec.at$") {
                if !matches!(op, Op::CallView { .. })
                    || callee.result_view.is_none()
                    || self.single(slot)? != site.call
                {
                    return None;
                }
                for &b in &self.uses[slot] {
                    let (Op::Copy(p), dest) = self.op(b)? else {
                        return None;
                    };
                    let [Projection::Dereference, Projection::Field(i)] = p.projections.as_slice()
                    else {
                        return None;
                    };
                    if p.local != slot
                        || selected.replace(*i).is_some_and(|prior| prior != *i)
                        || fields.get(*i)? != &self.f.locals[dest].ty
                        || self.f.locals[dest].view.is_some()
                    {
                        return None;
                    }
                    loads.insert(b, slot);
                }
            } else if name.starts_with("$core_vec.push$") || name.starts_with("$core_vec.set$") {
                if !matches!(op, Op::Call(_, _)) {
                    return None;
                }
                push |= name.starts_with("$core_vec.push$");
            } else {
                return None;
            }
            calls.push((site.call, site.target));
        }
        let index = selected?;
        let Type::Integer(ty) = fields[index] else {
            return None;
        };
        push.then(|| Column {
            calls: calls
                .into_iter()
                .map(|(call, target)| (call, (target, index)))
                .collect(),
            loads,
            width: ty.bits() as usize / 8,
        })
    }

    // A literal temporary has one consumer, so it cannot be changed through
    // an escaped address between definition and use.
    fn literal(&self, arg: &Operand, use_site: usize) -> Option<usize> {
        use crate::hir::Value;
        let constant = match arg {
            Operand::Local(k) if self.uses[*k] == [use_site] => {
                let (Op::Use(Operand::Constant(v)), _) = self.op(self.single(*k)?)? else {
                    return None;
                };
                v
            }
            Operand::Constant(v) => v,
            _ => return None,
        };
        let Value::Integer(n) = constant else {
            return None;
        };
        n.bits().try_into().ok()
    }

    // Every path to the only push must traverse the true edge of a fresh
    // len() < capacity test on this owner. A join, a second branch or any
    // intervening call loses the proof. Other reads and indexed writes
    // cannot change the length. Reserve never exceeds the stack slot.
    fn guarded_capacity(&self, sites: &[Site], width: usize) -> Option<usize> {
        let mut reserve = None;
        let mut push = None;
        let mut lengths = BTreeSet::new();
        for site in sites {
            if site.argument != 0 {
                return None;
            }
            let name = &self.functions[site.target].name;
            if name.starts_with("$core_vec.push$") && push.is_none() {
                push = Some(site.call);
            } else if name.starts_with("$core_vec.reserve$") && reserve.is_none() {
                let (Op::Call(_, args), _) = self.op(site.call)? else {
                    return None;
                };
                reserve = Some(self.literal(args.get(1)?, site.call)?);
            } else if name.starts_with("$core_vec.len$") {
                lengths.insert(site.call);
            } else if name.starts_with("$core_vec.at$") {
                self.copied_element(site.call)?;
            } else if !name.starts_with("$core_vec.set$") {
                return None;
            }
        }
        let count = reserve?;
        if count == 0 || count > 2048 / width {
            return None;
        }
        let mut pc = push?;
        let mut predecessors = vec![vec![]; self.f.blocks.len()];
        for (i, b) in self.f.blocks.iter().enumerate() {
            for next in b.terminator.successors() {
                predecessors[next].push(i);
            }
        }
        let mut comparison = None;
        let mut length = None;
        for _ in 0..32 {
            if pc == self.f.entry {
                return None;
            }
            let &[prev] = predecessors[pc].as_slice() else {
                return None;
            };
            match &self.f.blocks[prev].terminator {
                T::Goto(_) | T::EndStorage { .. } => (),
                T::Branch {
                    condition: Operand::Local(k),
                    yes,
                    ..
                } if *yes == pc && comparison.is_none() && self.uses[*k] == [prev] => {
                    comparison = Some(self.single(*k)?);
                }
                T::Evaluate {
                    operation, next, ..
                } if *next == pc => match operation {
                    Op::Use(Operand::Constant(_)) | Op::Borrow(_) => (),
                    Op::Binary("<", Operand::Local(k), limit)
                        if comparison == Some(prev)
                            && self.uses[*k] == [prev]
                            && self.literal(limit, prev) == Some(count) =>
                    {
                        length = Some(self.single(*k)?);
                    }
                    Op::Call(..) if length == Some(prev) && lengths.contains(&prev) => {
                        return Some(count)
                    }
                    _ => return None,
                },
                _ => return None,
            }
            pc = prev;
        }
        None
    }

    // Compute a conservative upper bound on the number of initialized
    // elements along any path. Positive cycles widen past the limit. A new
    // execution of the constructor starts with zero again.
    pub(super) fn bounded(&self, def: usize, root: usize, sites: &[Site]) -> Option<usize> {
        let Type::Integer(ty) = self.f.vector_element(root)? else {
            return None;
        };
        let width = ty.bits() as usize / 8;
        if sites.iter().any(|s| {
            self.functions[s.target]
                .name
                .starts_with("$core_vec.reserve$")
        }) {
            return self.guarded_capacity(sites, width);
        }
        let limit = (256 / width).min(32);
        let mut pushes = BTreeSet::new();
        for site in sites {
            if site.argument != 0 {
                return None;
            }
            let name = &self.functions[site.target].name;
            if name.starts_with("$core_vec.push$") {
                pushes.insert(site.call);
            } else if name.starts_with("$core_vec.at$") {
                self.copied_element(site.call)?;
            } else if !name.starts_with("$core_vec.len$") && !name.starts_with("$core_vec.set$") {
                return None;
            }
        }
        if pushes.is_empty() {
            return None;
        }
        let T::Evaluate { next, .. } = self.f.blocks[def].terminator else {
            return None;
        };
        let mut incoming = vec![None; self.f.blocks.len()];
        let mut todo = vec![(next, 0usize)];
        let mut max = 0;
        while let Some((b, count)) = todo.pop() {
            if b == def || incoming[b].is_some_and(|prior| prior >= count) {
                continue;
            }
            incoming[b] = Some(count);
            let n = count + usize::from(pushes.contains(&b));
            if n > limit {
                return None;
            }
            max = max.max(n);
            todo.extend(
                self.f.blocks[b]
                    .terminator
                    .successors()
                    .into_iter()
                    .map(|next| (next, n)),
            );
        }
        (max > 0).then_some(max)
    }

    // A copy must survive a suspension, but its dead backing allocation
    // need not. Only these native operations are known to retain no loan.
    pub(super) fn release(&self, root: usize, sites: &[Site], effects: &[bool]) -> Option<usize> {
        let mut last = None;
        let mut accesses = BTreeSet::new();
        for s in sites {
            let callee = &self.functions[s.target];
            let bytes = BytePlan::select(callee);
            if bytes == Some(BytePlan::Append) && s.argument == 1 && last.replace(s.call).is_some()
            {
                return None;
            }
            if bytes.is_none()
                && !["push", "set", "reserve", "len", "capacity"]
                    .iter()
                    .any(|name| callee.name.starts_with(&format!("$core_vec.{name}$")))
            {
                return None;
            }
            accesses.extend([s.borrow, s.call]);
        }
        let call = last?;
        let T::Evaluate { next, .. } = self.f.blocks[call].terminator else {
            return None;
        };
        let mut todo = vec![next];
        let mut seen = BTreeSet::new();
        let mut wait = false;
        while let Some(b) = todo.pop() {
            if !seen.insert(b) {
                continue;
            }
            if accesses.contains(&b) {
                return None;
            }
            let t = &self.f.blocks[b].terminator;
            if matches!(t,T::EndStorage{locals,..} if locals.contains(&root)) {
                continue;
            }
            if let T::Evaluate { operation, .. } = t {
                wait |= mir::suspension::suspends(operation, effects);
            }
            todo.extend(t.successors());
        }
        wait.then_some(call)
    }

    pub(super) fn view(&self, def: usize, sites: &[Site], readers: &[bool]) -> Option<usize> {
        if mir::exclusivity::mode() == mir::exclusivity::Mode::Unchecked {
            return None;
        }
        let mut append = None;
        let mut reads = BTreeSet::new();
        for site in sites {
            let callee = &self.functions[site.target];
            let plan = BytePlan::select(callee);
            if plan == Some(BytePlan::Append) && site.argument == 0 {
                if append.replace(site.call).is_some() {
                    return None;
                }
                let (Op::Call(_, args), _) = self.op(site.call)? else {
                    return None;
                };
                self.source_parameter(&args[1])?;
            } else if callee.name.starts_with("$core_vec.at$") {
                self.copied_element(site.call)?;
                reads.insert(site.borrow);
            } else if (site.argument == 0 && readers[site.target])
                || (site.argument == 1 && plan == Some(BytePlan::Append))
                || (site.argument == 2 && plan == Some(BytePlan::Copy))
            {
                reads.insert(site.borrow);
            } else {
                return None;
            }
        }
        let append = append?;
        if reads.is_empty() || !self.initialized_once(def, append, &reads) {
            return None;
        }
        Some(append)
    }

    // A three-state forward proof includes both arms of every branch.
    // EndStorage is already covered by MIR's definite initialization check.
    fn initialized_once(&self, def: usize, append: usize, reads: &BTreeSet<usize>) -> bool {
        let mut seen = vec![0u8; self.f.blocks.len()];
        let mut todo = vec![(self.f.entry, 1u8)];
        while let Some((b, s)) = todo.pop() {
            if seen[b] & s != 0 {
                continue;
            }
            seen[b] |= s;
            if (b == append && s != 2) || (reads.contains(&b) && s != 4) {
                return false;
            }
            let next = if b == def {
                2
            } else if b == append {
                4
            } else {
                s
            };
            match self.f.blocks[b].terminator {
                T::Evaluate {
                    next: n, unwind, ..
                }
                | T::CheckPlace {
                    next: n, unwind, ..
                } => {
                    todo.push((n, next));
                    todo.push((unwind, s));
                }
                ref t => todo.extend(t.successors().into_iter().map(|n| (n, next))),
            }
        }
        true
    }
}

// Prove transitive read-only use. In particular capacity, identity, foreign
// calls, returned loans and hidden storage are not properties of a slice.
pub(super) fn readers(program: &Program, effects: &[bool]) -> Vec<bool> {
    let mut safe = vec![false; program.functions.len()];
    for (id, f) in program.functions.iter().enumerate() {
        safe[id] = !effects[id]
            && (matches!(BytePlan::select(f), Some(BytePlan::Find | BytePlan::Match))
                || f.name.starts_with("$core_vec.len$")
                || f.name.starts_with("$core_vec.at$"));
    }
    for _ in 0..8 {
        let mut changed = false;
        for (id, f) in program.functions.iter().enumerate() {
            if safe[id]
                || effects[id]
                || f.foreign_import.is_some()
                || f.result_view.is_some()
                || f.name.starts_with("$core_vec.")
                || f.blocks.len() > 512
                || !f.parameters.first().is_some_and(|&p| f.byte_buffer(p))
                || f.locals.iter().any(|l| {
                    let plain =
                        matches!(l.ty, Type::Unit | Type::Bool | Type::Integer(_) | Type::Str);
                    let vector = l.view == Some(Access::Readonly)
                        && matches!(&l.ty, Type::Class{name,..} if name.starts_with("$core_vec<"));
                    l.view == Some(Access::Mutable) || !(plain || vector)
                })
            {
                continue;
            }
            if f.blocks.iter().all(|block| match &block.terminator {
                T::Evaluate { operation, .. } => match operation {
                    Op::Call(target, _) => safe[*target],
                    Op::CallView { function, .. } => program.functions[*function]
                        .name
                        .starts_with("$core_vec.at$"),
                    Op::Use(_)
                    | Op::Copy(_)
                    | Op::Borrow(_)
                    | Op::Cast(..)
                    | Op::Unary("!" | "-" | "~", _)
                    | Op::Binary(
                        "+" | "-" | "*" | "/" | "%" | "&" | "|" | "^" | "<" | ">" | "<=" | ">="
                        | "==" | "!=",
                        ..,
                    ) => true,
                    _ => false,
                },
                _ => true,
            }) {
                safe[id] = true;
                changed = true;
            }
        }
        if !changed {
            break;
        }
    }
    safe
}
