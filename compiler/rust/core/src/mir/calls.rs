//! Bottom-up interprocedural summaries. Acyclic depth costs one visit per
//! function. Only mutually dependent bodies need a convergence budget.
use super::{suspension, Function, Operation, Program, Terminator};

pub(super) fn callees(f: &Function) -> Vec<usize> {
    let mut edges = Vec::new();
    for b in &f.blocks {
        if let Terminator::Evaluate { operation, .. } = &b.terminator {
            match operation {
                Operation::CallIndirect(_, _, contract) => {
                    edges.extend(contract.targets.iter().copied());
                }
                _ => edges.extend(suspension::callee(operation)),
            }
        }
    }
    edges
}

pub(super) fn dependencies(program: &Program) -> Vec<Vec<usize>> {
    program.functions.iter().map(callees).collect()
}

fn reverse(edges: &[Vec<usize>]) -> Vec<Vec<usize>> {
    let mut callers = vec![Vec::new(); edges.len()];
    for (id, targets) in edges.iter().enumerate() {
        for &target in targets {
            callers[target].push(id);
        }
    }
    callers
}

// Boolean may-effects need only reverse reachability, even within a cycle.
// Each newly marked function can trigger its callers at most once.
pub(super) fn propagate(edges: &[Vec<usize>], facts: &mut [bool]) {
    let callers = reverse(edges);
    let mut pending: Vec<_> = (0..facts.len()).filter(|&id| facts[id]).collect();
    while let Some(id) = pending.pop() {
        for &caller in &callers[id] {
            if !std::mem::replace(&mut facts[caller], true) {
                pending.push(caller);
            }
        }
    }
}

// Iterative Kosaraju traversal. Visit the transpose first so the second
// traversal completes each callee component before any caller outside it.
fn finish_order(graph: &[Vec<usize>]) -> Vec<usize> {
    let mut order = Vec::with_capacity(graph.len());
    let mut seen = vec![false; graph.len()];
    let mut stack = Vec::new();
    for start in 0..graph.len() {
        if std::mem::replace(&mut seen[start], true) {
            continue;
        }
        stack.push((start, 0));
        while let Some((id, next)) = stack.last_mut() {
            if let Some(&v) = graph[*id].get(*next) {
                *next += 1;
                if !std::mem::replace(&mut seen[v], true) {
                    stack.push((v, 0));
                }
            } else {
                order.push(*id);
                stack.pop();
            }
        }
    }
    order
}

/// Each transfer may depend only on its declared targets and immutable
/// program data. A failed component must never publish provisional facts.
pub(crate) fn solve<T: PartialEq>(
    edges: &[Vec<usize>],
    facts: &mut [T],
    rounds: usize,
    mut transfer: impl FnMut(usize, &[T]) -> T,
) -> Result<(), usize> {
    let n = edges.len();
    assert_eq!(n, facts.len());
    let callers = reverse(edges);
    let mut group = vec![None; n];
    let mut queued = vec![false; n];
    let mut work = Vec::new();
    let mut changes = Vec::new();
    for root in finish_order(&callers).into_iter().rev() {
        if group[root].is_some() {
            continue;
        }
        group[root] = Some(root);
        work.push(root);
        let mut i = 0;
        while i < work.len() {
            for &callee in &edges[work[i]] {
                if group[callee].is_none() {
                    group[callee] = Some(root);
                    work.push(callee);
                }
            }
            i += 1;
        }
        if work.len() == 1 && !edges[root].contains(&root) {
            facts[root] = transfer(root, facts);
            work.clear();
            continue;
        }
        // Keep the original synchronous semantics within a cycle. Updating
        // in place could make widening depend on function declaration order.
        for _ in 0..rounds {
            for id in work.drain(..) {
                queued[id] = false;
                let next = transfer(id, facts);
                if next != facts[id] {
                    changes.push((id, next));
                }
            }
            for (id, next) in changes.drain(..) {
                facts[id] = next;
                for &caller in &callers[id] {
                    if group[caller] == Some(root) && !std::mem::replace(&mut queued[caller], true)
                    {
                        work.push(caller);
                    }
                }
            }
            if work.is_empty() {
                break;
            }
        }
        if !work.is_empty() {
            return Err(root);
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn acyclic_depth_is_independent_of_stack_and_iteration_budget() {
        let n = 16_384;
        let mut edges = vec![vec![]; n];
        for (i, row) in edges.iter_mut().enumerate().take(n - 1) {
            row.push(i + 1);
        }
        let mut visits = 0;
        let mut facts = vec![0; n];
        solve(&edges, &mut facts, 0, |id, current| {
            visits += 1;
            1 + current.get(id + 1).copied().unwrap_or_default()
        })
        .unwrap();
        assert_eq!((facts[0], visits), (n, n));
    }

    #[test]
    fn joins_and_cycles_use_final_external_summaries() {
        let edges = [vec![1, 2, 1], vec![3], vec![3], vec![1, 4], vec![], vec![5]];
        let mut facts = [0; 6];
        let mut visits = [0; 6];
        solve(&edges, &mut facts, 8, |id, current| {
            visits[id] += 1;
            edges[id].iter().fold(1 << id, |v, &k| v | current[k])
        })
        .unwrap();
        assert_eq!(facts, [31, 26, 30, 26, 16, 32]);
        assert_eq!((visits[0], visits[2], visits[4]), (1, 1, 1));
        assert_eq!(solve(&[vec![0]], &mut [false], 8, |_, old| !old[0]), Err(0));
    }

    #[test]
    fn small_graphs_agree_with_transitive_closure() {
        // All 65,536 directed four-node graphs, including self edges.
        for mask in 0u32..=0xffff {
            let edges: Vec<Vec<_>> = (0..4)
                .map(|i| (0..4).filter(|j| mask & (1 << (i * 4 + j)) != 0).collect())
                .collect();
            let mut reference = [1u8, 2, 4, 8];
            for (i, row) in reference.iter_mut().enumerate() {
                *row |= ((mask >> (i * 4)) & 15) as u8;
            }
            for via in 0..4 {
                for src in 0..4 {
                    if reference[src] & (1 << via) != 0 {
                        reference[src] |= reference[via];
                    }
                }
            }
            let mut facts = [0u8; 4];
            solve(&edges, &mut facts, 8, |id, current| {
                edges[id].iter().fold(1 << id, |v, &k| v | current[k])
            })
            .unwrap();
            assert_eq!(facts, reference, "graph {mask:x}");
            let mut effects = [false, false, false, true];
            propagate(&edges, &mut effects);
            assert_eq!(effects, reference.map(|set| set & 8 != 0), "graph {mask:x}");
        }
    }
}
