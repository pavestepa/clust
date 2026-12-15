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
            T::EndStorage { .. } => return Some(Cleanup),
            T::Goto(_) | T::ResumePanic | T::Unreachable => return Some(Control),
            T::Branch { .. } | T::Return(_) => Some(Control),
            T::CheckPlace { place, .. } => {
                for p in &place.projections {
                    if let Projection::Index(i) = p {
                        self.require(*i, Demand::Full);
                    }
                }
                return Some(Bounds);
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

pub(super) fn analyze(f: &Function, checks: OverflowChecks) -> Summary {
    let n = f.locals.len();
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
    while let Some(out) = flow.pending.pop_front() {
        for j in 0..flow.edges[out].len() {
            let (i, projection) = flow.edges[out][j];
            flow.require(i, projection.unwrap_or(flow.summary.demand[out]));
        }
    }
    flow.summary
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
