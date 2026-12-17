//! Bounds for straight-line, single-entry loops. Trace one arbitrary
//! successful iteration using fresh, unconstrained header values. The proof
//! underwrites early checked evaluation. Peeling uses the same facts only for
//! profitability and retains every original edge and overflow check.
use crate::hir::{Type, Value};
use crate::mir::{Function, Operand, Operation as Op, Projection, Terminator as T};
use clust_semantics::IntegerType as I;
use std::collections::{BTreeMap, BTreeSet};

const MAX_LOOP: usize = 96;
const MAX_BODY: usize = 2048;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Form {
    Other,
    Literal(u128),
    Entry(usize),
    Advanced(usize, u128),
    Less(usize, u128, bool),
}

#[derive(Clone, Copy)]
struct ValueRange {
    high: u128,
    form: Form,
}

impl ValueRange {
    fn upper(high: u128) -> Self {
        Self {
            high,
            form: Form::Other,
        }
    }

    fn literal(n: u128) -> Self {
        Self {
            high: n,
            form: Form::Literal(n),
        }
    }
}

fn unsigned(ty: &Type) -> Option<I> {
    match ty {
        Type::Integer(t) if !t.is_signed() => Some(*t),
        _ => None,
    }
}

pub(super) struct Cycle {
    preheader: usize,
    path: Vec<usize>,
    exit: usize,
}

impl Cycle {
    fn trace(f: &Function, head: usize, jumps: &[usize]) -> Option<Self> {
        let &[a, b] = jumps else { return None };
        let mut path = vec![];
        let mut exit = None;
        let mut pc = head;
        for _ in 0..MAX_LOOP {
            path.push(pc);
            pc = match &f.blocks[pc].terminator {
                T::EndStorage { next, .. }
                | T::CheckPlace { next, .. }
                | T::Evaluate { next, .. } => *next,
                T::Branch { yes, no, .. } if exit.is_none() => {
                    exit = Some(*no);
                    *yes
                }
                T::Goto(target) if *target == head && (pc == a || pc == b) => {
                    return Some(Self {
                        preheader: if pc == a { b } else { a },
                        path,
                        exit: exit?,
                    });
                }
                _ => return None,
            };
        }
        None
    }

    // Reject side entries, unwind edges into the loop and re-entry through
    // an enclosing loop. Thus one trip bound covers the entire activation.
    fn closed(&self, f: &Function) -> bool {
        let mut inside = vec![false; f.blocks.len()];
        for &id in &self.path {
            inside[id] = true;
        }
        if inside[f.entry] || inside[self.exit] || inside[self.preheader] {
            return false;
        }
        let mut outside = vec![self.exit];
        for (i, b) in f.blocks.iter().enumerate() {
            if inside[i] {
                if let T::Evaluate { unwind, .. } | T::CheckPlace { unwind, .. } = b.terminator {
                    outside.push(unwind);
                }
            } else if i != self.preheader && b.terminator.successors().iter().any(|&v| inside[v]) {
                return false;
            }
        }
        let mut seen = vec![false; f.blocks.len()];
        while let Some(b) = outside.pop() {
            if inside[b] {
                return false;
            }
            if !std::mem::replace(&mut seen[b], true) {
                outside.extend(f.blocks[b].terminator.successors());
            }
        }
        true
    }

    pub(super) fn peel(self, f: &mut Function) -> usize {
        let first = f.blocks.len();
        for &id in &self.path {
            let mut clone = f.blocks[id].clone();
            let following = f.blocks.len() + 1;
            match &mut clone.terminator {
                T::Branch { yes, .. } => *yes = following,
                T::EndStorage { next, .. }
                | T::CheckPlace { next, .. }
                | T::Evaluate { next, .. } => *next = following,
                T::Goto(_) => (), // The first latch always enters the original loop.
                _ => unreachable!(),
            }
            f.blocks.push(clone);
        }
        f.blocks[self.preheader].terminator = T::Goto(first);
        self.path.len()
    }
}

