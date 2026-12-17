// The harness prepends the exact graph algorithms from mir/calls.rs.
use std::io::{self, Read, Write};

fn word(input: &mut &[u8]) -> usize {
    let (a, b) = input.split_at(2);
    *input = b;
    u16::from_le_bytes(a.try_into().unwrap()) as usize
}

fn main() {
    let mut buffer = vec![];
    io::stdin().read_to_end(&mut buffer).unwrap();
    let mut input = buffer.as_slice();
    let mut output = vec![];
    while !input.is_empty() {
        let kind = input[0];
        let budget = input[1] as usize;
        input = &input[2..];
        let n = word(&mut input);
        let edges: Vec<Vec<_>> = (0..n)
            .map(|_| (0..word(&mut input)).map(|_| word(&mut input)).collect())
            .collect();
        if edges.iter().flatten().any(|&id| id >= n) {
            output.push(2);
            continue;
        }
        let mut effects = vec![false; n];
        if let Some(last) = effects.last_mut() {
            *last = true;
        }
        propagate(&edges, &mut effects);
        let mut values = vec![0u64; n];
        let mut visits = 0u64;
        let result = solve(&edges, &mut values, budget, |id, current| {
            visits += 1;
            match kind {
                0 => edges[id]
                    .iter()
                    .fold(1 << (id % 64), |v, &k| v | current[k]),
                1 => 1 + current.get(id + 1).copied().unwrap_or_default(),
                _ => 1 - current[id],
            }
        });
        if let Err(root) = result {
            output.push(1);
            output.extend((root as u64).to_le_bytes());
            output.extend(visits.to_le_bytes());
            continue;
        }
        output.push(0);
        output.extend(visits.to_le_bytes());
        for (value, effect) in values.into_iter().zip(effects) {
            output.extend(value.to_le_bytes());
            output.push(effect as u8);
        }
    }
    io::stdout().write_all(&output).unwrap();
}
