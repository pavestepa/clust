//! Experimental post-ABI certificates for primitive vector storage.
//! Only the lab host includes this module. The input is already COLI-verified.
use super::{Graph, Op, Operand, Program, Type, I, T};
use crate::mir::{loans::Access, Place, Projection};
use std::collections::BTreeSet;

#[derive(Debug, Default, PartialEq, Eq)]
pub(crate) struct Plan {
    // Loop test -> initialized result descriptor inside the bundled copy method.
    pub bulk: Option<(usize, usize)>,
    // Copy call -> unique owning local retired by lexical cleanup.
    pub spare: Option<(usize, usize)>,
    // Append call -> dominating length call.
    pub grow: Option<(usize, usize)>,
}

fn index_vec(f: &crate::mir::Function, slot: usize) -> bool {
    f.vector_element(slot) == Some(&Type::Integer(I::Usize))
}

fn addr(op: &Operand) -> Option<usize> {
    let Operand::Address(p) = op else { return None };
    (p.projections == [Projection::Dereference]).then_some(p.local)
}

fn method(g: &Graph<'_>, pc: usize, name: &str) -> Option<(usize, usize)> {
    let (Op::Call(callee, args), dst) = g.op(pc)? else {
        return None;
    };
    if !g.functions[*callee].name.starts_with(name) {
        return None;
    }
    let recv = addr(args.first()?)?;
    index_vec(g.f, recv).then_some((recv, dst))
}

// The trusted Vec.copy implementation reserves the exact source length
// before its only loop. Keep that allocation, its check and its fault site.
// The pinned library implements __copy_element for usize as a scalar read.
fn bulk(g: &Graph<'_>) -> Option<(usize, usize)> {
    if !g.f.name.starts_with("$core_vec.copy$") || !index_vec(g.f, *g.f.parameters.first()?) {
        return None;
    }
    let mut branch = None;
    let mut reserve = None;
    let mut append = None;
    for (pc, b) in g.f.blocks.iter().enumerate() {
        if matches!(b.terminator, T::Branch { .. }) && branch.replace(pc).is_some() {
            return None;
        }
        for (prefix, slot) in [
            ("$core_vec.reserve$", &mut reserve),
            ("$core_vec.push$", &mut append),
        ] {
            if let Some((recv, _)) = method(g, pc, prefix) {
                let (Op::Borrow(p), _) = g.op(g.single(recv)?)? else {
                    return None;
                };
                if !p.projections.is_empty() || slot.replace((pc, p.local)).is_some() {
                    return None;
                }
            }
        }
    }
    let test = branch?;
    let (init, root) = reserve?;
    let (push, owner) = append?;
    if root != owner || !dominates(g, init, test) || !dominates(g, test, push) {
        return None;
    }
    Some((test, root))
}

fn normal(t: &T) -> Vec<usize> {
    match t {
        T::Evaluate { next, .. } | T::CheckPlace { next, .. } => vec![*next],
        other => other.successors(),
    }
}

// Require a normal back edge through lexical teardown. Refuse even
// one path that can repeat this definition with the old owner live.
fn repeated(g: &Graph<'_>, call: usize, owner: usize) -> bool {
    let mut seen = BTreeSet::new();
    let mut todo = vec![(call, false)];
    let mut repeats = false;
    while let Some((pc, mut retired)) = todo.pop() {
        if !seen.insert((pc, retired)) {
            continue;
        }
        let t = &g.f.blocks[pc].terminator;
        retired |= matches!(t,T::EndStorage{locals,..} if locals.contains(&owner));
        for next in normal(t) {
            if next == call {
                if !retired {
                    return false;
                }
                repeats = true;
            } else {
                todo.push((next, retired))
            }
        }
    }
    repeats
}