fn cycles(f: &Function) -> impl Iterator<Item = Cycle> + '_ {
    let mut jumps = BTreeMap::<usize, Vec<usize>>::new();
    if f.blocks.len() <= MAX_BODY && f.locals.len() <= MAX_BODY {
        for (id, b) in f.blocks.iter().enumerate() {
            if let T::Goto(target) = b.terminator {
                jumps.entry(target).or_default().push(id);
            }
        }
    }
    jumps
        .into_iter()
        .filter(|(_, edges)| edges.len() == 2)
        .take(16)
        .filter_map(|(head, edges)| Cycle::trace(f, head, &edges))
}

// No fact about an integer stored through another name may survive a write.
// Include aliases formed before entry, even on paths outside the loop.
pub(super) fn exposed(f: &Function) -> BTreeSet<usize> {
    let mut ids = BTreeSet::new();
    for b in &f.blocks {
        let T::Evaluate { operation, .. } = &b.terminator else {
            continue;
        };
        match operation {
            Op::Borrow(p) | Op::CapturePlace(p) | Op::StoreView(p) => {
                ids.insert(p.local);
            }
            Op::Call(_, args)
            | Op::CallIndirect(_, args, _)
            | Op::Spawn(_, args)
            | Op::StorageView {
                arguments: args, ..
            }
            | Op::CallStorage {
                arguments: args, ..
            }
            | Op::CallView {
                arguments: args, ..
            }
            | Op::Aggregate(args)
            | Op::Enum(_, args) => {
                for arg in args {
                    if let Operand::Address(p) = arg {
                        ids.insert(p.local);
                    }
                }
            }
            Op::Unary(_, Operand::Address(p))
            | Op::Use(Operand::Address(p))
            | Op::Cast(Operand::Address(p), _) => {
                ids.insert(p.local);
            }
            _ => (),
        }
    }
    ids
}

struct Trace<'a> {
    f: &'a Function,
    locals: Vec<Option<ValueRange>>,
    tuples: BTreeMap<usize, Vec<Option<ValueRange>>>,
    exposed: &'a BTreeSet<usize>,
    safe: BTreeSet<usize>,
    limit: Option<(usize, u128)>,
    literal_limit: bool,
    pushed: Option<Vec<Option<ValueRange>>>,
}

impl<'a> Trace<'a> {
    fn new(f: &'a Function, exposed: &'a BTreeSet<usize>) -> Self {
        let locals = f
            .locals
            .iter()
            .enumerate()
            .map(|(i, l)| {
                if l.view.is_some() || exposed.contains(&i) {
                    return None;
                }
                Some(ValueRange {
                    high: unsigned(&l.ty)?.mask(),
                    form: Form::Entry(i),
                })
            })
            .collect();
        Self {
            f,
            locals,
            tuples: BTreeMap::new(),
            exposed,
            safe: BTreeSet::new(),
            limit: None,
            literal_limit: false,
            pushed: None,
        }
    }

    fn read(&self, v: &Operand) -> Option<ValueRange> {
        match v {
            Operand::Local(id) => self.locals[*id],
            Operand::Constant(Value::Integer(k)) if !k.ty().is_signed() => {
                Some(ValueRange::literal(k.bits()))
            }
            _ => None,
        }
    }

    fn binary(
        &mut self,
        pc: usize,
        op: &str,
        a: &Operand,
        b: &Operand,
        mask: u128,
    ) -> Option<ValueRange> {
        let (x, y) = (self.read(a)?, self.read(b)?);
        if op == "<" {
            let Form::Entry(i) = x.form else { return None };
            return Some(ValueRange {
                high: 1,
                form: Form::Less(i, y.high, matches!(y.form, Form::Literal(_))),
            });
        }
        let high = match op {
            "&" => x.high.min(y.high),
            "%" => y.high.checked_sub(1)?,
            "/" => {
                let Form::Literal(d) = y.form else {
                    return None;
                };
                x.high.checked_div(d)?
            }
            "+" | "*" => {
                let high = if op == "+" {
                    x.high.checked_add(y.high)
                } else {
                    x.high.checked_mul(y.high)
                };
                if high.is_some_and(|v| v <= mask) {
                    self.safe.insert(pc);
                }
                high.unwrap_or(mask).min(mask)
            }
            _ => mask,
        };
        let form = match (op, x.form, y.form) {
            ("+", Form::Entry(i), Form::Literal(n)) if n > 0 => Form::Advanced(i, n),
            _ => Form::Other,
        };
        Some(ValueRange { high, form })
    }

