//! An induction check for consumers of a single immutable sequence. Run the
//! prefix, one arbitrary in-bounds iteration, every exit and the back edge.
//! Unknown operations, extra branches and non-canonical recurrences fail closed.
use crate::hir::{Type, Value};
use crate::mir::{
    loans::Access, Function, Operand, Operation as Op, Place, Projection, Terminator as T,
};
use clust_frontend::source::Span;
use clust_semantics::{IntegerType as I, OverflowChecks};
use std::collections::BTreeSet;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Observer {
    Find,
    Count,
    Fold {
        op: &'static str,
        initial: u128,
        ty: I,
        field: Option<usize>,
        checked_at: Option<Span>,
    },
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Symbol {
    Data,
    Start,
    Needle,
    Constant(u128),
    Unit,
    Index,
    Acc,
    Matches,
    Counted,
    Len,
    Inside,
    Slot,
    Element(Option<usize>),
    Hit,
    Next,
    Updated(&'static str, Option<usize>),
}

#[derive(Clone)]
struct Trace<'a> {
    f: &'a Function,
    functions: &'a [Function],
    checks: OverflowChecks,
    state: Vec<Option<Symbol>>,
    pc: usize,
    inside: bool,
    checked_at: Option<Span>,
}

enum Stop {
    Branch(Symbol, usize, usize),
    Return(Symbol),
    Header,
}

impl Trace<'_> {
    fn operand(&self, a: &Operand) -> Option<Symbol> {
        match a {
            Operand::Local(i) => self.state[*i],
            Operand::Constant(Value::Integer(x)) => Some(Symbol::Constant(x.bits())),
            Operand::Constant(Value::Unit) => Some(Symbol::Unit),
            _ => None,
        }
    }

    fn data(&self, p: &Place) -> bool {
        p.projections == [Projection::Dereference] && self.state[p.local] == Some(Symbol::Data)
    }

    fn eval(&mut self, op: &Op) -> Option<Symbol> {
        use Symbol::*;
        match op {
            Op::Use(a) => self.operand(a),
            Op::Borrow(p)
                if self.data(p)
                    || (p.projections.is_empty() && self.state[p.local] == Some(Data)) =>
            {
                Some(Data)
            }
            Op::Copy(p) if p.projections.is_empty() => self.state[p.local],
            Op::Copy(p) if self.state[p.local] == Some(Slot) => match p.projections.as_slice() {
                [Projection::Dereference] => Some(Element(None)),
                [Projection::Dereference, Projection::Field(i)] => Some(Element(Some(*i))),
                _ => None,
            },
            Op::Call(id, args)
                if self.functions[*id].name.starts_with("$core_vec.len$")
                    && matches!(args.as_slice(), [Operand::Address(p)] if self.data(p)) =>
            {
                Some(Len)
            }
            Op::CallView {
                function,
                arguments,
                ..
            } if self.inside
                && self.functions[*function].name.starts_with("$core_vec.at$")
                && matches!(arguments.as_slice(), [Operand::Address(p), i] if self.data(p) && self.operand(i)==Some(Index)) =>
            {
                Some(Slot)
            }
            Op::Binary(op, a, b) => match (*op, self.operand(a)?, self.operand(b)?) {
                ("<", Index, Len) => Some(Inside),
                ("==", Element(None), Needle) | ("==", Needle, Element(None)) => Some(Hit),
                ("+", Index, Constant(1)) if self.inside => Some(Next),
                // Only used with the zero seed and one increment per match.
                ("+", Matches, Constant(1)) if self.inside => Some(Counted),
                ("+", Acc, Element(field))
                    if self.inside && self.checks == OverflowChecks::Checked =>
                {
                    // Exactly one potentially faulting operation per iteration.
                    // A second one could be observable even if its value is dead.
                    if self
                        .checked_at
                        .replace(self.f.blocks[self.pc].span)
                        .is_some()
                    {
                        return None;
                    }
                    Some(Updated(op, field))
                }
                ("&" | "|" | "^", Acc, Element(field)) => Some(Updated(op, field)),
                ("+" | "-" | "*", Acc, Element(field))
                    if self.checks == OverflowChecks::Wrapping =>
                {
                    Some(Updated(op, field))
                }
                _ => None,
            },
            _ => None,
        }
    }

    fn walk(&mut self, header: usize) -> Option<Stop> {
        for _ in 0..192 {
            if self.pc == header {
                return Some(Stop::Header);
            }
            self.pc = match &self.f.blocks[self.pc].terminator {
                T::Goto(n) => *n,
                T::EndStorage { locals, next } => {
                    for &i in locals {
                        self.state[i] = None;
                    }
                    *next
                }
                T::CheckPlace { place, next, .. } if place.projections.is_empty() => *next,
                T::Evaluate {
                    operation,
                    destination,
                    next,
                    ..
                } if destination.projections.is_empty() => {
                    self.state[destination.local] = Some(self.eval(operation)?);
                    *next
                }
                T::Branch { condition, yes, no } => {
                    return Some(Stop::Branch(self.operand(condition)?, *yes, *no))
                }
                T::Return(a) => return Some(Stop::Return(self.operand(a)?)),
                _ => return None,
            };
        }
        None
    }

    fn returns(&self, pc: usize, expected: Symbol) -> bool {
        let mut exit = self.clone();
        exit.pc = pc;
        matches!(exit.walk(usize::MAX), Some(Stop::Return(v)) if v==expected)
    }
}