fn spare(g: &Graph<'_>, call: usize, effects: &[bool]) -> Option<usize> {
    let (_, mut root) = method(g, call, "$core_vec.copy$")?;
    let mut def = call;
    for _ in 0..16 {
        if g.single(root)? != def
            || g.f.locals[root].view.is_some()
            || !index_vec(g.f, root)
            || g.f.parameters.contains(&root)
        {
            return None;
        }
        if let &[use_pc] = g.uses[root].as_slice() {
            let (op, dst) = g.op(use_pc)?;
            if matches!(op,Op::Move(p) if *p==Place::local(root))
                || matches!(op,Op::Use(Operand::Local(k)) if *k==root)
            {
                root = dst;
                def = use_pc;
                continue;
            }
        }
        let sites = g.sites(root)?;
        if sites.is_empty() {
            return None;
        }
        for site in sites {
            let target = &g.functions[site.target];
            let param = *target.parameters.get(site.argument)?;
            if effects[site.target] || target.foreign_import.is_some() || !index_vec(target, param)
            {
                return None;
            }
            let native = site.argument == 0
                && ["set", "at", "len"]
                    .iter()
                    .any(|m| target.name.starts_with(&format!("$core_vec.{m}$")));
            // Only verified synchronous, read-only unit consumers may
            // receive the descriptor outside the built-in scalar methods.
            if !native
                && !(target.locals[param].view == Some(Access::Readonly)
                    && target.result == Type::Unit
                    && target.result_view.is_none())
            {
                return None;
            }
        }
        return repeated(g, call, root).then_some(root);
    }
    None
}

fn dominates(g: &Graph<'_>, dom: usize, pc: usize) -> bool {
    let mut seen = vec![false; g.f.blocks.len()];
    let mut todo = vec![g.f.entry];
    while let Some(x) = todo.pop() {
        if x == pc {
            return false;
        }
        if x != dom && !std::mem::replace(&mut seen[x], true) {
            todo.extend(g.f.blocks[x].terminator.successors());
        }
    }
    true
}

// On each successful traversal from the true edge to the next
// comparison require exactly one append. Reject nested cycles, returns
// and break paths. The original push still checks capacity on every trip.
fn once(
    g: &Graph<'_>,
    start: usize,
    header: usize,
    push: usize,
    destination: Option<(usize, usize)>,
) -> bool {
    let mut active = BTreeSet::new();
    let mut done = BTreeSet::new();
    let mut stack = vec![(start, false, false)];
    while let Some((pc, hit, leave)) = stack.pop() {
        if pc == header {
            if !hit {
                return false;
            }
            continue;
        }
        if leave {
            active.remove(&pc);
            done.insert((pc, hit));
            continue;
        }
        if done.contains(&(pc, hit)) {
            continue;
        }
        if !active.insert(pc) || (pc == push && hit) || active.len() > 128 {
            return false;
        }
        if let Some((owner, borrow)) = destination {
            if pc != borrow && (g.uses[owner].contains(&pc) || g.defs[owner].contains(&pc)) {
                return false;
            }
        }
        stack.push((pc, hit, true));
        let next = normal(&g.f.blocks[pc].terminator);
        if next.is_empty() {
            return false;
        }
        for n in next {
            stack.push((n, hit || pc == push, false))
        }
    }
    true
}

fn constant(g: &Graph<'_>, mut slot: usize) -> Option<u128> {
    for _ in 0..12 {
        match g.op(g.single(slot)?)?.0 {
            Op::Use(Operand::Constant(crate::hir::Value::Integer(n))) => return Some(n.bits()),
            Op::Use(Operand::Local(src)) => slot = *src,
            Op::Copy(p) if p.projections.is_empty() => slot = p.local,
            _ => return None,
        }
    }
    None
}

// Require one zero initializer and one unit increment with no indexed
// writes or addresses of the induction variable.
fn induction(g: &Graph<'_>, slot: usize, header: usize) -> Option<usize> {
    let [a, b] = *g.defs[slot].as_slice() else {
        return None;
    };
    if g.uses[slot].iter().any(|&pc| {
        !matches!(
            &g.f.blocks[pc].terminator,
            T::CheckPlace { .. }
                | T::Evaluate {
                    operation: Op::Copy(_),
                    ..
                }
        )
    }) {
        return None;
    }
    for (init, step) in [(a, b), (b, a)] {
        let (Op::Use(Operand::Local(value)), _) = g.op(init)? else {
            continue;
        };
        let (Op::Binary("+", Operand::Local(left), Operand::Local(right)), _) = g.op(step)? else {
            continue;
        };
        let (Op::Copy(p), _) = g.op(g.single(*left)?)? else {
            continue;
        };
        if *p == Place::local(slot)
            && constant(g, *value)? == 0
            && constant(g, *right)? == 1
            && dominates(g, init, header)
        {
            return Some(step);
        }
    }
    None
}