    fn run(&mut self, cycle: &Cycle, push: Option<usize>, count_only: bool) -> Option<()> {
        let f = self.f;
        for &pc in &cycle.path {
            let (op, dest) = match &f.blocks[pc].terminator {
                T::Evaluate {
                    operation,
                    destination,
                    ..
                } if destination.projections.is_empty() => (operation, destination.local),
                T::CheckPlace { .. } | T::Goto(_) => continue,
                T::EndStorage { locals, .. } => {
                    for &k in locals {
                        self.locals[k] = None;
                        self.tuples.remove(&k);
                    }
                    continue;
                }
                T::Branch { condition, .. } => {
                    let Form::Less(i, limit, literal) = self.read(condition)?.form else {
                        return None;
                    };
                    self.limit = Some((i, limit));
                    self.literal_limit = literal;
                    // Every copy of the tested entry value has the same bound.
                    for x in self.locals.iter_mut().flatten() {
                        if x.form == Form::Entry(i) {
                            x.high = x.high.min(limit.saturating_sub(1));
                        }
                    }
                    continue;
                }
                _ => return None,
            };
            let local = &f.locals[dest];
            let ty = unsigned(&local.ty);
            let mask = ty.map(I::mask).unwrap_or(u128::MAX);
            let mut tuple = None;
            let value = match op {
                Op::Copy(p) | Op::Move(p) if p.projections.is_empty() => self.locals[p.local],
                Op::Copy(p) if matches!(p.projections.as_slice(), [Projection::Field(_)]) => {
                    let Projection::Field(k) = p.projections[0] else {
                        unreachable!()
                    };
                    self.tuples
                        .get(&p.local)
                        .and_then(|v| v.get(k))
                        .copied()
                        .flatten()
                }
                Op::Use(a) => self.read(a),
                Op::Cast(a, _) if ty.is_some() => Some(ValueRange::upper(
                    self.read(a).map_or(mask, |n| n.high.min(mask)),
                )),
                Op::Binary(
                    sym @ ("+" | "-" | "*" | "&" | "|" | "^" | "/" | "%" | "<" | "<<" | ">>"),
                    a,
                    b,
                ) => self.binary(pc, sym, a, b, mask),
                Op::Aggregate(values) => {
                    tuple = Some(values.iter().map(|v| self.read(v)).collect());
                    None
                }
                Op::Call(_, args) if Some(pc) == push && self.limit.is_some() => {
                    let [_, Operand::Local(slot)] = args.as_slice() else {
                        return None;
                    };
                    self.pushed = Some(
                        self.tuples
                            .get(slot)
                            .cloned()
                            .unwrap_or_else(|| vec![self.locals[*slot]]),
                    );
                    None
                }
                // For sizing, construction can be opaque. The counter must
                // still be unexposed and the push must follow the guard.
                Op::AllocateClass(_)
                | Op::CompleteClass(_)
                | Op::Call(..)
                | Op::CallView { .. }
                | Op::Copy(_)
                    if count_only && Some(pc) != push =>
                {
                    None
                }
                Op::Borrow(_) | Op::Unary("!" | "~" | "-", _) => None,
                _ => return None,
            };
            self.tuples.remove(&dest);
            self.locals[dest] = None;
            if local.view.is_none() && !self.exposed.contains(&dest) {
                if let Some(fields) = tuple {
                    self.tuples.insert(dest, fields);
                }
                self.locals[dest] = match local.ty {
                    Type::Bool => value,
                    _ => ty.map(|t| value.unwrap_or_else(|| ValueRange::upper(t.mask()))),
                };
            }
        }
        let (index, _) = self.limit?;
        matches!(self.locals[index]?.form, Form::Advanced(i,_) if i==index).then_some(())
    }
}

