//! Thread a distinct scalar recurrence for each demand at every push.
use super::super::{observer::Observer, ranges};
use super::*;
use crate::hir::{Local, Value};
use crate::mir::{Place, Projection};
use clust_frontend::source::Span;
use clust_semantics::Integer;

#[derive(Clone, Copy, PartialEq, Eq)]
enum State {
    Count,
    Fold(&'static str, u128, I, Option<usize>),
}

pub(super) struct Stream {
    states: Vec<State>,
    pushes: Vec<usize>,
    queries: Vec<(usize, usize, Option<Span>)>,
    checked: bool,
    bounds: Option<ranges::Bounds>,
    inline: Option<observer::Inline>,
}

impl Stream {
    pub(super) fn score(&self, width: usize) -> (usize, usize) {
        let fields = self
            .states
            .iter()
            .filter(|s| matches!(s, State::Fold(_, _, _, Some(_))))
            .count();
        let cost = self.states.len() * (1 + self.pushes.len())
            + fields * self.pushes.len()
            + usize::from(self.inline.is_some())
            + self.states.iter().filter(|s| self.deferred(s)).count() * (1 + 4 * self.pushes.len());
        let traffic = width * (self.pushes.len() + self.queries.len());
        (cost, traffic + 16)
    }

    fn deferred(&self, state: &State) -> bool {
        let State::Fold("+", seed, ty, field) = *state else {
            return false;
        };
        self.checked
            && self
                .bounds
                .as_ref()
                .and_then(|b| b.prefix(field, seed, ty))
                .is_none()
    }

    pub(super) fn explain(&self, out: &mut String, name: &str, root: usize) {
        if !self.checked {
            return;
        }
        for state in &self.states {
            if let State::Fold("+", seed, ty, field) = *state {
                let proof = self
                    .bounds
                    .as_ref()
                    .and_then(|b| Some((b.prefix(field, seed, ty)?, b.trips)));
                if let Some((high, trips)) = proof {
                    writeln!(out,"PURO {name} local {root}: proven checked prefix <= {high}, at most {trips} terms of {ty:?}").unwrap();
                } else {
                    writeln!(out,"PURO {name} local {root}: deferred checked addition, insufficient prefix bound for {ty:?}").unwrap();
                }
            }
        }
    }

    pub(super) fn propose(
        g: &Graph<'_>,
        root: usize,
        sites: &[Site],
        summaries: &[Option<Observer>],
        checks: OverflowChecks,
    ) -> Option<Self> {
        let mut plan = Self {
            states: vec![],
            checked: checks == OverflowChecks::Checked,
            bounds: None,
            pushes: vec![],
            queries: vec![],
            inline: None,
        };
        let at = sites
            .iter()
            .find(|s| g.functions[s.target].name.starts_with("$core_vec.at$"));
        let mut skip = None;
        if let Some(at) = at {
            let len = sites
                .iter()
                .find(|s| g.functions[s.target].name.starts_with("$core_vec.len$"))?;
            let proof = observer::inline(g.f, g.functions, root, len.call, at.call, checks)?;
            let Observer::Fold {
                op,
                initial,
                ty,
                field,
                checked_at: None,
            } = proof.reduction
            else {
                return None;
            };
            plan.states.push(State::Fold(op, initial, ty, field));
            plan.inline = Some(proof);
            skip = Some([at.call, len.call]);
        }
        for s in sites {
            if s.argument != 0 {
                return None;
            }
            if skip.is_some_and(|pair| pair.contains(&s.call)) {
                continue;
            }
            let name = &g.functions[s.target].name;
            let mut site = None;
            let state = if name.starts_with("$core_vec.push$") {
                let (Op::Call(_, args), _) = g.op(s.call)? else {
                    return None;
                };
                if !matches!(args.as_slice(), [_, Operand::Local(_)]) {
                    return None;
                }
                plan.pushes.push(s.call);
                continue;
            } else if name.starts_with("$core_vec.len$") {
                State::Count
            } else if let Some(Observer::Fold {
                op,
                initial,
                ty,
                field,
                checked_at,
            }) = summaries[s.target]
            {
                site = checked_at;
                State::Fold(op, initial, ty, field)
            } else {
                return None;
            };
            let index = plan
                .states
                .iter()
                .position(|a| *a == state)
                .unwrap_or_else(|| {
                    plan.states.push(state);
                    plan.states.len() - 1
                });
            plan.queries.push((s.call, index, site));
        }
        if plan.checked
            && plan
                .states
                .iter()
                .any(|s| matches!(s, State::Fold("+", ..)))
        {
            plan.bounds = ranges::bounds(g.f, &plan.pushes);
        }
        (!plan.pushes.is_empty() && (1..=8).contains(&plan.states.len())).then_some(plan)
    }

