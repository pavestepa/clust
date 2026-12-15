//! Definite initialization when every change affects an entire local.
//! Bit k is one exactly when all paths reaching the block initialize k.
//! Maybe and uninitialized are equivalent until the next whole-local write.
use super::*;
use std::collections::VecDeque;

pub(super) fn applicable(f: &Function) -> bool {
    // Limit the dense table to 8 MiB. Sparse move paths remain available.
    f.locals.len().div_ceil(64).saturating_mul(f.blocks.len()) <= 1 << 20
        && f.blocks.iter().all(|block| match &block.terminator {
            Terminator::Evaluate {
                operation,
                destination,
                ..
            } => {
                destination.projections.is_empty()
                    && !matches!(operation, Operation::Move(p) if !p.projections.is_empty())
            }
            _ => true,
        })
}

fn mark(bits: &mut [u64], local: usize) {
    bits[local / 64] |= 1 << (local % 64);
}

fn clear(bits: &mut [u64], local: usize) {
    bits[local / 64] &= !(1 << (local % 64));
}

pub(super) fn errors(f: &Function, flow: &reachability::Flow) -> Vec<(usize, Place)> {
    let words = f.locals.len().div_ceil(64);
    let mut incoming = vec![0u64; words * f.blocks.len()];
    let mut seen = vec![false; f.blocks.len()];
    let mut queued = seen.clone();
    seen[f.entry] = true;
    queued[f.entry] = true;
    let range = |id: usize| id * words..(id + 1) * words;
    for &p in &f.parameters {
        mark(&mut incoming[range(f.entry)], p);
    }
    let mut work = VecDeque::from([f.entry]);
    let mut out = vec![0; words];
    while let Some(id) = work.pop_front() {
        queued[id] = false;
        let term = &f.blocks[id].terminator;
        for &target in &flow.successors[id] {
            out.copy_from_slice(&incoming[range(id)]);
            match term {
                Terminator::EndStorage { locals, .. } => {
                    for &k in locals {
                        clear(&mut out, k);
                    }
                }
                Terminator::Evaluate {
                    operation,
                    destination,
                    next,
                    ..
                } => {
                    // A callee takes ownership before either return edge.
                    if *next == target
                        || matches!(
                            operation,
                            Operation::Call(..)
                                | Operation::CallIndirect(..)
                                | Operation::CallView { .. }
                                | Operation::CallStorage { .. }
                        )
                    {
                        for source in consumed(f, operation) {
                            debug_assert!(source.projections.is_empty());
                            clear(&mut out, source.local);
                        }
                    }
                    if *next == target {
                        mark(&mut out, destination.local);
                    }
                }
                _ => {}
            }
            let old = &mut incoming[range(target)];
            let mut changed = !seen[target];
            if seen[target] {
                for (prior, &new) in old.iter_mut().zip(&out) {
                    changed |= *prior & !new != 0;
                    *prior &= new;
                }
            } else {
                seen[target] = true;
                old.copy_from_slice(&out);
            }
            if changed && !queued[target] {
                queued[target] = true;
                work.push_back(target);
            }
        }
    }
    let mut errors = Vec::new();
    for (id, block) in f.blocks.iter().enumerate() {
        if !seen[id] {
            continue;
        }
        let bits = &incoming[range(id)];
        for place in required_initialized(&block.terminator) {
            if bits[place.local / 64] & (1 << (place.local % 64)) == 0 {
                errors.push((id, place));
            }
        }
    }
    errors
}