pub(super) fn prove(
    f: &Function,
    functions: &[Function],
    checks: OverflowChecks,
) -> Option<Observer> {
    use Symbol::*;
    if f.async_effect
        || f.foreign_import.is_some()
        || f.c_export.is_some()
        || f.result_view.is_some()
        || f.blocks.len() > 192
        || !f.drop_reads.is_empty()
        || f.locals.iter().any(|l| {
            l.view == Some(Access::Mutable)
                || !(matches!(l.ty, Type::Bool | Type::Unit | Type::Integer(_))
                    || (l.view==Some(Access::Readonly) && matches!(&l.ty,Type::Tuple(items) if items.iter().all(|t|matches!(t,Type::Integer(_)))))
                    || (l.view == Some(Access::Readonly)
                        && matches!(&l.ty,Type::Class{name,..} if name.starts_with("$core_vec<"))))
        })
    {
        return None;
    }
    let mut trace = Trace {
        f,
        functions,
        checks,
        state: vec![None; f.locals.len()],
        pc: f.entry,
        inside: false,
        checked_at: None,
    };
    let &data = f.parameters.first()?;
    if f.locals[data].view != Some(Access::Readonly) {
        return None;
    }
    trace.state[data] = Some(Data);
    let element = f.vector_element(data)?;
    let scan = match f.parameters.as_slice() {
        [_, start, needle]
            if *element == Type::Integer(I::U8)
                && f.result == Type::Integer(I::Usize)
                && f.locals[*start].ty == f.result
                && f.locals[*needle].ty == Type::Integer(I::U8)
                && f.locals[*start].view.is_none()
                && f.locals[*needle].view.is_none() =>
        {
            trace.state[*start] = Some(Start);
            trace.state[*needle] = Some(Needle);
            true
        }
        [_] if matches!(f.result, Type::Integer(_)) => false,
        _ => return None,
    };
    // Two jumps to one header, from the prefix and from the latch.
    let mut jumps = BTreeSet::new();
    let header = f.blocks.iter().find_map(|b| match b.terminator {
        T::Goto(n) if !jumps.insert(n) && matches!(trace.clone().walk(n), Some(Stop::Header)) => {
            Some(n)
        }
        _ => None,
    })?;
    if !matches!(trace.walk(header)?, Stop::Header) {
        return None;
    }
    let mut changes = BTreeSet::new();
    let mut seen = BTreeSet::new();
    for block in &f.blocks {
        if let T::Evaluate { destination, .. } = &block.terminator {
            if trace.state[destination.local].is_some() && !seen.insert(destination.local) {
                changes.insert(destination.local);
            }
        }
    }
    if changes.len() != 2 && !(scan && changes.len() == 1) {
        return None;
    }
    for &index in &changes {
        if trace.state[index] != Some(if scan { Start } else { Constant(0) })
            || f.locals[index].ty != Type::Integer(I::Usize)
        {
            continue;
        }
        let acc = changes.iter().copied().find(|&k| k != index);
        let mut step = trace.clone();
        step.state[index] = Some(Index);
        if let Some(k) = acc {
            step.state[k] = Some(if scan { Matches } else { Acc });
        }
        let invariant = step.state.clone();
        let Some(Stop::Branch(Inside, yes, no)) = step.walk(usize::MAX) else {
            continue;
        };
        if !step.returns(
            no,
            if !scan {
                Acc
            } else if acc.is_some() {
                Matches
            } else {
                Len
            },
        ) {
            continue;
        }
        step.pc = yes;
        step.inside = true;
        if scan {
            let Stop::Branch(Hit, found, miss) = step.walk(header)? else {
                return None;
            };
            if let Some(k) = acc {
                // Both paths must rejoin at exactly the same induction step.
                // Thus 0 <= matches <= index < len before each increment.
                if trace.state[k] != Some(Constant(0)) || f.locals[k].ty != Type::Integer(I::Usize)
                {
                    return None;
                }
                for (pc, expected) in [(found, Counted), (miss, Matches)] {
                    let mut edge = step.clone();
                    edge.pc = pc;
                    if !matches!(edge.walk(header)?, Stop::Header)
                        || edge.state[index] != Some(Next)
                        || edge.state[k] != Some(expected)
                    {
                        return None;
                    }
                    edge.state[index] = Some(Index);
                    edge.state[k] = Some(Matches);
                    if invariant
                        .iter()
                        .zip(edge.state)
                        .any(|(&old, new)| old.is_some() && old != new)
                    {
                        return None;
                    }
                }
                return Some(Observer::Count);
            }
            if !step.returns(found, Index) {
                return None;
            }
            step.pc = miss;
        }
        if !matches!(step.walk(header)?, Stop::Header) || step.state[index] != Some(Next) {
            return None;
        }
        // Restore the two recurrence variables. All other incoming symbols
        // must be invariant. Reads of undefined symbols already failed.
        step.state[index] = Some(Index);
        let result = if let Some(k) = acc {
            let Updated(op, field) = step.state[k]? else {
                return None;
            };
            let Constant(initial) = trace.state[k]? else {
                return None;
            };
            let selected = match (field, element) {
                (Some(i), Type::Tuple(items)) => items.get(i)?,
                (None, t) => t,
                _ => return None,
            };
            let &Type::Integer(ty) = selected else {
                return None;
            };
            if f.locals[k].ty != Type::Integer(ty) || f.result != f.locals[k].ty {
                return None;
            }
            if step.checked_at.is_some() && (ty.is_signed() || op != "+") {
                return None;
            }
            step.state[k] = Some(Acc);
            Observer::Fold {
                checked_at: step.checked_at,
                op,
                initial,
                ty,
                field,
            }
        } else {
            Observer::Find
        };
        if invariant
            .iter()
            .zip(step.state)
            .all(|(&before, after)| before.is_none() || before == after)
        {
            return Some(result);
        }
    }
    None
}

