//! Effects on borrowed parameter targets, including aliases and recursive calls.
//! A field write cannot replace its containing target. Rebinding a view changes
//! only the local pointer and therefore has no target-write effect.
use super::{borrow_check, loans::Access, *};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct TargetEffects {
    pub replace: bool,
    pub write_fields: bool,
}
impl TargetEffects {
    fn include(&mut self, other: Self) {
        self.replace |= other.replace;
        self.write_fields |= other.write_fields;
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Summary {
    /// Indexed by parameter position, never by local id.
    pub parameters: Vec<TargetEffects>,
}

pub fn infer(program: &Program) -> Vec<Summary> {
    infer_from(program, 0..program.functions.len())
}

// Only callees reachable from a requested summary can affect it. The
// traversal includes indirect targets and all recursive edges. Unknown
// indirect calls are handled conservatively by the transfer below.
pub(crate) fn infer_from(
    program: &Program,
    roots: impl IntoIterator<Item = usize>,
) -> Vec<Summary> {
    let mut work: Vec<_> = roots.into_iter().collect();
    let mut needed = vec![false; program.functions.len()];
    let mut edges = vec![Vec::new(); program.functions.len()];
    while let Some(id) = work.pop() {
        if std::mem::replace(&mut needed[id], true) {
            continue;
        }
        edges[id] = calls::callees(&program.functions[id]);
        work.extend_from_slice(&edges[id]);
    }
    let provenance: Vec<_> = program
        .functions
        .iter()
        .enumerate()
        .map(|(id, f)| {
            (needed[id] && f.parameters.iter().any(|&p| f.locals[p].view.is_some()))
                .then(|| borrow_check::provenance(f))
        })
        .collect();
    let mut summaries: Vec<_> = program
        .functions
        .iter()
        .map(|f| Summary {
            parameters: vec![TargetEffects::default(); f.parameters.len()],
        })
        .collect();
    // Two monotone bits per parameter and one final round to confirm
    // convergence. Acyclic functions consume none of this budget.
    let bits = summaries
        .iter()
        .map(|s| 2 * s.parameters.len())
        .sum::<usize>();
    calls::solve(&edges, &mut summaries, bits + 1, |id, current| {
        let Some(facts) = &provenance[id] else {
            return current[id].clone();
        };
        analyze(&program.functions[id], facts, current)
    })
    .expect("monotone target effects exceeded their finite height");
    summaries
}

fn analyze(
    function: &Function,
    facts: &borrow_check::Provenance,
    summaries: &[Summary],
) -> Summary {
    let mut summary = Summary {
        parameters: vec![TargetEffects::default(); function.parameters.len()],
    };
    for (block_id, block) in function.blocks.iter().enumerate() {
        if !facts.reachable(block_id) {
            continue;
        }
        let Terminator::Evaluate {
            operation,
            destination,
            ..
        } = &block.terminator
        else {
            continue;
        };
        let mut record = |place: &Place, effect: TargetEffects| {
            for origin in facts.places(block_id, place) {
                let Some(position) = function.parameters.iter().position(|p| *p == origin.local)
                else {
                    continue;
                };
                if function.locals[origin.local].view.is_none() {
                    continue;
                }
                let projected = !origin.projections.is_empty();
                summary.parameters[position].include(TargetEffects {
                    replace: effect.replace && !projected,
                    write_fields: effect.write_fields || (effect.replace && projected),
                });
            }
        };
        // Empty view destinations initialize/rebind the view itself.
        if !destination.projections.is_empty() {
            record(
                destination,
                TargetEffects {
                    replace: true,
                    write_fields: false,
                },
            );
        }
        match operation {
            Operation::Unary("raw_addr_mut", Operand::Address(place)) => record(
                place,
                TargetEffects {
                    replace: true,
                    write_fields: false,
                },
            ),
            Operation::Call(callee, arguments)
            | Operation::CallStorage {
                function: callee,
                arguments,
                ..
            }
            | Operation::CallView {
                function: callee,
                arguments,
                ..
            } => {
                for (position, argument) in arguments.iter().enumerate() {
                    if let Operand::Address(place) = argument {
                        record(place, summaries[*callee].parameters[position]);
                    }
                }
            }
            Operation::CallIndirect(_, arguments, contract) => {
                if !contract.targets.is_empty() {
                    for callee in &contract.targets {
                        for (position, argument) in arguments.iter().enumerate() {
                            if let Operand::Address(place) = argument {
                                record(place, summaries[*callee].parameters[position])
                            }
                        }
                    }
                    continue;
                }
                for argument in arguments {
                    if let Operand::Address(place) = argument {
                        let mutable = function.locals[place.local]
                            .view
                            .map_or(function.locals[place.local].mutable, |a| {
                                a == Access::Mutable
                            });
                        if mutable {
                            record(
                                place,
                                TargetEffects {
                                    replace: true,
                                    write_fields: true,
                                },
                            );
                        }
                    }
                }
            }
            _ => {}
        }
    }
    summary
}

/// A finalizing target permits field writes but cannot start another lifetime.
/// Callers must use the summary of the actual selected entry specialization.
pub fn permits_finalizing(summary: &Summary, parameter: usize) -> bool {
    summary
        .parameters
        .get(parameter)
        .is_some_and(|effect| !effect.replace)
}
