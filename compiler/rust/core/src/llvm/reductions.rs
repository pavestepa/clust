//! Bounded loop hints and wrapping strength reduction. LLVM owns legality, remainder generation and final
//! instruction selection. Preserve bounds checks and only reassociate wrapping integers.
use super::*;
use std::collections::BTreeMap;

#[derive(Clone, Copy)]
enum Fact {
    Local(usize),
    Constant(u64),
    Modulo(usize, u64),
    Element(usize, u64),
    Other,
}

fn fact(values: &BTreeMap<usize, Fact>, arg: &Operand) -> Fact {
    match arg {
        Operand::Local(id) => values.get(id).copied().unwrap_or(Fact::Local(*id)),
        Operand::Constant(Value::Integer(i)) => {
            u64::try_from(i.bits()).map_or(Fact::Other, Fact::Constant)
        }
        _ => Fact::Other,
    }
}

// Follow a single normal path from the loop test to its latch. Reject nested
// loops, calls and ambiguous writes. The budget limits both analysis and code growth.
fn period(f: &Function, header: usize, latch: usize) -> Option<u64> {
    use Fact::*;
    let mut values = BTreeMap::new();
    let mut cursor = header;
    let mut test = false;
    let mut reduction = None;
    let mut stride = None;
    let mut cost = 0;
    for _ in 0..64 {
        if cursor == latch {
            let (sum, index, length) = reduction?;
            let (counter, step) = stride?;
            if !test || sum == index || index != counter || step == 0 {
                return None;
            }
            let (mut a, mut b) = (length, step);
            while b != 0 {
                (a, b) = (b, a % b);
            }
            let count = length / a;
            return ((2..=16).contains(&count) && cost * count <= 256).then_some(count);
        }
        let block = &f.blocks[cursor];
        cursor = match &block.terminator {
            Terminator::EndStorage { next, .. } | Terminator::CheckPlace { next, .. } => *next,
            Terminator::Branch { yes, .. } if !test => {
                test = true;
                *yes
            }
            Terminator::Evaluate {
                operation,
                destination,
                next,
                ..
            } if destination.projections.is_empty() => {
                let dst = destination.local;
                cost += 1;
                let value = match operation {
                    Operation::Use(arg) => fact(&values, arg),
                    Operation::Copy(p) | Operation::Move(p) if p.projections.is_empty() => {
                        fact(&values, &Operand::Local(p.local))
                    }
                    Operation::Copy(p) => {
                        let [mir::Projection::Index(i)] = p.projections.as_slice() else {
                            return None;
                        };
                        let Modulo(index, n) = fact(&values, &Operand::Local(*i)) else {
                            return None;
                        };
                        let Type::Array(_, size) = &f.locals[p.local].ty else {
                            return None;
                        };
                        if n == 0 || n > *size {
                            return None;
                        }
                        Element(index, n)
                    }
                    Operation::Cast(arg, Type::Integer(_)) => match fact(&values, arg) {
                        v @ Element(..) => v,
                        _ => Other,
                    },
                    Operation::Binary("%", a, b) => match (fact(&values, a), fact(&values, b)) {
                        (Local(i), Constant(n)) => Modulo(i, n),
                        _ => return None,
                    },
                    Operation::Binary("+", a, b)
                        if test && matches!(f.locals[dst].ty, Type::Integer(_)) =>
                    {
                        match (fact(&values, a), fact(&values, b)) {
                            (Local(i), Constant(step)) if i == dst && stride.is_none() => {
                                stride = Some((i, step))
                            }
                            (Local(i), Element(index, n)) if i == dst && reduction.is_none() => {
                                reduction = Some((i, index, n))
                            }
                            _ => return None,
                        }
                        Other
                    }
                    Operation::Binary("<" | "<=" | "!=", ..) if !test => Other,
                    _ => return None,
                };
                values.insert(dst, value);
                *next
            }
            _ => return None,
        };
    }
    None
}

#[derive(Default)]
pub(super) struct Hints {
    metadata: String,
    next: usize,
}

#[derive(Default)]
pub(super) struct Plan {
    pub tags: BTreeMap<usize, usize>,
    sums: BTreeMap<usize, (usize, usize, u32)>,
}

