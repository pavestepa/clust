//! Pick a deterministic subset of optional inlinings. Cost is a bound on
//! duplicated MIR blocks, benefit is the number of exposed direct calls.
//! This is an execution-cost proxy, not a prediction of elapsed time.
use std::collections::BTreeSet;

pub(super) const GROWTH: usize = 4096;
const LIMIT: usize = 128;

#[derive(Clone, Copy)]
pub(super) struct Candidate {
    pub id: usize,
    pub cost: usize,
    pub benefit: usize,
}

pub(super) fn choose(candidates: &[Candidate], budget: usize) -> BTreeSet<usize> {
    // At most LIMIT * (GROWTH + 1) transitions. On ties keep the earlier
    // subset. The last scan prefers less growth for equal total benefit.
    if candidates.is_empty() {
        return BTreeSet::new();
    }
    let mut best = vec![(0usize, 0u128); budget + 1];
    for (i, c) in candidates.iter().take(LIMIT).enumerate() {
        for capacity in (c.cost..=budget).rev() {
            let (benefit, bits) = best[capacity - c.cost];
            let score = benefit.saturating_add(c.benefit);
            if score > best[capacity].0 {
                best[capacity] = (score, bits | (1 << i));
            }
        }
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
