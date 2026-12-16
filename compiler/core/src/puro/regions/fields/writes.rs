//! A packed mutable loan is exclusive until its last use. Restore the
//! observed leaves, run the ordinary checked update and immediately scatter
//! the written leaves, including before a failed helper's unwind branch.
use super::*;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct WriteBack {
    pub slot: usize,
    pub mask: usize,
    pub written: usize,
}

// An assignment target must be an integer leaf. No copy of the captured
// address, storage of it, or call through it is permitted.
fn assignment(g: &Graph<'_>, k: usize) -> Option<usize> {
    let mut store = None;
    for &pc in &g.uses[k] {
        let direct = |p: &Place| p.local == k && p.projections == [Projection::Dereference];
        match &g.f.blocks[pc].terminator {
            T::CheckPlace { place, .. } if direct(place) => (),
            T::Evaluate {
                operation: Op::Copy(p),
                destination,
                ..
            } if direct(p) && destination.projections.is_empty() => (),
            T::Evaluate {
                operation:
                    Op::Use(Operand::Local(_) | Operand::Constant(_))
                    | Op::Binary(..)
                    | Op::Unary(..)
                    | Op::Cast(..)
                    | Op::Copy(_),
                destination,
                ..
            } if direct(destination) && store.replace(pc).is_none() => (),
            _ => return None,
        }
    }
    store
}

fn target(g: &Graph<'_>, k: usize, op: &Op) -> Option<(usize, usize)> {
    let Op::Call(to, args) = op else { return None };
    let f = &g.functions[*to];
    if f.foreign_import.is_some()
        || f.c_export.is_some()
        || f.result_view.is_some()
        || !matches!(f.result, Type::Unit | Type::Integer(_) | Type::Bool)
    {
        return None;
    }
    let mut arg = None;
    for (pos, actual) in args.iter().enumerate() {
        let formal = &f.locals[*f.parameters.get(pos)?];
        match actual {
            Operand::Address(p)
                if p.local == k
                    && p.projections == [Projection::Dereference]
                    && formal.ty == g.f.locals[k].ty
                    && formal.view == Some(Access::Mutable)
                    && arg.is_none() =>
            {
                arg = Some(pos);
            }
            Operand::Local(_) | Operand::Constant(_)
                if formal.view.is_none() && matches!(formal.ty, Type::Bool | Type::Integer(_)) => {}
            _ => return None,
        }
    }
    Some((*to, arg?))
}

// Reconstruct the leaf set from concrete uses as a second check of the COLI
// path summary. Only forward the complete mutable parameter to another helper.
fn verify_helpers(
    program: &Program,
    start: (usize, usize),
    fields: &[Leaf],
) -> Option<(usize, usize)> {
    let mut both = 0;
    let mut writes = 0;
    let mut work = vec![start];
    let mut seen = BTreeSet::new();
    let mut remaining = MAX_EDGES;
    while let Some((id, arg)) = work.pop() {
        if !seen.insert((id, arg)) {
            continue;
        }
        let f = &program.functions[id];
        remaining = remaining.checked_sub(f.blocks.len())?;
        let g = Graph::new(f, &program.functions);
        let mut aliases = vec![f.parameters[arg]];
        let mut visited = BTreeSet::new();
        while let Some(k) = aliases.pop() {
            if !visited.insert(k)
                || f.drop_reads.contains(&k)
                || (f.parameters.contains(&k) && !g.defs[k].is_empty())
            {
                return None;
            }
            for &pc in &g.uses[k] {
                let (op, dst) = g.op(pc)?;
                match op {
                    Op::Borrow(p)
                        if p.local == k
                            && p.projections == [Projection::Dereference]
                            && g.single(dst)? == pc
                            && f.locals[dst].ty == f.locals[k].ty =>
                    {
                        aliases.push(dst)
                    }
                    Op::Copy(p) | Op::CapturePlace(p) if p.local == k => {
                        let pos = scalar(fields, &path(&[], p, true)?, &f.locals[dst].ty)?;
                        both |= 1 << pos;
                        if matches!(op, Op::CapturePlace(_)) {
                            assignment(&g, dst)?;
                            writes |= 1 << pos;
                        }
                    }
                    Op::Call(..) => work.push(target(&g, k, op)?),
                    _ => return None,
                }
            }
        }
    }
    Some((both, writes))
}

impl Accesses<'_> {
    pub(super) fn mutation(
        &self,
        g: &Graph<'_>,
        at: usize,
        slot: usize,
        fields: &[Leaf],
    ) -> Option<(usize, usize, WriteBack)> {
        use mir::field_paths::Effect;
        let local = segment(g.f, at);
        let mut k = slot;
        for _ in 0..MAX_DEPTH {
            let &[pc] = g.uses[k].as_slice() else {
                return None;
            };
            if !local.contains(&pc) || g.f.drop_reads.contains(&k) {
                return None;
            }
            let (op, dst) = g.op(pc)?;
            let (last, touched, written) = match op {
                Op::Borrow(p)
                    if p.local == k
                        && p.projections == [Projection::Dereference]
                        && g.single(dst)? == pc
                        && g.f.locals[dst].ty == g.f.locals[k].ty =>
                {
                    k = dst;
                    continue;
                }
                Op::CapturePlace(p) if p.local == k => {
                    let pos = scalar(fields, &path(&[], p, true)?, &g.f.locals[dst].ty)?;
                    let last = assignment(g, dst)?;
                    if !local.contains(&last) {
                        return None;
                    }
                    (last, 1 << pos, 1 << pos)
                }
                Op::Call(..) => {
                    let (to, arg) = target(g, k, op)?;
                    let summary = self
                        .contracts
                        .summaries(self.program, self.effects)?
                        .get(to)?
                        .get(&arg)?;
                    let (mut touched, mut written) = (0, 0);
                    for (effect, path) in summary {
                        let bit = 1 << fields.iter().position(|l| l.path == *path)?;
                        match effect {
                            Effect::Read => (),
                            Effect::Write => written |= bit,
                            _ => return None,
                        }
                        touched |= bit;
                    }
                    if written == 0
                        || verify_helpers(self.program, (to, arg), fields)? != (touched, written)
                    {
                        return None;
                    }
                    (pc, touched, written)
                }
                _ => return None,
            };
            return Some((
                last,
                touched,
                WriteBack {
                    slot,
                    mask: 0,
                    written,
                },
            ));
        }
        None
    }
}