// The pre-test compares an unsigned entry value against a bounded limit.
// Every successful latch strictly increases that value in checked mode.
// Each prefix therefore contains at most 'limit' pushes, even on a fault.
pub(super) struct Bounds {
    pub trips: u128,
    terms: Vec<Option<ValueRange>>,
}

impl Bounds {
    pub(super) fn prefix(&self, field: Option<usize>, seed: u128, ty: I) -> Option<u128> {
        let term = self.terms.get(field.unwrap_or(0))?.as_ref()?;
        let maximum = self.trips.checked_mul(term.high)?.checked_add(seed)?;
        (!ty.is_signed() && maximum <= ty.mask()).then_some(maximum)
    }
}

pub(super) fn bounds(f: &Function, pushes: &[usize]) -> Option<Bounds> {
    let &[push] = pushes else { return None };
    let cycle = cycles(f).find(|c| c.path.contains(&push))?;
    if !cycle.closed(f) {
        return None;
    }
    let protected = exposed(f);
    let mut trace = Trace::new(f, &protected);
    trace.run(&cycle, Some(push), false)?;
    Some(Bounds {
        trips: trace.limit?.1,
        terms: trace.pushed?,
    })
}

// A successful execution produces exactly N rows only when the induction
// starts at zero, tests a literal bound, and advances by one. Follow copies
// backwards along the unique entry path. Never use a mere upper bound as
// the expected size of filtered output.
pub(super) fn cardinality(f: &Function, def: usize, push: usize) -> Option<usize> {
    let cycle = cycles(f).find(|c| c.path.contains(&push))?;
    if cycle.path.contains(&def) || !cycle.closed(f) {
        return None;
    }
    let protected = exposed(f);
    let mut trace = Trace::new(f, &protected);
    trace.run(&cycle, Some(push), true)?;
    let (index, limit) = trace.limit?;
    if !trace.literal_limit
        || trace.pushed.is_none()
        || limit == 0
        || trace.locals[index]?.form != Form::Advanced(index, 1)
    {
        return None;
    }
    let mut incoming = vec![None; f.blocks.len()];
    for (pc, block) in f.blocks.iter().enumerate() {
        for next in block.terminator.successors() {
            incoming[next] = Some(if incoming[next].is_none() {
                pc
            } else {
                usize::MAX
            });
        }
    }
    let mut pc = cycle.preheader;
    let mut local = index;
    for _ in 0..MAX_LOOP {
        if pc == f.entry || protected.contains(&local) || f.locals[local].view.is_some() {
            return None;
        }
        let prev = incoming[pc]?;
        match &f.blocks.get(prev)?.terminator {
            T::EndStorage { locals, .. } if !locals.contains(&local) => (),
            T::Goto(_) => (),
            T::Evaluate {
                operation,
                destination,
                next,
                ..
            } if *next == pc => {
                if destination.local == local {
                    if !destination.projections.is_empty() {
                        return None;
                    }
                    local = match operation {
                        Op::Use(Operand::Constant(Value::Integer(k))) if k.bits() == 0 => {
                            return limit.try_into().ok()
                        }
                        Op::Use(Operand::Local(k)) => *k,
                        Op::Copy(p) if p.projections.is_empty() => p.local,
                        _ => return None,
                    }
                }
            }
            _ => return None,
        }
        pc = prev;
    }
    None
}

// A target-specific throughput estimate for small scalar loops. The limit
// is a profitability signal only. LLVM still owns the remainder, legality,
// fault edges and final instruction selection.
#[derive(Clone, Copy)]
pub(crate) struct Unroll {
    pub latch: usize,
    pub header: usize,
    pub count: usize,
    pub(super) cost: usize,
}