fn length(g: &Graph<'_>, test: usize, push: usize, owner: usize, borrow: usize) -> Option<usize> {
    let T::Branch {
        condition: Operand::Local(c),
        yes,
        ..
    } = g.f.blocks[test].terminator
    else {
        return None;
    };
    let cmp = g.single(c)?;
    let (Op::Binary("<", Operand::Local(index), Operand::Local(limit)), _) = g.op(cmp)? else {
        return None;
    };
    let header = g.single(*index)?;
    let (Op::Copy(i), _) = g.op(header)? else {
        return None;
    };
    if !i.projections.is_empty() || g.f.locals[i.local].ty != Type::Integer(I::Usize) {
        return None;
    }
    let step = induction(g, i.local, header)?;
    let len = g.single(*limit)?;
    let (input, _) = method(g, len, "$core_vec.len$")?;
    let (Op::Borrow(source), _) = g.op(g.single(input)?)? else {
        return None;
    };
    if source.projections != [Projection::Dereference]
        || g.f.locals[source.local].view != Some(Access::Readonly)
    {
        return None;
    }
    let (Op::Borrow(param), _) = g.op(g.single(source.local)?)? else {
        return None;
    };
    if !g.f.parameters.contains(&param.local)
        || param.projections != [Projection::Dereference]
        || g.f.locals[param.local].view != Some(Access::Readonly)
    {
        return None;
    }
    if !dominates(g, header, len)
        || !dominates(g, len, cmp)
        || !dominates(g, cmp, test)
        || !dominates(g, test, push)
        || !once(g, yes, header, push, Some((owner, borrow)))
        || !once(g, yes, header, step, None)
    {
        return None;
    }
    Some(len)
}

fn grow(g: &Graph<'_>, pc: usize) -> Option<usize> {
    let (recv, _) = method(g, pc, "$core_vec.push$")?;
    let borrow = g.single(recv)?;
    let (Op::Borrow(path), _) = g.op(borrow)? else {
        return None;
    };
    if !matches!(path.projections.as_slice(), [Projection::Field(_)])
        || g.f.locals[path.local].view.is_some()
        || g.f.parameters.contains(&path.local)
    {
        return None;
    }
    // An owner can leave the loop. Rule out capacity observations across
    // the whole program for this specialization, including indirect calls.
    if g.functions.iter().any(|f| {
        f.name.starts_with("$core_vec.capacity$")
            && f.parameters.first().is_some_and(|&p| index_vec(f, p))
    }) {
        return None;
    }
    (0..g.f.blocks.len())
        .filter(|&b| matches!(g.f.blocks[b].terminator, T::Branch { .. }))
        .take(64)
        .find_map(|test| length(g, test, pc, path.local, borrow))
}

pub(crate) fn select(program: &Program, id: usize, effects: &[bool], mode: &str) -> Plan {
    let f = &program.functions[id];
    let mut plan = Plan::default();
    if effects[id] || f.blocks.len() > 2048 || f.locals.len() > 2048 || mode == "base" {
        return plan;
    }
    let copies = matches!(mode, "bulk" | "reuse" | "both");
    let recycle = matches!(mode, "reuse" | "both");
    let reserve = matches!(mode, "reserve" | "both");
    let is_copy = copies && f.name.starts_with("$core_vec.copy$");
    let sites: Vec<_> = f
        .blocks
        .iter()
        .enumerate()
        .filter_map(|(pc, b)| {
            let T::Evaluate {
                operation: Op::Call(target, _),
                ..
            } = b.terminator
            else {
                return None;
            };
            let name = &program.functions[target].name;
            ((recycle && name.starts_with("$core_vec.copy$"))
                || (reserve && name.starts_with("$core_vec.push$")))
            .then_some(pc)
        })
        .take(48)
        .collect();
    if !is_copy && sites.is_empty() {
        return plan;
    }
    let g = Graph::new(f, &program.functions);
    if is_copy {
        plan.bulk = bulk(&g);
        return plan;
    }
    for pc in sites {
        if recycle && plan.spare.is_none() {
            plan.spare = spare(&g, pc, effects).map(|local| (pc, local));
        }
        if reserve && plan.grow.is_none() {
            plan.grow = grow(&g, pc).map(|len| (pc, len));
        }
    }
    plan
}