// A local fold may be followed by arbitrary code. Identify the two incoming
// jumps, prove a single-entry cycle and ensure that only the accumulator is
// observed on exit. The empty physical vector makes the original guard false.
pub(super) struct Inline {
    pub entry: usize,
    pub result: usize,
    pub reduction: Observer,
}

pub(super) fn inline(
    f: &Function,
    functions: &[Function],
    root: usize,
    len: usize,
    at: usize,
    checks: OverflowChecks,
) -> Option<Inline> {
    use Symbol::*;
    let &Type::Integer(ty) = f.vector_element(root)? else {
        return None;
    };
    let mut preds = vec![vec![]; f.blocks.len()];
    for (b, block) in f.blocks.iter().enumerate() {
        for n in block.terminator.successors() {
            preds[n].push(b);
        }
    }
    let mut header = len;
    for _ in 0..32 {
        if let &[p] = preds[header].as_slice() {
            header = p;
        } else {
            break;
        }
    }
    let &[a, b] = preds[header].as_slice() else {
        return None;
    };
    if ![a, b]
        .iter()
        .all(|&j| matches!(f.blocks[j].terminator,T::Goto(n) if n==header))
    {
        return None;
    }
    let mut pc = header;
    let mut cycle = BTreeSet::new();
    let mut writes = BTreeSet::new();
    let mut test = false;
    for _ in 0..128 {
        if !cycle.insert(pc) || pc == f.entry || (pc != header && preds[pc].len() != 1) {
            return None;
        }
        pc = match &f.blocks[pc].terminator {
            T::Branch { yes, no, .. } if !test && yes != no => {
                test = true;
                *yes
            }
            T::Evaluate {
                destination, next, ..
            } if destination.projections.is_empty() => {
                let k = destination.local;
                if !matches!(f.locals[k].ty, Type::Integer(_) | Type::Bool | Type::Unit)
                    && f.locals[k].view.is_none()
                {
                    return None;
                }
                if !writes.insert(k) {
                    return None;
                }
                *next
            }
            T::EndStorage { locals, next } if locals.iter().all(|k| writes.contains(k)) => *next,
            T::CheckPlace { next, place, .. } if place.projections.is_empty() => *next,
            T::Goto(n) if *n == header => *n,
            _ => return None,
        };
        if pc == header {
            break;
        }
    }
    if pc != header || !cycle.contains(&len) || !cycle.contains(&at) || !test {
        return None;
    }
    let entry = if cycle.contains(&a) { b } else { a };
    if cycle.contains(&entry) {
        return None;
    }

    // Recover literal seeds from a straight-line prefix. Stop at a call,
    // a join, or any source of values that cannot be replayed as constants.
    let mut prefix = vec![];
    pc = entry;
    for _ in 0..48 {
        let &[previous] = preds[pc].as_slice() else {
            break;
        };
        match &f.blocks[previous].terminator {
            T::EndStorage { .. } => (),
            T::Evaluate {
                operation:
                    Op::Use(Operand::Constant(Value::Integer(_)) | Operand::Local(_)) | Op::Copy(_),
                destination,
                ..
            } if destination.projections.is_empty()
                && f.locals[destination.local].view.is_none()
                && matches!(f.locals[destination.local].ty, Type::Integer(_)) => {}
            _ => break,
        }
        prefix.push(previous);
        pc = previous;
    }
    let mut seeds = vec![None; f.locals.len()];
    for &pos in prefix.iter().rev() {
        match &f.blocks[pos].terminator {
            T::EndStorage { locals, .. } => {
                for &k in locals {
                    seeds[k] = None;
                }
            }
            T::Evaluate {
                operation,
                destination,
                ..
            } => {
                seeds[destination.local] = match operation {
                    Op::Use(Operand::Constant(Value::Integer(n))) => Some(n.bits()),
                    Op::Use(Operand::Local(k)) => seeds[*k],
                    Op::Copy(p) if p.projections.is_empty() => seeds[p.local],
                    _ => None,
                };
            }
            _ => return None,
        }
    }
    let carried: Vec<_> = writes
        .iter()
        .copied()
        .filter(|&k| seeds[k].is_some())
        .collect();
    if carried.len() != 2 {
        return None;
    }
    for &index in &carried {
        let &result = carried.iter().find(|&&k| k != index)?;
        if seeds[index] != Some(0)
            || f.locals[index].ty != Type::Integer(I::Usize)
            || f.locals[result].ty != Type::Integer(ty)
        {
            continue;
        }
        let mut step = Trace {
            f,
            functions,
            checks,
            state: vec![None; f.locals.len()],
            pc: header,
            inside: false,
            checked_at: None,
        };
        step.state[root] = Some(Data);
        step.state[index] = Some(Index);
        step.state[result] = Some(Acc);
        let Some(Stop::Branch(Inside, yes, _)) = step.walk(usize::MAX) else {
            continue;
        };
        step.inside = true;
        step.pc = yes;
        if !matches!(step.walk(header)?, Stop::Header) || step.state[index] != Some(Next) {
            return None;
        }
        let Updated(op, None) = step.state[result]? else {
            return None;
        };
        // An inline loop needs a separate fault edge at its original site.
        if step.checked_at.is_some() {
            return None;
        }
        // External aliases of the accumulator and reads of any other loop
        // output would make skipping iterations observable.
        for (i, block) in f.blocks.iter().enumerate() {
            if cycle.contains(&i) {
                continue;
            }
            for k in crate::mir::dataflow::uses(&block.terminator).intersection(&writes) {
                if *k != result
                    || !matches!(&block.terminator,T::Evaluate{operation:Op::Copy(p),..} if *p==Place::local(result))
                {
                    return None;
                }
            }
        }
        return Some(Inline {
            entry,
            result,
            reduction: Observer::Fold {
                op,
                ty,
                initial: seeds[result]?,
                field: None,
                checked_at: None,
            },
        });
    }
    None
}