fn unroll(cycle: &Cycle, trace: &Trace<'_>, budget: usize) -> Option<Unroll> {
    if !cfg!(target_arch = "aarch64") || !trace.literal_limit || trace.limit?.1 < 64 {
        return None;
    }
    let mut cost = 0;
    let mut expensive = false;
    for &pc in &cycle.path {
        let T::Evaluate {
            operation,
            destination,
            ..
        } = &trace.f.blocks[pc].terminator
        else {
            continue;
        };
        match operation {
            Op::Binary(sym, ..) => {
                if matches!(trace.f.locals[destination.local].ty, Type::Integer(t) if t.bits() > 64)
                {
                    return None;
                }
                expensive |= matches!(*sym, "*" | "/" | "%");
                cost += match *sym {
                    "%" | "/" => 5,
                    "*" => 2,
                    _ => 1,
                };
                if matches!(*sym, "+" | "-" | "*") && !trace.safe.contains(&pc) {
                    cost += 2;
                }
            }
            Op::Aggregate(_) | Op::Unary(..) => return None,
            _ => (),
        }
    }
    let count = if cost <= 8 { 8 } else { 4 };
    let cost = cost * count;
    (expensive && cost <= 64 && cost <= budget).then_some(Unroll {
        latch: *cycle.path.last()?,
        header: cycle.path[0],
        count,
        cost,
    })
}

// Compare the first arbitrary iteration and a later one. If a checked
// operation gains a no-overflow proof from its own backedge, give LLVM a
// separate entry path, preserving zero-trip behavior and every panic site.
// No proof from this profitability estimate disables a backend check.
pub(super) struct LoopPlan {
    pub peel: Option<Cycle>,
    pub hint: Option<Unroll>,
}

impl LoopPlan {
    pub(super) fn select(f: &Function, peel_budget: usize, hint_budget: usize) -> Option<Self> {
        if (peel_budget == 0 && hint_budget == 0)
            || f.blocks.len() > MAX_BODY
            || f.foreign_import.is_some()
        {
            return None;
        }
        // Skip functions with neither narrowing nor costly scalar arithmetic.
        if !f.blocks.iter().any(|b| {
            matches!(
                b.terminator,
                T::Evaluate {
                    operation: Op::Binary("&" | "%" | "/" | "*", ..) | Op::Cast(..),
                    ..
                }
            )
        }) {
            return None;
        }
        let protected = std::cell::OnceCell::new();
        for cycle in cycles(f) {
            if !cycle.closed(f) {
                continue;
            }
            let protected = protected.get_or_init(|| exposed(f));
            let mut first = Trace::new(f, protected);
            if first.run(&cycle, None, false).is_none() || first.limit?.1 < 4 {
                continue;
            }
            let mut later = Trace::new(f, protected);
            for (incoming, back) in later.locals.iter_mut().zip(first.locals) {
                if let (Some(x), Some(y)) = (incoming, back) {
                    x.high = x.high.min(y.high);
                }
            }
            if later.run(&cycle, None, false).is_none() {
                continue;
            }
            let peel = cycle.path.len() <= peel_budget && !later.safe.is_subset(&first.safe);
            let hint = unroll(&cycle, &later, hint_budget);
            if peel || hint.is_some() {
                return Some(Self {
                    peel: peel.then_some(cycle),
                    hint,
                });
            }
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn all_byte_prefixes_match_incremental_checked_addition() {
        for seed in 0u8..=255 {
            for term in 0u8..=255 {
                let mut actual = Some(seed);
                let mut bounds = Bounds {
                    trips: 0,
                    terms: vec![Some(ValueRange::upper(term.into()))],
                };
                for trips in 0..=255 {
                    bounds.trips = trips;
                    assert_eq!(
                        bounds.prefix(None, seed.into(), I::U8),
                        actual.map(u128::from)
                    );
                    actual = actual.and_then(|v| v.checked_add(term));
                }
            }
        }
    }

    #[test]
    fn proof_arithmetic_fails_closed_at_the_widest_type() {
        let b = Bounds {
            trips: u128::MAX,
            terms: vec![Some(ValueRange::upper(1)), Some(ValueRange::upper(2)), None],
        };
        assert_eq!(b.prefix(Some(0), 0, I::U128), Some(u128::MAX));
        assert_eq!(b.prefix(Some(0), 1, I::U128), None);
        assert_eq!(b.prefix(Some(1), 0, I::U128), None);
        assert_eq!(b.prefix(Some(2), 0, I::U128), None);
        assert_eq!(b.prefix(Some(3), 0, I::U128), None);
        assert_eq!(b.prefix(None, 0, I::I128), None);
    }
}
