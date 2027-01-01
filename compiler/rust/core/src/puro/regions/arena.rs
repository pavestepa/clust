//! Activation-local arenas for closed vector owners. A loan may keep the
//! payload live beyond the last operation on the vector descriptor.
use super::*;
use std::collections::BTreeSet;

const FRAME: usize = 2048;
const HEAP: usize = 64 << 20;
const LIMIT: usize = 12;
const LINE: usize = 64;

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Arena {
    pub bytes: usize,
    pub stack: bool,
    pub members: BTreeMap<usize, Slot>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Slot {
    pub root: usize,
    pub def: usize,
    pub offset: usize,
    pub bytes: usize,
    pub capacity: usize,
}

struct Owner {
    push: usize,
    slot: Slot,
    borrows: Vec<usize>,
    live: Vec<bool>,
}

fn reach(start: impl IntoIterator<Item = usize>, edges: &[Vec<usize>]) -> Vec<bool> {
    let mut work: Vec<_> = start.into_iter().collect();
    let mut seen = vec![false; edges.len()];
    while let Some(k) = work.pop() {
        if !std::mem::replace(&mut seen[k], true) {
            work.extend_from_slice(&edges[k]);
        }
    }
    seen
}

struct Paths {
    forward: Vec<Vec<usize>>,
    reverse: Vec<Vec<usize>>,
}

impl Paths {
    fn new(f: &Function) -> Self {
        let forward: Vec<_> = f.blocks.iter().map(|b| b.terminator.successors()).collect();
        let mut reverse = vec![vec![]; forward.len()];
        for (i, dests) in forward.iter().enumerate() {
            for &k in dests {
                reverse[k].push(i);
            }
        }
        Self { forward, reverse }
    }

    fn owner(&self, g: &Graph<'_>, layout: &Storage, def: usize, root: usize) -> Option<Owner> {
        let sites = g.sites(root)?;
        let mut push = None;
        let mut uses = BTreeSet::new();
        let mut borrows = vec![];
        for s in &sites {
            if layout.reads.contains_key(&s.borrow) || layout.growth.contains_key(&s.call) {
                return None;
            }
            borrows.push(s.borrow);
            uses.extend([s.borrow, s.call]);
            let method = &g.functions[s.target].name;
            if method.starts_with("$core_vec.push$") && push.replace(s.call).is_some() {
                return None;
            }
            if method.starts_with("$core_vec.__index_write$") {
                let (_, slot) = g.op(s.call)?;
                // A mutable row may be read back after a nested call. Its
                // physical address remains live until the last scatter.
                let (&end, _) = layout.writes.iter().find(|(_, w)| w.slot == slot)?;
                uses.insert(end);
            }
            if method.starts_with("$core_vec.at$") {
                let (_, slot) = g.op(s.call)?;
                // Include the actual loads and direct calls using this row.
                uses.extend(g.uses[slot].iter().copied());
                uses.extend(
                    layout
                        .readers
                        .iter()
                        .filter_map(|(&k, r)| (r.slot == slot).then_some(k)),
                );
                uses.extend(
                    layout
                        .loads
                        .iter()
                        .filter_map(|(&k, &(p, _))| (p == slot).then_some(k)),
                );
            }
        }
        // Only a prior closed-component proof or the local certificate can
        // supply an initial count. Recheck it on the final ABI graph.
        let push = push?;
        let &capacity = layout.initial.get(&push)?;
        if capacity != super::super::ranges::cardinality(g.f, def, push)? {
            return None;
        }
        let &(_, mask) = layout.columns.get(&push)?;
        let element = g.f.vector_element(root)?;
        let width = if mask == 0 {
            let Type::Integer(t) = element else {
                return None;
            };
            t.bits() as usize / 8
        } else {
            leaves(element, &g.f.classes)?
                .iter()
                .enumerate()
                .filter(|(i, _)| mask >> i & 1 == 1)
                .map(|(_, l)| l.bytes())
                .sum()
        };
        let bytes = capacity.checked_mul(width)?;
        if bytes == 0 || bytes > HEAP {
            return None;
        }
        let mut live = reach([push], &self.forward);
        for (alive, needed) in live.iter_mut().zip(reach(uses, &self.reverse)) {
            *alive &= needed;
        }
        Some(Owner {
            push,
            slot: Slot {
                def,
                root,
                bytes,
                offset: 0,
                capacity,
            },
            borrows,
            live,
        })
    }
}

// Reuse a slot only when neither payload can be observed while the other
// is live, including exceptional successors and loop backedges.
fn interference(owners: &[Owner]) -> Vec<u16> {
    let mut graph = vec![0u16; owners.len()];
    for (i, a) in owners.iter().enumerate() {
        for (j, b) in owners.iter().enumerate().take(i) {
            if a.live.iter().zip(&b.live).any(|(&x, &y)| x && y) {
                graph[i] |= 1 << j;
                graph[j] |= 1 << i;
            }
        }
    }
    graph
}

fn pack(owners: &[Owner], edges: &[u16], mask: u16, alignment: usize) -> Option<Arena> {
    let mut assigned = Vec::<(usize, Slot)>::new();
    let mut plan = Arena::default();
    for (i, o) in owners.iter().enumerate() {
        if mask >> i & 1 == 0 {
            continue;
        }
        let mut slot = o.slot.clone();
        let mut occupied: Vec<_> = assigned
            .iter()
            .filter(|(j, _)| edges[i] >> j & 1 == 1)
            .map(|(_, s)| (s.offset, s.offset + s.bytes))
            .collect();
        occupied.sort_unstable();
        for (begin, end) in occupied {
            if slot.offset + slot.bytes <= begin {
                break;
            }
            if end > slot.offset {
                slot.offset = end.next_multiple_of(alignment);
            }
        }
        plan.bytes = plan.bytes.max(slot.offset + slot.bytes);
        if plan.bytes > HEAP {
            return None;
        }
        plan.members.insert(o.push, slot.clone());
        assigned.push((i, slot));
    }
    Some(plan)
}

fn valid(plan: &Arena, owners: &[Owner], edges: &[u16]) -> bool {
    let mut seen = 0;
    for (i, a) in owners.iter().enumerate() {
        let Some(sa) = plan.members.get(&a.push) else {
            continue;
        };
        seen += 1;
        if sa.root != a.slot.root
            || sa.def != a.slot.def
            || sa.bytes != a.slot.bytes
            || !sa.offset.is_multiple_of(16)
            || sa.offset + sa.bytes > plan.bytes
        {
            return false;
        }
        for (j, b) in owners.iter().enumerate().take(i) {
            let Some(sb) = plan.members.get(&b.push) else {
                continue;
            };
            if edges[i] >> j & 1 == 1
                && sa.offset < sb.offset + sb.bytes
                && sb.offset < sa.offset + sa.bytes
            {
                return false;
            }
        }
    }
    seen == plan.members.len()
}

// Re-score alternatives jointly because they share a frame and an allocation.
// Two orders bound compiler work even when every pair interferes.
fn choose(owners: &[Owner], stack_budget: usize) -> Option<(Arena, usize, usize)> {
    let edges = interference(owners);
    let mut best = None;
    let mut top = 0;
    let mut order: Vec<_> = (0..owners.len()).collect();
    for round in 0..2 {
        if round == 1 {
            order.sort_by_key(|&i| owners[i].push);
        }
        let mut mask = 0u16;
        let mut demand = vec![0usize; owners[0].live.len()];
        let mut total = 0usize;
        for &i in &order {
            let item = &owners[i];
            mask |= 1 << i;
            total += item.slot.bytes;
            for (p, &used) in demand.iter_mut().zip(&item.live) {
                if used {
                    *p += item.slot.bytes;
                }
            }
            let peak = demand.iter().copied().max().unwrap_or(0);
            for align in [16, LINE] {
                let Some(mut plan) = pack(owners, &edges, mask, align) else {
                    continue;
                };
                if plan.bytes > peak + (plan.members.len() - 1) * 16 {
                    continue;
                }
                plan.stack = plan.bytes <= stack_budget;
                let requests = plan.members.len() - usize::from(!plan.stack);
                if requests == 0 {
                    continue;
                }
                let reclaimed = total.saturating_sub(plan.bytes);
                let lines = plan
                    .members
                    .values()
                    .filter(|s| !s.offset.is_multiple_of(LINE))
                    .count();
                let benefit = requests * 32 + reclaimed.div_ceil(LINE).min(512);
                let cost = plan.members.len() * 3
                    + lines * 2
                    + if plan.stack {
                        plan.bytes.div_ceil(256)
                    } else {
                        8
                    };
                let score = benefit.saturating_sub(cost);
                if score > top && valid(&plan, owners, &edges) {
                    top = score;
                    best = Some((plan, peak, score));
                }
            }
        }
    }
    best
}

pub(super) fn select(program: &Program, plans: &mut Layouts, explain: bool) {
    for (&id, layout) in plans.iter_mut() {
        if layout.initial.is_empty() {
            continue;
        }
        let f = &program.functions[id];
        let graph = Graph::new(f, &program.functions);
        let paths = Paths::new(f);
        let mut owners = vec![];
        for (alloc, b) in f.blocks.iter().enumerate() {
            if !matches!(
                &b.terminator,
                T::Evaluate {
                    operation: Op::AllocateClass(_),
                    ..
                }
            ) {
                continue;
            }
            let Some((def, root)) = graph.fresh(alloc) else {
                continue;
            };
            if let Some(owner) = paths.owner(&graph, layout, def, root) {
                owners.push(owner);
                if owners.len() == LIMIT {
                    break;
                }
            }
        }
        if owners.is_empty() {
            continue;
        }
        owners.sort_by_key(|o| std::cmp::Reverse(o.slot.bytes));
        let reserved = layout
            .stack
            .values()
            .map(|&(root, n)| match f.vector_element(root) {
                Some(Type::Integer(t)) => n * (t.bits() as usize / 8),
                _ => FRAME,
            })
            .sum::<usize>();
        let Some((plan, peak, score)) = choose(&owners, FRAME.saturating_sub(reserved)) else {
            continue;
        };
        let mut total = 0;
        for owner in &owners {
            if plan.members.contains_key(&owner.push) {
                total += owner.slot.bytes;
                for &pc in &owner.borrows {
                    layout.reads.insert(pc, owner.slot.root);
                }
            }
        }
        if explain {
            eprintln!(
                "PURO {}: {} arena, {} owners, {} bytes, {} separate, {} live, score={score}",
                f.name,
                if plan.stack { "stack" } else { "heap" },
                plan.members.len(),
                plan.bytes,
                total,
                peak
            );
        }
        layout.arena = plan;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn overlap_requires_distinct_addresses_and_dead_rows_reuse_storage() {
        let owner = |push, live: Vec<bool>| Owner {
            push,
            live,
            borrows: vec![],
            slot: Slot {
                def: push,
                root: push,
                offset: 0,
                bytes: 1024,
                capacity: 128,
            },
        };
        let items = [
            owner(0, vec![true, true, false]),
            owner(1, vec![false, true, true]),
            owner(2, vec![false, false, true]),
        ];
        let (mut plan, peak, _) = choose(&items, FRAME).unwrap();
        assert_eq!(peak, 2048);
        assert!(plan.stack);
        assert_eq!(plan.bytes, 2048);
        assert_eq!(plan.members[&0].offset, plan.members[&2].offset);
        assert_ne!(plan.members[&0].offset, plan.members[&1].offset);
        plan.members.get_mut(&1).unwrap().offset = 0;
        assert!(!valid(&plan, &items, &interference(&items)));
    }
}