impl Plan {
    pub fn sum(&self, b: &mut Body<'_>, block: usize) -> Result<Option<String>, String> {
        let Some(&(base, term, shift)) = self.sums.get(&block) else {
            return Ok(None);
        };
        let x = b.operand(&Operand::Local(base))?.1;
        let y = b.operand(&Operand::Local(term))?.1;
        let doubled = b.tmp(format!("shl i64 {y}, {shift}"));
        let partial = b.tmp(format!("add i64 {x}, {y}"));
        Ok(Some(b.tmp(format!("add i64 {partial}, {doubled}"))))
    }
}

// NEON lacks packed i64 multiplication. Match x + y * (2^k + 1) in a
// straight-line chain. Require unique incoming edges and plain, distinct
// temporaries so the literal and y still have their original values.
fn scaled_sum(
    f: &Function,
    start: usize,
    incoming: &[usize],
) -> Option<(usize, usize, usize, u32)> {
    let eval = |n: usize| match &f.blocks[n].terminator {
        Terminator::Evaluate {
            operation,
            destination,
            next,
            ..
        } if destination.projections.is_empty() => Some((operation, destination.local, *next)),
        _ => None,
    };
    let (Operation::Use(Operand::Constant(Value::Integer(k))), constant, mul) = eval(start)? else {
        return None;
    };
    let factor = u64::try_from(k.bits()).ok()?.checked_sub(1)?;
    if factor < 2 || !factor.is_power_of_two() {
        return None;
    }
    let (Operation::Binary("*", Operand::Local(y), Operand::Local(c)), product, add) = eval(mul)?
    else {
        return None;
    };
    let (Operation::Binary("+", Operand::Local(x), Operand::Local(p)), dest, _) = eval(add)? else {
        return None;
    };
    if *c != constant
        || *p != product
        || *y == product
        || mul == f.entry
        || add == f.entry
        || incoming[mul] != 1
        || incoming[add] != 1
    {
        return None;
    }
    for local in [constant, product, *x, *y, dest] {
        let l = &f.locals[local];
        if l.view.is_some() || !matches!(l.ty,Type::Integer(t) if t.bits()==64) {
            return None;
        }
    }
    Some((add, *x, *y, factor.trailing_zeros()))
}

fn vector_loop(
    f: &Function,
    functions: &[Function],
    header: usize,
    latch: usize,
    incoming: &[usize],
) -> Option<(usize, usize, usize, u32)> {
    let mut cursor = header;
    let mut test = false;
    let mut reads = 0;
    let mut writes = 0;
    let mut sum = None;
    for _ in 0..64 {
        if cursor == latch {
            return sum.filter(|_| test && reads == 2 && writes == 1);
        }
        cursor = match &f.blocks[cursor].terminator {
            Terminator::EndStorage { next, .. } | Terminator::CheckPlace { next, .. } => *next,
            Terminator::Branch { yes, .. } if !test => {
                test = true;
                *yes
            }
            Terminator::Evaluate {
                operation, next, ..
            } => {
                match operation {
                    Operation::CallView { function, .. }
                        if functions[*function].name.starts_with("$core_vec.at$") =>
                    {
                        reads += 1
                    }
                    Operation::Call(id, _) if functions[*id].name.starts_with("$core_vec.set$") => {
                        writes += 1
                    }
                    Operation::Use(Operand::Constant(Value::Integer(_))) if test => {
                        if let Some(candidate) = scaled_sum(f, cursor, incoming) {
                            sum = Some(candidate);
                        }
                    }
                    Operation::Use(_)
                    | Operation::Borrow(_)
                    | Operation::Copy(_)
                    | Operation::Binary("<" | "+" | "*", ..) => {}
                    _ => return None,
                }
                *next
            }
            _ => return None,
        };
    }
    None
}