// A transparent call may only reborrow the same readonly vector, call
// exactly one reader, and return its integer unchanged. No owned locals,
// branching, extra checks, or observable cleanup on either exit.
fn forwarded(f: &Function, functions: &[Function]) -> Option<usize> {
    let &[param] = f.parameters.as_slice() else {
        return None;
    };
    if f.async_effect
        || f.foreign_import.is_some()
        || f.c_export.is_some()
        || f.result_view.is_some()
        || !matches!(f.result, Type::Integer(_))
        || !f.drop_reads.is_empty()
        || f.blocks.len() > 32
        || f.locals[param].view != Some(Access::Readonly)
        || f.vector_element(param).is_none()
    {
        return None;
    }
    let data = &f.locals[param].ty;
    if f.locals.iter().any(|l| {
        !matches!((&l.ty, l.view),
        (ty, Some(Access::Readonly)) if ty == data)
            && !(l.ty == f.result && l.view.is_none())
    }) {
        return None;
    }
    let cleanup = |mut b: usize| {
        for _ in 0..f.blocks.len() {
            match &f.blocks[b].terminator {
                T::EndStorage { next, .. } | T::Goto(next) => b = *next,
                T::ResumePanic => return true,
                _ => return false,
            }
        }
        false
    };
    let mut aliases = BTreeSet::from([param]);
    let mut call = None;
    let mut pc = f.entry;
    for _ in 0..f.blocks.len() {
        let same =
            |p: &Place| aliases.contains(&p.local) && p.projections == [Projection::Dereference];
        pc = match &f.blocks[pc].terminator {
            T::Goto(next) => *next,
            T::EndStorage { locals, next } => {
                for k in locals {
                    if matches!(call, Some((_, out)) if out == *k) {
                        return None;
                    }
                    aliases.remove(k);
                }
                *next
            }
            T::Evaluate {
                operation,
                destination,
                next,
                unwind,
            } if call.is_none() && destination.projections.is_empty() && cleanup(*unwind) => {
                let out = destination.local;
                match operation {
                    Op::Borrow(p) if same(p) && f.locals[out].view == Some(Access::Readonly) => {
                        aliases.insert(out);
                    }
                    Op::Call(to, args) if matches!(args.as_slice(), [Operand::Address(p)] if same(p)) =>
                    {
                        let target = &functions[*to];
                        let &[arg] = target.parameters.as_slice() else {
                            return None;
                        };
                        if target.result != f.result
                            || target.locals[arg].ty != *data
                            || target.locals[arg].view != Some(Access::Readonly)
                            || f.locals[out].ty != f.result
                        {
                            return None;
                        }
                        call = Some((*to, out));
                    }
                    _ => return None,
                }
                *next
            }
            T::Return(Operand::Local(k)) => {
                let (target, out) = call?;
                return (*k == out).then_some(target);
            }
            _ => return None,
        };
    }
    None
}

// Only proven observers seed the graph. Every other admissible function
// has one dependency. A mutually recursive chain cannot produce its own proof.
pub(super) fn propagate(
    functions: &[Function],
    effects: &[bool],
    summaries: &mut [Option<Observer>],
) {
    let mut edges = vec![vec![]; functions.len()];
    let mut any = false;
    for (id, f) in functions.iter().enumerate() {
        if effects[id] || summaries[id].is_some() {
            continue;
        }
        if let Some(target) = forwarded(f, functions) {
            edges[id].push(target);
            any = true;
        }
    }
    if !any {
        return;
    }
    let mut propagated = summaries.to_vec();
    let result = crate::mir::calls::solve(&edges, &mut propagated, 1, |id, current| {
        let Some(&callee) = edges[id].first() else {
            return summaries[id];
        };
        current[callee].filter(|o| matches!(o, Observer::Fold { .. }))
    });
    if result.is_ok() {
        summaries.copy_from_slice(&propagated);
    }
}
