//! Backward demand over all definitions of a local. Joining across paths
//! overestimates demand, but never uses a dead result to discard an effect.
use crate::mir::{self, Function, Operand, Operation as Op, Projection, Terminator as T};
use clust_semantics::OverflowChecks;
use std::collections::VecDeque;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Demand {
    #[default]
    Unused,
    Fields(u64),
    Indexed,
    Full,
}

impl Demand {
    fn join(self, other: Self) -> Self {
        match (self, other) {
            (Self::Unused, d) | (d, Self::Unused) => d,
            (Self::Fields(a), Self::Fields(b)) => Self::Fields(a | b),
            (Self::Indexed, Self::Indexed) => Self::Indexed,
            _ => Self::Full,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Obligation {
    Control,
    Bounds,
    Cleanup,
    Call,
    Write,
    MayFault,
    Opaque,
}

pub struct Summary {
    pub demand: Vec<Demand>,
    pub obligations: Vec<(usize, Obligation)>,
}

struct Flow {
    summary: Summary,
    pending: VecDeque<usize>,
    // A missing projection forwards the destination's demand unchanged.
    edges: Vec<Vec<(usize, Option<Demand>)>>,
}

impl Flow {
    fn require(&mut self, local: usize, demand: Demand) {
        let old = &mut self.summary.demand[local];
        let joined = old.join(demand);
        if *old != joined {
            *old = joined;
            self.pending.push_back(local);
        }
    }

    fn visit(&mut self, t: &T, checks: OverflowChecks) -> Option<Obligation> {
        use Obligation::*;
        match t {
            T::EndStorage { .. } => Some(Cleanup),
            T::Goto(_) | T::ResumePanic | T::Unreachable | T::Branch { .. } | T::Return(_) => {
                Some(Control)
            }
            T::CheckPlace { place, .. } => {
                for p in &place.projections {
                    if let Projection::Index(i) = p {
                        self.require(*i, Demand::Full);
                    }
                }
                Some(Bounds)
            }
            T::Evaluate {
                destination,
                operation,
                ..
            } => {
                let out = destination.local;
                if !destination.projections.is_empty() {
                    for i in mir::dataflow::uses(t) {
                        if i != out {
                            self.require(i, Demand::Full);
                        }
                    }
                    // An indexed store needs storage, but need not expose the whole array.
                    if !matches!(destination.projections.as_slice(), [Projection::Index(_)])
                        || !matches!(operation, Op::Use(Operand::Local(i)) if *i != out)
                    {
                        self.require(out, Demand::Full);
                    }
                    return Some(Write);
                }
                match operation {
                    Op::Use(Operand::Local(i)) => self.edges[out].push((*i, None)),
                    Op::Use(Operand::Constant(_)) => (),
                    Op::Copy(p) | Op::Move(p) => {
                        let projection = match p.projections.as_slice() {
                            [] => None,
                            [Projection::Field(i)] if *i < 64 => Some(Demand::Fields(1 << i)),
                            [Projection::Index(i)] => {
                                self.require(*i, Demand::Full);
                                Some(Demand::Indexed)
                            }
                            _ => Some(Demand::Full),
                        };
                        self.edges[out].push((p.local, projection));
                        if p.projections.iter().any(|p| {
                            matches!(p, Projection::Index(_) | Projection::ConstantIndex(_))
                        }) {
                            return Some(Bounds);
                        }
                    }
                    Op::Binary("+" | "-" | "*", ..) if checks == OverflowChecks::Checked => {
                        return Some(MayFault)
                    }
                    Op::Binary(
                        "+" | "-" | "*" | "&" | "|" | "^" | "<" | ">" | "<=" | ">=" | "==" | "!=",
                        ..,
                    )
                    | Op::Aggregate(_) => {
                        for i in mir::dataflow::uses(t) {
                            self.edges[out].push((i, Some(Demand::Full)));
                        }
                    }
                    Op::Call(..)
                    | Op::CallIndirect(..)
                    | Op::CallStorage { .. }
                    | Op::CallView { .. }
                    | Op::Spawn(..) => return Some(Call),
                    _ => return Some(Opaque),
                }
                None
            }
        }
    }
}

fn local_flow(
    f: &Function,
    checks: OverflowChecks,
    program: &mir::Program,
    links: &mut [Vec<Vec<(usize, usize)>>],
    caller: usize,
    closed_results: &[bool],
) -> Flow {
    // The final synthetic slot joins demand from all direct callers.
    let result = f.locals.len();
    let n = result + 1;
    let mut flow = Flow {
        summary: Summary {
            demand: vec![Demand::Unused; n],
            obligations: vec![],
        },
        pending: VecDeque::new(),
        edges: vec![vec![]; n],
    };
    for (id, block) in f.blocks.iter().enumerate() {
        let t = &block.terminator;
        if let Some(reason) = flow.visit(t, checks) {
            flow.summary.obligations.push((id, reason));
            if let T::Return(Operand::Local(i)) = t {
                if closed_results[caller] {
                    flow.edges[result].push((*i, None));
                    continue;
                }
            }
            // Calls remain observable even when their return value is dead.
            // Only transfer demand for closed, by-value argument lists.
            if let T::Evaluate {
                operation: Op::Call(id, args),
                destination,
                ..
            } = t
            {
                let target = &program.functions[*id];
                if closed_results[*id] {
                    if !destination.projections.is_empty() {
                        // A projected destination needs a complete value. A
                        // synthetic edge cannot refer to a field as a slot.
                        flow.require(destination.local, Demand::Full);
                    }
                    links[caller][destination.local].push((*id, target.locals.len()));
                }
                if destination.projections.is_empty()
                    && target.foreign_import.is_none()
                    && target.c_export.is_none()
                    && target.result_view.is_none()
                    && args.len() == target.parameters.len()
                    && args.iter().all(|arg| !matches!(arg, Operand::Address(_)))
                {
                    for (arg, &p) in args.iter().zip(&target.parameters) {
                        if let Operand::Local(i) = arg {
                            links[*id][p].push((caller, *i));
                        }
                    }
                    continue;
                }
            }
            if !matches!(reason, Obligation::Write | Obligation::Bounds) {
                for i in mir::dataflow::uses(t) {
                    flow.require(i, Demand::Full);
                }
            }
        }
    }
    for (i, l) in f.locals.iter().enumerate() {
        if l.ty.owns_storage() || l.view.is_some() || f.drop_reads.contains(&i) {
            flow.require(i, Demand::Full);
        }
    }
    flow
}

/// One worklist for the program. A new demand bit traverses each edge at
/// most once, including backedges and mutually recursive parameter flows.
pub(super) fn analyze(
    program: &mir::Program,
    checks: OverflowChecks,
    indirect: &[bool],
    effects: &[bool],
) -> Vec<Summary> {
    let closed_results: Vec<_> = program
        .functions
        .iter()
        .enumerate()
        .map(|(id, f)| {
            super::tuples::eligible(&f.result)
                && program.main != Some(id)
                && !indirect[id]
                && !effects[id]
                && f.result_view.is_none()
                && f.foreign_import.is_none()
                && f.c_export.is_none()
        })
        .collect();
    let mut links: Vec<_> = program
        .functions
        .iter()
        .map(|f| vec![vec![]; f.locals.len() + 1])
        .collect();
    let mut flows: Vec<_> = program
        .functions
        .iter()
        .enumerate()
        .map(|(id, f)| local_flow(f, checks, program, &mut links, id, &closed_results))
        .collect();
    let mut work: VecDeque<_> = (0..flows.len()).collect();
    let mut queued = vec![true; flows.len()];
    while let Some(id) = work.pop_front() {
        queued[id] = false;
        while let Some(out) = flows[id].pending.pop_front() {
            let demand = flows[id].summary.demand[out];
            for j in 0..flows[id].edges[out].len() {
                let (i, projection) = flows[id].edges[out][j];
                flows[id].require(i, projection.unwrap_or(demand));
            }
            for &(caller, i) in &links[id][out] {
                flows[caller].require(i, demand);
                if caller != id && !queued[caller] && !flows[caller].pending.is_empty() {
                    work.push_back(caller);
                    queued[caller] = true;
                }
            }
        }
    }
    flows
        .into_iter()
        .map(|mut flow| {
            flow.summary.demand.pop();
            flow.summary
        })
        .collect()
}

// A small predicate over a borrowed byte sequence and a static token can
// expose its token length and bytes to LLVM at each caller. Never move or
// delete the guards. Calls to opaque or recursive functions disqualify it.
pub(super) fn byte_predicate(program: &mir::Program, f: &Function, facts: &Summary) -> bool {
    use crate::hir::Type;
    if f.result != Type::Bool
        || f.blocks.len() > 192
        || f.foreign_import.is_some()
        || f.c_export.is_some()
        || !f
            .parameters
            .iter()
            .any(|&p| f.locals[p].ty == Type::Str && facts.demand[p] == Demand::Full)
    {
        return false;
    }
    let mut reads_token = false;
    for block in &f.blocks {
        if let T::Evaluate { operation, .. } = &block.terminator {
            match operation {
                Op::Binary("str_byte_at", ..) => reads_token = true,
                Op::Call(id, _) | Op::CallView { function: id, .. } => {
                    let name = &program.functions[*id].name;
                    if !name.starts_with("$core_vec.at$") && !name.starts_with("$core_vec.len$") {
                        return false;
                    }
                }
                Op::CallIndirect(..) | Op::Spawn(..) | Op::CallStorage { .. } => return false,
                _ => {}
            }
        }
    }
    reads_token
}

// Cost hint only. Constant propagation and arithmetic simplification remain
// LLVM's responsibility. No value or range inferred here enters a proof.
pub(super) fn literal_arguments(program: &mir::Program, calls: &[usize]) -> Vec<u64> {
    use crate::hir::Value;
    let mut masks = vec![0; program.functions.len()];
    for (id, &count) in calls.iter().enumerate() {
        if (2..=8).contains(&count) {
            masks[id] = u64::MAX;
        }
    }
    for f in &program.functions {
        if !f.blocks.iter().any(
            |b| matches!(b.terminator, T::Evaluate{operation:Op::Call(id,_),..} if masks[id]!=0),
        ) {
            continue;
        }
        let mut literal = vec![false; f.locals.len()];
        let mut defined = literal.clone();
        for b in &f.blocks {
            if let T::Evaluate {
                operation,
                destination,
                ..
            } = &b.terminator
            {
                let k = destination.local;
                literal[k] = !defined[k]
                    && matches!(operation, Op::Use(Operand::Constant(Value::Integer(_))));
                defined[k] = true;
            }
        }
        for b in &f.blocks {
            if let T::Evaluate {
                operation: Op::Call(id, args),
                ..
            } = &b.terminator
            {
                let mut mask = 0;
                for (i, arg) in args.iter().take(64).enumerate() {
                    if matches!(arg, Operand::Constant(Value::Integer(_)))
                        || matches!(arg,Operand::Local(k) if literal[*k])
                    {
                        mask |= 1 << i;
                    }
                }
                masks[*id] &= mask;
            }
        }
    }
    masks
}

// Bound growth to non-recursive arithmetic leaves whose limits or divisors
// are constants at every direct call. Require an actual use of the parameter.
pub(super) fn arithmetic_leaf(program: &mir::Program, f: &Function, mask: u64) -> bool {
    if mask == 0 || f.blocks.len() > 512 || f.foreign_import.is_some() || f.c_export.is_some() {
        return false;
    }
    let mut parameter = vec![false; f.locals.len()];
    for (i, &k) in f.parameters.iter().take(64).enumerate() {
        parameter[k] = mask & (1 << i) != 0 && f.locals[k].view.is_none();
    }
    let mut operands = Vec::new();
    let mut copies = vec![None; f.locals.len()];
    for b in &f.blocks {
        let T::Evaluate {
            operation,
            destination,
            ..
        } = &b.terminator
        else {
            continue;
        };
        match operation {
            Op::Call(id, _) | Op::CallView { function: id, .. }
                if program.functions[*id].name.starts_with("$core_vec.") => {}
            Op::Call(..)
            | Op::CallView { .. }
            | Op::CallIndirect(..)
            | Op::Spawn(..)
            | Op::CallStorage { .. } => return false,
            Op::Binary("/" | "%" | ">" | "<" | ">=" | "<=", _, Operand::Local(k)) => {
                operands.push(*k)
            }
            Op::Copy(p) if p.projections.is_empty() => copies[destination.local] = Some(p.local),
            Op::Use(Operand::Local(k)) => copies[destination.local] = Some(*k),
            _ => (),
        }
    }
    operands.into_iter().any(|mut k| {
        for _ in 0..8 {
            if parameter[k] {
                return true;
            }
            let Some(source) = copies[k] else { break };
            k = source;
        }
        false
    })
}