// AArch64 has no packed 64-bit integer multiply. Interleave scalar
// multiply-add chains instead, leaving the tail and legality checks to LLVM.
fn dot_product(f: &Function, reads: &vector_reads::Reads, header: usize, latch: usize) -> bool {
    if reads.parameters.is_empty() {
        return false;
    }
    let mut cursor = header;
    let mut body = false;
    let mut elements = std::collections::BTreeSet::new();
    let mut sources = BTreeMap::new();
    let mut product = None;
    let mut sum = false;
    for _ in 0..64 {
        if cursor == latch {
            return sum;
        }
        cursor = match &f.blocks[cursor].terminator {
            Terminator::EndStorage { next, .. } | Terminator::CheckPlace { next, .. } => *next,
            Terminator::Branch { yes, .. } if !body => {
                body = true;
                *yes
            }
            Terminator::Evaluate {
                operation,
                destination,
                next,
                ..
            } => {
                let dst = destination.local;
                match operation {
                    Operation::CallView { .. } if body && reads.indexed_i64(cursor) => {
                        elements.insert(dst);
                    }
                    Operation::Copy(place)
                        if place.projections == [mir::Projection::Dereference]
                            && elements.contains(&place.local) =>
                    {
                        elements.insert(dst);
                    }
                    Operation::Copy(place) if place.projections.is_empty() => {
                        sources.insert(dst, place.local);
                    }
                    Operation::Binary("*", Operand::Local(a), Operand::Local(b))
                        if elements.contains(a) && elements.contains(b) =>
                    {
                        product = Some(dst);
                    }
                    Operation::Binary("+", Operand::Local(a), Operand::Local(b))
                        if Some(*b) == product && sources.get(a) == Some(&dst) =>
                    {
                        sum = true;
                    }
                    Operation::Borrow(_)
                    | Operation::Use(_)
                    | Operation::Call(..)
                    | Operation::Binary("<" | "+", ..) => {}
                    _ => return false,
                }
                *next
            }
            _ => return false,
        };
    }
    false
}

impl Hints {
    pub(super) fn unroll(&mut self, count: usize) -> usize {
        let id = self.next;
        let property = id + 1;
        self.next += 2;
        writeln!(self.metadata, "!{id} = distinct !{{!{id}, !{property}}}").unwrap();
        writeln!(
            self.metadata,
            "!{property} = !{{!\"llvm.loop.unroll.count\", i32 {count}}}"
        )
        .unwrap();
        id
    }

    pub(super) fn plan(
        &mut self,
        f: &Function,
        functions: &[Function],
        reads: &vector_reads::Reads,
    ) -> Plan {
        let mut plan = Plan::default();
        let mut incoming = None;
        for (latch, block) in f.blocks.iter().enumerate() {
            let Terminator::Goto(header) = block.terminator else {
                continue;
            };
            if header >= latch {
                continue;
            }
            let id = self.next;
            if let Some(count) = period(f, header, latch) {
                self.unroll(count as usize);
            } else if cfg!(target_arch = "aarch64") && dot_product(f, reads, header, latch) {
                self.vector_hint(1, 8);
            } else if cfg!(target_arch = "aarch64") {
                let edges = incoming.get_or_insert_with(|| {
                    let mut edges = vec![0usize; f.blocks.len()];
                    for block in &f.blocks {
                        for dest in block.terminator.successors() {
                            edges[dest] += 1;
                        }
                    }
                    edges
                });
                let Some((add, x, y, shift)) = vector_loop(f, functions, header, latch, edges)
                else {
                    continue;
                };
                plan.sums.insert(add, (x, y, shift));
                self.vector_hint(2, 2);
            } else {
                continue;
            }
            plan.tags.insert(latch, id);
        }
        plan
    }
    fn vector_hint(&mut self, width: usize, count: usize) {
        let id = self.next;
        let lanes = id + 1;
        let groups = id + 2;
        self.next += 3;
        writeln!(
            self.metadata,
            "!{id} = distinct !{{!{id}, !{lanes}, !{groups}}}"
        )
        .unwrap();
        writeln!(
            self.metadata,
            "!{lanes} = !{{!\"llvm.loop.vectorize.width\", i32 {width}}}"
        )
        .unwrap();
        writeln!(
            self.metadata,
            "!{groups} = !{{!\"llvm.loop.interleave.count\", i32 {count}}}"
        )
        .unwrap();
    }

    pub(super) fn finish(self, module: &mut String) {
        module.push_str(&self.metadata);
    }
}
