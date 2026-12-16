// Handwritten dense layout. Retain all eight fields with --cfg full.
#![allow(dead_code)]
use std::io::{self, Read};

struct Vertex {
    next: usize,
    cost: u64,
    alternative: usize,
    #[cfg(full)]
    other: [u64; 5],
}

impl Vertex {
    fn new(index: usize) -> Self {
        let cost = index as u64 * 7 + 11;
        let parent = index / 2;
        Self {
            next: (index * 1664525 + 1013904223) % 262147,
            cost,
            alternative: (parent * 22695477 + 1) % 262147,
            #[cfg(full)]
            other: [
                index as u64,
                parent as u64,
                cost ^ 117,
                cost + 1,
                (cost ^ 117) + (cost + 1),
            ],
        }
    }
}

fn main() {
    let mut input = [0];
    io::stdin().read_exact(&mut input).unwrap();
    let mut index = usize::from(input[0]);
    let mut graph = Vec::with_capacity(262147);
    for i in 0..262147 {
        graph.push(Vertex::new(i));
    }
    graph[index] = Vertex::new(257);
    let mut total = 0u64;
    for i in 0..1048576 {
        let v = &graph[index];
        total += v.cost;
        index = if i % 4 == 0 { v.alternative } else { v.next };
    }
    println!("{total}");
    println!("{index}");
}
