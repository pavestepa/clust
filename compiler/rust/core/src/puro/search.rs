//! Deterministic 0/1 selection over independently verified alternatives.
//! Inlining and storage use separate budgets and static cost estimates.
use std::collections::BTreeSet;

pub(super) const GROWTH: usize = 4096;
pub(super) const LIMIT: usize = 128;

#[derive(Clone, Copy)]
pub(super) struct Candidate {
    pub id: usize,
    pub cost: usize,
    pub benefit: usize,
}

pub(super) fn choose(candidates: &[Candidate], budget: usize) -> BTreeSet<usize> {
    grouped(candidates, budget, |id| id)
}

// Adjacent alternatives with the same key describe a single owner. Reading
// from the preceding row prevents selecting two layouts for that owner.
// Every row includes the unchanged program at zero incremental cost.
pub(super) fn grouped<K: Eq>(
    candidates: &[Candidate],
    budget: usize,
    key: impl Fn(usize) -> K,
) -> BTreeSet<usize> {
    let choices = &candidates[..candidates.len().min(LIMIT)];
    if choices.is_empty() {
        return BTreeSet::new();
    }
    let mut best = vec![(0usize, 0u128); budget + 1];
    let mut previous = Vec::new();
    let mut first = 0;
    for group in choices.chunk_by(|a, b| key(a.id) == key(b.id)) {
        if group.len() > 1 {
            previous.clone_from(&best);
        }
        for (i, c) in group.iter().enumerate() {
            for capacity in (c.cost..=budget).rev() {
                let row = if group.len() == 1 { &best } else { &previous };
                let (benefit, bits) = row[capacity - c.cost];
                let score = benefit.saturating_add(c.benefit);
                if score > best[capacity].0 {
                    best[capacity] = (score, bits | (1 << (first + i)));
                }
            }
        }
        first += group.len();
    }
    let score = best[budget].0;
    let bits = best.iter().find(|state| state.0 == score).unwrap().1;
    candidates
        .iter()
        .take(LIMIT)
        .enumerate()
        .filter_map(|(i, c)| (bits & (1 << i) != 0).then_some(c.id))
        .collect()
}

#[test]
fn matches_exhaustive_search_under_every_small_budget() {
    let choices: Vec<_> = [(6, 6), (5, 5), (5, 5), (2, 1), (3, 3), (3, 3)]
        .into_iter()
        .enumerate()
        .map(|(id, (cost, benefit))| Candidate { id, cost, benefit })
        .collect();
    for capacity in 0..=24 {
        let score = |set: &BTreeSet<usize>| {
            let mut cost = 0;
            let mut value = 0;
            for &i in set {
                cost += choices[i].cost;
                value += choices[i].benefit;
            }
            (cost <= capacity).then_some((value, std::cmp::Reverse(cost)))
        };
        let optimum = (0..1usize << choices.len())
            .filter_map(|bits| {
                score(
                    &(0..choices.len())
                        .filter(|i| bits & (1 << i) != 0)
                        .collect(),
                )
            })
            .max();
        assert_eq!(score(&choose(&choices, capacity)), optimum);
    }
    assert_eq!(choose(&choices[..3], 10), BTreeSet::from([1, 2]));
}

#[test]
fn competing_storage_plans_match_exhaustive_search() {
    // At budget 6 the cheaper layout leaves room for another owner.
    let choices: Vec<_> = [(6, 8), (3, 6), (3, 5), (2, 2), (4, 6), (1, 1)]
        .into_iter()
        .enumerate()
        .map(|(id, (cost, benefit))| Candidate { id, cost, benefit })
        .collect();
    for budget in 0..=20 {
        let score = |set: &BTreeSet<usize>| {
            let owners: BTreeSet<_> = set.iter().map(|i| i / 2).collect();
            let cost: usize = set.iter().map(|&i| choices[i].cost).sum();
            let benefit: usize = set.iter().map(|&i| choices[i].benefit).sum();
            (owners.len() == set.len() && cost <= budget)
                .then_some((benefit, std::cmp::Reverse(cost)))
        };
        let optimum = (0..1usize << choices.len())
            .filter_map(|bits| {
                score(
                    &(0..choices.len())
                        .filter(|i| bits & (1 << i) != 0)
                        .collect(),
                )
            })
            .max();
        assert_eq!(score(&grouped(&choices, budget, |i| i / 2)), optimum);
    }
    assert_eq!(grouped(&choices, 6, |i| i / 2), BTreeSet::from([1, 2]));
}