    pub(super) fn apply(&self, f: &mut Function, def: usize) {
        let first = f.locals.len();
        let T::Evaluate {
            ref destination, ..
        } = f.blocks[def].terminator
        else {
            unreachable!()
        };
        let root = destination.local;
        for (i, state) in self.states.iter().enumerate() {
            let (ty, seed) = match *state {
                State::Count => (I::Usize, 0),
                State::Fold(_, seed, ty, _) => (ty, seed),
            };
            f.locals.push(Local {
                name: "<PURO stream>".into(),
                ty: Type::Integer(ty),
                mutable: true,
                view: None,
                span: f.blocks[def].span,
            });
            f.cleanup.add_local(f.cleanup.owners[root]);
            insert_after(
                f,
                def,
                Op::Use(Operand::Constant(Value::Integer(Integer::from_bits(
                    ty, seed,
                )))),
                first + i,
            );
        }
        // A projected fold copies only its required scalar at each push.
        // Tuple construction and all field computations keep their order.
        let mut fields = BTreeMap::new();
        for state in &self.states {
            if let State::Fold(_, _, ty, Some(field)) = state {
                fields.entry(*field).or_insert_with(|| {
                    let id = f.locals.len();
                    f.locals.push(Local {
                        name: "<PURO field>".into(),
                        ty: Type::Integer(*ty),
                        mutable: true,
                        view: None,
                        span: f.blocks[def].span,
                    });
                    f.cleanup.add_local(f.cleanup.owners[root]);
                    id
                });
            }
        }
        let mut deferred = BTreeMap::new();
        for (i, state) in self.states.iter().enumerate() {
            if self.deferred(state) {
                let State::Fold(_, _, ty, _) = *state else {
                    unreachable!()
                };
                deferred.insert(i, Pending::new(f, def, root, first + i, ty));
            }
        }
        for block in &mut f.blocks {
            if let T::EndStorage { locals, .. } = &mut block.terminator {
                if locals.contains(&root) {
                    locals.extend(first..f.locals.len());
                }
            }
        }
        if let Some(proof) = &self.inline {
            let T::Goto(next) = f.blocks[proof.entry].terminator else {
                unreachable!()
            };
            let T::Evaluate { unwind, .. } = f.blocks[def].terminator else {
                unreachable!()
            };
            f.blocks[proof.entry].terminator = T::Evaluate {
                operation: Op::Use(Operand::Local(first)),
                destination: Place::local(proof.result),
                next,
                unwind,
            };
        }
        for &b in &self.pushes {
            let T::Evaluate { operation, .. } = &mut f.blocks[b].terminator else {
                unreachable!()
            };
            let Op::Call(_, args) = operation else {
                unreachable!()
            };
            let value = args[1].clone();
            *operation = Op::Use(Operand::Constant(Value::Unit));
            for (i, state) in self.states.iter().enumerate() {
                let (op, right) = match state {
                    State::Count => (
                        "+",
                        Operand::Constant(Value::Integer(Integer::from_bits(I::Usize, 1))),
                    ),
                    State::Fold(op, _, _, Some(field)) => (*op, Operand::Local(fields[field])),
                    State::Fold(op, ..) => (*op, value.clone()),
                };
                if let Some(pending) = deferred.get(&i) {
                    pending.push(f, b, right);
                    continue;
                }
                insert_after(
                    f,
                    b,
                    Op::Binary(op, Operand::Local(first + i), right),
                    first + i,
                );
            }
            // Insertion at the same predecessor prepends to the chain.
            let Operand::Local(local) = value else {
                unreachable!()
            };
            for (&field, &slot) in &fields {
                insert_after(
                    f,
                    b,
                    Op::Copy(Place {
                        local,
                        projections: vec![Projection::Field(field)],
                    }),
                    slot,
                );
            }
        }
        for &(b, i, site) in &self.queries {
            let T::Evaluate { operation, .. } = &mut f.blocks[b].terminator else {
                unreachable!()
            };
            *operation = if let Some(pending) = deferred.get(&i) {
                Op::Binary(
                    "+",
                    Operand::Local(first + i),
                    Operand::Local(pending.value),
                )
            } else {
                Op::Use(Operand::Local(first + i))
            };
            if let Some(span) = site {
                f.blocks[b].span = span;
            }
        }
    }
}

fn insert_after(f: &mut Function, b: usize, operation: Op, local: usize) {
    let id = f.blocks.len();
    let span = f.blocks[b].span;
    let T::Evaluate { next, unwind, .. } = &mut f.blocks[b].terminator else {
        unreachable!()
    };
    let terminator = T::Evaluate {
        operation,
        destination: Place::local(local),
        next: *next,
        unwind: *unwind,
    };
    *next = id;
    f.blocks.push(Block { span, terminator });
}

// A checked unsigned sum delays one addition. The state either contains a
// valid prefix and its last term or the first pair whose sum overflows.
// Freeze that pair until a query actually runs, even across other pushes.
// The query uses the helper's source span and the caller's unwind edge.
struct Pending {
    ty: I,
    acc: usize,
    value: usize,
    room: usize,
    fits: usize,
}

impl Pending {
    fn new(f: &mut Function, def: usize, root: usize, acc: usize, ty: I) -> Self {
        let mut slot = |ty| {
            let id = f.locals.len();
            f.locals.push(Local {
                name: "<PURO checked sum>".into(),
                ty,
                mutable: true,
                view: None,
                span: f.blocks[def].span,
            });
            f.cleanup.add_local(f.cleanup.owners[root]);
            id
        };
        let value = slot(Type::Integer(ty));
        let room = slot(Type::Integer(ty));
        let fits = slot(Type::Bool);
        insert_after(
            f,
            def,
            Op::Use(Operand::Constant(Value::Integer(Integer::from_bits(ty, 0)))),
            value,
        );
        Self {
            ty,
            acc,
            value,
            room,
            fits,
        }
    }

    fn push(&self, f: &mut Function, b: usize, input: Operand) {
        let T::Evaluate { next, .. } = f.blocks[b].terminator else {
            unreachable!()
        };
        let update = f.blocks.len();
        insert_after(
            f,
            b,
            Op::Binary("+", Operand::Local(self.acc), Operand::Local(self.value)),
            self.acc,
        );
        insert_after(f, update, Op::Use(input), self.value);
        let room = f.blocks.len();
        insert_after(
            f,
            b,
            Op::Binary(
                "-",
                Operand::Constant(Value::Integer(Integer::from_bits(self.ty, self.ty.mask()))),
                Operand::Local(self.acc),
            ),
            self.room,
        );
        insert_after(
            f,
            room,
            Op::Binary("<=", Operand::Local(self.value), Operand::Local(self.room)),
            self.fits,
        );
        let branch = f.blocks.len();
        let T::Evaluate { next: target, .. } = &mut f.blocks[room + 1].terminator else {
            unreachable!()
        };
        *target = branch;
        f.blocks.push(Block {
            span: f.blocks[b].span,
            terminator: T::Branch {
                condition: Operand::Local(self.fits),
                yes: update,
                no: next,
            },
        });
    }
}
