//! Backward liveness with distinct successful and panic edges.
use super::*;
use std::collections::BTreeSet;
pub type Locals = BTreeSet<LocalId>;
#[derive(Debug)]
pub struct Liveness {
    pub live_in: Vec<Locals>,
    pub live_out: Vec<Locals>,
}
pub fn liveness(function: &Function) -> Liveness {
    let flow = reachability::analyze(function);
    live_on(function, &flow)
}

// Only predecessors of a changed input set need to be reconsidered. The
// transfer distinguishes normal assignment from its unwind edge.
pub(super) fn live_on(function: &Function, flow: &reachability::Flow) -> Liveness {
    let count = function.blocks.len();
    let mut input = vec![Locals::new(); count];
    let mut output = input.clone();
    let mut readers = vec![vec![]; count];
    let mut queued = flow.reachable.clone();
    let mut work = std::collections::VecDeque::new();
    for id in (0..count).rev().filter(|&i| flow.reachable[i]) {
        work.push_back(id);
        for &next in &flow.successors[id] {
            readers[next].push(id);
        }
    }
    while let Some(id) = work.pop_front() {
        queued[id] = false;
        let term = &function.blocks[id].terminator;
        let mut live = Locals::new();
        for &next in &flow.successors[id] {
            live.extend(&input[next]);
        }
        output[id].clone_from(&live);
        match term {
            Terminator::Evaluate {
                destination,
                unwind,
                ..
            } if destination.projections.is_empty() => {
                let k = destination.local;
                if function.drop_reads.contains(&k) {
                    live.insert(k);
                } else if !input[*unwind].contains(&k) {
                    live.remove(&k);
                }
            }
            Terminator::EndStorage { locals, .. } => {
                for &k in locals {
                    if function.drop_reads.contains(&k) {
                        live.insert(k);
                    } else {
                        live.remove(&k);
                    }
                }
            }
            _ => {}
        }
        live.extend(uses(term));
        if live != input[id] {
            input[id] = live;
            for &prior in &readers[id] {
                if !queued[prior] {
                    work.push_back(prior);
                    queued[prior] = true;
                }
            }
        }
    }
    Liveness {
        live_in: input,
        live_out: output,
    }
}

pub fn uses(terminator: &Terminator) -> Locals {
    let mut result = Locals::new();
    match terminator {
        Terminator::Evaluate {
            operation,
            destination,
            ..
        } => {
            if !destination.projections.is_empty() {
                place_uses(destination, &mut result);
            }
            match operation {
                Operation::Identity(a, b) => {
                    place_uses(a, &mut result);
                    place_uses(b, &mut result);
                }
                Operation::TagPlace(place)
                | Operation::Borrow(place)
                | Operation::CapturePlace(place)
                | Operation::LoadView(place)
                | Operation::StoreView(place)
                | Operation::Copy(place)
                | Operation::Move(place) => place_uses(place, &mut result),
                Operation::AllocateClass(_) => {}
                Operation::CompleteClass(value)
                | Operation::Use(value)
                | Operation::Unary(_, value)
                | Operation::Cast(value, _)
                | Operation::Tag(value) => operand_uses(value, &mut result),
                Operation::Binary(_, a, b) => {
                    operand_uses(a, &mut result);
                    operand_uses(b, &mut result);
                }
                Operation::CallIndirect(callee, values, _) => {
                    operand_uses(callee, &mut result);
                    for value in values {
                        operand_uses(value, &mut result);
                    }
                }
                Operation::StorageView {
                    arguments: values, ..
                }
                | Operation::Aggregate(values)
                | Operation::Enum(_, values)
                | Operation::Call(_, values)
                | Operation::Spawn(_, values)
                | Operation::CallStorage {
                    arguments: values, ..
                }
                | Operation::CallView {
                    arguments: values, ..
                } => {
                    for value in values {
                        operand_uses(value, &mut result);
                    }
                }
            }
        }
        Terminator::CheckPlace { place, .. } => place_uses(place, &mut result),
        Terminator::Branch { condition, .. } | Terminator::Return(condition) => {
            operand_uses(condition, &mut result)
        }
        _ => (),
    }
    result
}
fn operand_uses(value: &Operand, output: &mut Locals) {
    match value {
        Operand::Local(local) => {
            output.insert(*local);
        }
        Operand::Address(place) => place_uses(place, output),
        _ => (),
    }
}
fn place_uses(place: &Place, output: &mut Locals) {
    output.insert(place.local);
    for projection in &place.projections {
        if let Projection::Index(local) = projection {
            output.insert(*local);
        }
    }
}

mod initialization;
mod roots;
pub use self::initialization::consumed;
pub use self::initialization::initialization_errors;
pub use self::initialization::place_initialization_errors;
pub use self::initialization::required_initialized;
