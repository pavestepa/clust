//! Field effects on borrowed parameters. Resolve local aliases with COLI,
//! then compose callee paths with each actual argument's origin. Unknown
//! suffixes and excessive recursive expansion pin the affected parameter.
use super::{
    calls, provenance, Function, Operand, Operation as Op, Place, Program, Projection,
    Terminator as T, Type,
};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum Effect {
    Read,
    Write,
    Return,
    Retain,
    Identity,
    Unknown,
}

const LIMIT: usize = 128;
const DEPTH: usize = 8;
type Path = Vec<usize>;
pub(crate) type Summary = BTreeMap<usize, BTreeSet<(Effect, Path)>>;

fn record(summary: &mut Summary, param: usize, effect: Effect, path: Path) {
    let set = summary.entry(param).or_default();
    if effect == Effect::Unknown || path.len() > DEPTH || set.len() >= LIMIT {
        set.clear();
        set.insert((Effect::Unknown, vec![]));
    } else if !set.contains(&(Effect::Unknown, vec![])) {
        set.insert((effect, path));
    }
}

struct Link {
    param: usize,
    prefix: Path,
    target: usize,
    argument: usize,
}

#[derive(Default)]
struct Local {
    direct: Summary,
    links: Vec<Link>,
}

fn tracked(f: &Function, k: usize) -> bool {
    f.locals[k].view.is_some()
        && f.vector_element(k).is_none()
        && matches!(
            f.locals[k].ty,
            Type::Class { .. } | Type::Tuple(_) | Type::Record { .. }
        )
}

fn scan(f: &Function, suspends: bool) -> Local {
    use Effect::*;
    let mut local = Local::default();
    let roots: BTreeMap<_, _> = f
        .parameters
        .iter()
        .enumerate()
        .filter_map(|(pos, &p)| tracked(f, p).then_some((p, pos)))
        .collect();
    if roots.is_empty() {
        return local;
    }
    if suspends
        || f.foreign_import.is_some()
        || f.c_export.is_some()
        || f.name.starts_with('$')
        || f.blocks.len() > 2048
        || f.locals.len() > 4096
    {
        for &pos in roots.values() {
            record(&mut local.direct, pos, Unknown, vec![]);
        }
        return local;
    }
    let origins = provenance(f);
    for (pc, block) in f.blocks.iter().enumerate() {
        let mut observe = |p: &Place, effect: Effect, call: Option<(usize, usize)>| {
            for origin in origins.places(pc, p) {
                let Some(&pos) = roots.get(&origin.local) else {
                    continue;
                };
                let Some(path) = origin
                    .projections
                    .iter()
                    .map(|projection| match projection {
                        Projection::Field(i) => Some(*i),
                        _ => None,
                    })
                    .collect::<Option<Path>>()
                else {
                    record(&mut local.direct, pos, Unknown, vec![]);
                    continue;
                };
                if let Some((target, argument)) = call {
                    local.links.push(Link {
                        param: pos,
                        prefix: path,
                        target,
                        argument,
                    });
                } else {
                    record(&mut local.direct, pos, effect, path);
                }
            }
        };
        let (op, dst) = match &block.terminator {
            T::Return(Operand::Address(p)) => {
                observe(p, Return, None);
                continue;
            }
            T::Evaluate {
                operation,
                destination,
                ..
            } => (operation, destination),
            _ => continue,
        };
        if !dst.projections.is_empty() {
            observe(dst, Write, None);
        }
        match op {
            Op::Copy(p) => observe(p, Read, None),
            Op::Move(p) => observe(p, Retain, None),
            Op::Identity(a, b) => {
                observe(a, Identity, None);
                observe(b, Identity, None);
            }
            // CapturePlace fixes an assignment target. Provenance resolves
            // later writes through it just as it resolves a local borrow.
            Op::StoreView(p) | Op::LoadView(p) => observe(p, Retain, None),
            Op::Call(to, args)
            | Op::CallView {
                function: to,
                arguments: args,
                ..
            } => {
                for (i, arg) in args.iter().enumerate() {
                    if let Operand::Address(p) = arg {
                        observe(p, Unknown, Some((*to, i)));
                    }
                }
            }
            Op::CallIndirect(_, args, _)
            | Op::Spawn(_, args)
            | Op::StorageView {
                arguments: args, ..
            }
            | Op::CallStorage {
                arguments: args, ..
            }
            | Op::Aggregate(args)
            | Op::Enum(_, args) => {
                for arg in args {
                    if let Operand::Address(p) = arg {
                        observe(p, Retain, None);
                    }
                }
            }
            Op::Unary(_, Operand::Address(p))
            | Op::Use(Operand::Address(p))
            | Op::Cast(Operand::Address(p), _) => observe(p, Unknown, None),
            Op::TagPlace(p) => observe(p, Read, None),
            _ => (),
        }
    }
    local
}

// The sparse domain describes fields reached via loans. By-value copies
// require a separate check of all their uses before changing a layout.
pub(crate) fn infer(program: &Program, effects: &[bool]) -> Option<Vec<Summary>> {
    let facts: Vec<_> = program
        .functions
        .iter()
        .zip(effects)
        .map(|(f, &s)| scan(f, s))
        .collect();
    let edges: Vec<_> = facts
        .iter()
        .map(|f| f.links.iter().map(|e| e.target).collect())
        .collect();
    let mut result = vec![Summary::new(); facts.len()];
    calls::solve(&edges, &mut result, 128, |id, previous| {
        let mut next = facts[id].direct.clone();
        for link in &facts[id].links {
            let f = &program.functions[link.target];
            if !f
                .parameters
                .get(link.argument)
                .is_some_and(|&p| tracked(f, p))
            {
                record(&mut next, link.param, Effect::Unknown, vec![]);
                continue;
            }
            if let Some(uses) = previous[link.target].get(&link.argument) {
                for (effect, path) in uses {
                    // A returned loan is local to this call. Its subsequent
                    // uses and any further return were resolved by COLI above.
                    if *effect == Effect::Return {
                        continue;
                    }
                    let mut full = link.prefix.clone();
                    full.extend_from_slice(path);
                    record(&mut next, link.param, *effect, full);
                }
            }
        }
        next
    })
    .ok()?;
    Some(result)
}
