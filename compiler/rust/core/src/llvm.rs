//! Direct LLVM emission for synchronous scalar MIR.
mod body;
mod bytes;
mod cleanup;
mod effects;
mod foreign;
mod frame;
mod glue;
mod layout;
mod operations;
mod output;
mod p8;
mod p9;
mod pool;
mod reductions;
mod shared;
mod string;
mod vector;
mod vector_reads;
mod weak;
use crate::hir::{Local, Type, Value};
use crate::mir::{self, Function, Operand, Operation, Terminator};
use body::Body;
use clust_semantics::OverflowChecks;
use std::fmt::Write;

fn llvm_type(ty: &Type) -> Result<String, String> {
    match ty {
        Type::StoredView(_) | Type::Task(_) => Ok("ptr".into()),
        Type::Array(element, count) => Ok(format!("[{count} x {}]", llvm_type(element)?)),
        Type::Enum { variants, .. } => {
            let mut fields = vec!["i32".to_owned()];
            for variant in variants {
                fields.push(llvm_type(&Type::Tuple(variant.fields.clone()))?);
            }
            Ok(format!("{{ {} }}", fields.join(", ")))
        }
        Type::Record { fields, .. } => {
            let fields = fields
                .iter()
                .map(|f| llvm_type(&f.ty))
                .collect::<Result<Vec<_>, _>>()?;
            Ok(format!("{{ {} }}", fields.join(", ")))
        }
        Type::Tuple(fields) => {
            let fields = fields
                .iter()
                .map(llvm_type)
                .collect::<Result<Vec<_>, _>>()?;
            Ok(format!("{{ {} }}", fields.join(", ")))
        }
        Type::Integer(i) => Ok(format!("i{}", i.bits())),
        ty if vector::is_vector(ty) => Ok(vector::LAYOUT.into()),
        ty if string::is_string(ty) => Ok("{ ptr, i64 }".into()),
        Type::Class { .. } => Ok(format!(
            "%class.{}",
            ty.class_key()
                .bytes()
                .map(|b| format!("{b:02x}"))
                .collect::<String>()
        )),
        Type::Function { .. } => Ok("ptr".into()),
        Type::Str => Ok("{ ptr, i64 }".into()),
        Type::Bool => Ok("i1".into()),
        Type::Char => Ok("i32".into()),
        Type::F32 => Ok("float".into()),
        Type::F64 => Ok("double".into()),
        Type::Unit => Ok("i8".into()),
        _ => Err(format!("LLVM scalar lowering cannot represent {ty:?}")),
    }
}

/// Size in bytes of a plain value whose layout has no padding questions:
/// scalars and arrays and tuples of them.
fn plain_bytes(ty: &Type) -> Option<u64> {
    match ty {
        Type::Integer(i) => Some(u64::from(i.bits()) / 8),
        Type::Bool | Type::Unit => Some(1),
        Type::Char | Type::F32 => Some(4),
        Type::F64 => Some(8),
        Type::Array(element, count) => plain_bytes(element)?.checked_mul(*count),
        // Heterogeneous fields can introduce internal and tail padding.
        // Leave those aggregates to LLVM's typed load/store layout.
        Type::Tuple(fields) if fields.iter().all(|field| Some(field) == fields.first()) => {
            plain_bytes(fields.first()?)?.checked_mul(fields.len() as u64)
        }
        _ => None,
    }
}

/// Read-only value parameters larger than two machine words are passed as a
/// `noalias readonly` pointer to the caller's argument temporary instead of
/// as one large LLVM value. The temporary is a fresh copy that nothing else
/// can reach during the call.
fn by_reference(ty: &Type) -> Option<u64> {
    matches!(ty, Type::Array(..) | Type::Tuple(..))
        .then(|| plain_bytes(ty))
        .flatten()
        .filter(|bytes| *bytes > 16)
}

fn parameter_by_reference(local: &Local) -> Option<u64> {
    local
        .view
        .is_none()
        .then(|| by_reference(&local.ty))
        .flatten()
}

/// Large read-only parameters that a callee changes in place. A function
/// that promotes such a parameter (`var xs;`) writes the caller's argument
/// temporary instead of copying it again; the temporary is fresh and dead
/// after the call. Functions reached indirectly keep the read-only ABI.
fn in_place_parameters(
    program: &mir::Program,
    effects: &[bool],
) -> Vec<std::collections::BTreeSet<usize>> {
    let indirect = mir::copy_in_out::indirect_targets(program);
    let mut result: Vec<_> = program
        .functions
        .iter()
        .enumerate()
        .map(|(id, f)| {
            if indirect[id] || effects[id] || f.c_export.is_some() || f.foreign_import.is_some() {
                return Default::default();
            }
            reference_aliases(f, &[], None).in_place
        })
        .collect();
    if result.iter().all(|parameters| parameters.is_empty()) {
        return result;
    }
    // Every direct caller must pass a local that is dead after the call.
    for f in &program.functions {
        let live = mir::dataflow::liveness(f);
        for block in &f.blocks {
            let Terminator::Evaluate {
                operation: Operation::Call(target, arguments),
                next,
                unwind,
                ..
            } = &block.terminator
            else {
                continue;
            };
            let callee = &program.functions[*target];
            for (index, parameter) in callee.parameters.iter().enumerate() {
                if !result[*target].contains(parameter) {
                    continue;
                }
                let dead = matches!(arguments.get(index), Some(Operand::Local(local))
                    if f.locals[*local].view.is_none()
                        && !live.live_in[*next].contains(local)
                        && !live.live_in[*unwind].contains(local));
                if !dead {
                    result[*target].remove(parameter);
                }
            }
        }
    }
    result
}

/// How the body of a non-resumable function addresses its large values.
#[derive(Default)]
struct Aliases {
    /// Locals that use another pointer instead of their own slot, with the
    /// block whose copy becomes unnecessary.
    map: std::collections::BTreeMap<usize, (String, Option<usize>)>,
    /// By-reference parameters written in place.
    in_place: std::collections::BTreeSet<usize>,
}

/// Locals that can use the memory of a by-reference parameter or of a dead
/// source directly:
///
/// - the parameter itself and the immutable locals initialized once by
///   copying it, such as the binding of the parameter's name;
/// - one mutable local initialized from the parameter (a promotion such as
///   `var xs;`) when no other alias of the parameter is used afterwards; the
///   parameter is then written in place;
/// - an argument temporary copied from a local that is dead after the call
///   and untouched until it (the copy becomes a move).
///
/// `calls` gives the callees and their in-place parameters; without it the
/// argument moves are not computed.
fn reference_aliases(
    f: &Function,
    owners: &[(usize, usize)],
    calls: Option<(&[Function], &[std::collections::BTreeSet<usize>])>,
) -> Aliases {
    let mut aliases = std::collections::BTreeMap::<usize, (usize, Option<usize>)>::new();
    for &p in &f.parameters {
        if !f.locals[p].mutable && parameter_by_reference(&f.locals[p]).is_some() {
            aliases.insert(p, (p, None));
        }
    }
    // Only large by-reference parameters or arguments can be promoted.
    if aliases.is_empty() && calls.is_none_or(|(functions,_)| !f.blocks.iter().any(|b| {
        matches!(&b.terminator, Terminator::Evaluate {operation: Operation::Call(id,_), ..}
          if functions[*id].parameters.iter().any(|&p| parameter_by_reference(&functions[*id].locals[p]).is_some()))
    })) {
        return Aliases::default();
    }
    let mut assignments = vec![0usize; f.locals.len()];
    let mut whole = vec![0usize; f.locals.len()];
    let mut borrowed = std::collections::BTreeSet::new();
    // Arguments that a callee writes in place need their own memory.
    let mut written_arguments = std::collections::BTreeSet::new();
    for block in &f.blocks {
        if let Terminator::Evaluate {
            operation,
            destination,
            ..
        } = &block.terminator
        {
            assignments[destination.local] += 1;
            if destination.projections.is_empty() {
                whole[destination.local] += 1;
            }
            borrowed.extend(borrowed_roots(operation));
            if let (Operation::Call(target, arguments), Some((functions, in_place))) =
                (operation, calls)
            {
                for (argument, parameter) in arguments.iter().zip(&functions[*target].parameters) {
                    if let Operand::Local(local) = argument {
                        if in_place[*target].contains(parameter) {
                            written_arguments.insert(*local);
                        }
                    }
                }
            }
        }
    }
    let copy_source = |operation: &Operation| match operation {
        Operation::Copy(place) | Operation::Move(place) if place.projections.is_empty() => {
            Some(place.local)
        }
        Operation::Use(Operand::Local(local)) => Some(*local),
        _ => None,
    };
    loop {
        let mut changed = false;
        for (n, block) in f.blocks.iter().enumerate() {
            let Terminator::Evaluate {
                operation,
                destination,
                ..
            } = &block.terminator
            else {
                continue;
            };
            let Some(source) = copy_source(operation) else {
                continue;
            };
            let target = &f.locals[destination.local];
            let Some(&(root, _)) = aliases.get(&source) else {
                continue;
            };
            // A mutable temporary qualifies when nothing can write it after
            // its single initialization: it is never borrowed.
            if destination.projections.is_empty()
                && !aliases.contains_key(&destination.local)
                && (!target.mutable || !borrowed.contains(&destination.local))
                && target.view.is_none()
                && target.ty == f.locals[source].ty
                && assignments[destination.local] == 1
                && !f.parameters.contains(&destination.local)
                && !owners.iter().any(|(owner, _)| *owner == destination.local)
                && !written_arguments.contains(&destination.local)
            {
                aliases.insert(destination.local, (root, Some(n)));
                changed = true;
            }
        }
        if !changed {
            break;
        }
    }
    let mut result = Aliases::default();
    let live = mir::dataflow::liveness(f);
    // Promotion: the last user of a parameter's value takes its memory.
    for (n, block) in f.blocks.iter().enumerate() {
        let Terminator::Evaluate {
            operation,
            destination,
            next,
            ..
        } = &block.terminator
        else {
            continue;
        };
        let Some(source) = copy_source(operation) else {
            continue;
        };
        let Some(&(root, _)) = aliases.get(&source) else {
            continue;
        };
        let target = &f.locals[destination.local];
        if destination.projections.is_empty()
            && target.mutable
            && target.view.is_none()
            && target.ty == f.locals[source].ty
            && !aliases.contains_key(&destination.local)
            && whole[destination.local] == 1
            && !borrowed.contains(&destination.local)
            && !f.parameters.contains(&destination.local)
            && !owners.iter().any(|(owner, _)| *owner == destination.local)
            && !written_arguments.contains(&destination.local)
            && !result.in_place.contains(&root)
            && !aliases
                .iter()
                .any(|(local, (r, _))| *r == root && live.live_in[*next].contains(local))
        {
            result.in_place.insert(root);
            result
                .map
                .insert(destination.local, (format!("%a{root}"), Some(n)));
        }
    }
    for (local, (root, block)) in aliases {
        result.map.insert(local, (format!("%a{root}"), block));
    }
    let Some((functions, _)) = calls else {
        return result;
    };
    // Moves: an argument temporary copied from a dead local uses its memory.
    let mut uses = vec![0usize; f.locals.len()];
    for block in &f.blocks {
        for local in mir::dataflow::uses(&block.terminator) {
            uses[local] += 1;
        }
    }
    for (call, block) in f.blocks.iter().enumerate() {
        let Terminator::Evaluate {
            operation: Operation::Call(target, arguments),
            next,
            unwind,
            ..
        } = &block.terminator
        else {
            continue;
        };
        let callee = &functions[*target];
        for (argument, parameter) in arguments.iter().zip(&callee.parameters) {
            let Operand::Local(temporary) = argument else {
                continue;
            };
            if parameter_by_reference(&callee.locals[*parameter]).is_none()
                || result.map.contains_key(temporary)
                || whole[*temporary] != 1
                || assignments[*temporary] != 1
                || uses[*temporary] != 1
                || borrowed.contains(temporary)
            {
                continue;
            }
            let Some(definition) = f.blocks.iter().position(|b| {
                matches!(&b.terminator, Terminator::Evaluate { destination, .. }
                    if destination.local == *temporary)
            }) else {
                continue;
            };
            let Terminator::Evaluate {
                operation,
                next: after,
                ..
            } = &f.blocks[definition].terminator
            else {
                continue;
            };
            let Some(source) = copy_source(operation) else {
                continue;
            };
            let local = &f.locals[source];
            if source == *temporary
                || result.map.contains_key(&source)
                || f.parameters.contains(&source)
                || local.view.is_some()
                || local.ty != f.locals[*temporary].ty
                || borrowed.contains(&source)
                || owners.iter().any(|(owner, _)| *owner == source)
                || live.live_in[*next].contains(&source)
                || live.live_in[*unwind].contains(&source)
            {
                continue;
            }
            // Nothing between the copy and the call may touch the source.
            let mut current = *after;
            let mut clear = false;
            for _ in 0..64 {
                if current == call {
                    clear = true;
                    break;
                }
                let terminator = &f.blocks[current].terminator;
                if mir::dataflow::uses(terminator).contains(&source) {
                    break;
                }
                current = match terminator {
                    Terminator::Evaluate {
                        destination, next, ..
                    } if destination.local != source => *next,
                    Terminator::Goto(next) => *next,
                    _ => break,
                };
            }
            if clear {
                result
                    .map
                    .insert(*temporary, (format!("%l{source}"), Some(definition)));
            }
        }
    }
    result
}

fn borrowed_roots(operation: &Operation) -> Vec<usize> {
    let operands: &[Operand] = match operation {
        Operation::Borrow(place) | Operation::CapturePlace(place) | Operation::StoreView(place) => {
            return vec![place.local]
        }
        Operation::Identity(a, b) => return vec![a.local, b.local],
        Operation::CompleteClass(value)
        | Operation::Use(value)
        | Operation::Unary(_, value)
        | Operation::Cast(value, _)
        | Operation::Tag(value) => std::slice::from_ref(value),
        Operation::Binary(_, a, b) => {
            return [a, b]
                .into_iter()
                .filter_map(|v| match v {
                    Operand::Address(place) => Some(place.local),
                    _ => None,
                })
                .collect()
        }
        Operation::CallIndirect(callee, values, _) => {
            let mut roots = borrowed_roots(&Operation::Use(callee.clone()));
            roots.extend(values.iter().filter_map(|v| match v {
                Operand::Address(place) => Some(place.local),
                _ => None,
            }));
            return roots;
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
        } => values,
        _ => &[],
    };
    operands
        .iter()
        .filter_map(|v| match v {
            Operand::Address(place) => Some(place.local),
            _ => None,
        })
        .collect()
}

/// Whether another alias may write memory reachable from a value of this
/// type while a borrow of it is live: weak-registry state and the planned
/// `core.cell` types. Such borrows get no `noalias` or `readonly`.
fn shared_writes(
    ty: &Type,
    classes: &crate::hir::Classes,
    weak: &weak::Targets,
    depth: usize,
) -> bool {
    if depth > 16 {
        return true;
    }
    match ty {
        Type::Class { .. } => {
            let key = ty.class_key();
            weak.contains_key(&key)
                || key.starts_with("core.cell.")
                || key.contains("$core_cell")
                || classes.get(&key).is_none_or(|class| {
                    class
                        .fields
                        .iter()
                        .any(|field| shared_writes(&field.ty, classes, weak, depth + 1))
                })
        }
        Type::Tuple(fields) => fields
            .iter()
            .any(|t| shared_writes(t, classes, weak, depth + 1)),
        Type::Array(element, _) => shared_writes(element, classes, weak, depth + 1),
        Type::Record { fields, .. } => fields
            .iter()
            .any(|field| shared_writes(&field.ty, classes, weak, depth + 1)),
        Type::Enum { variants, .. } => variants.iter().any(|v| {
            v.fields
                .iter()
                .any(|t| shared_writes(t, classes, weak, depth + 1))
        }),
        Type::Pointer { .. } | Type::StoredView(_) | Type::Function { .. } => true,
        _ => false,
    }
}

fn plain_field(ty: &Type) -> bool {
    match ty {
        Type::Enum { variants, .. } => variants.iter().all(|v| v.fields.iter().all(plain_field)),
        Type::Tuple(fields) => fields.iter().all(plain_field),
        Type::Array(element, _) => plain_field(element),
        Type::StoredView(_)
        | Type::Integer(_)
        | Type::Bool
        | Type::Char
        | Type::Str
        | Type::Unit
        | Type::F32
        | Type::F64 => true,
        _ => false,
    }
}

fn zero_sized_field(ty: &Type) -> bool {
    match ty {
        Type::Tuple(fields) => fields.iter().all(zero_sized_field),
        Type::Array(element, count) => *count == 0 || zero_sized_field(element),
        _ => false,
    }
}

fn slot_type(local: &Local) -> Result<String, String> {
    let ty = llvm_type(&local.ty)?;
    Ok(if local.view.is_some() {
        "ptr".into()
    } else {
        ty
    })
}

pub fn emit(program: &mir::Program, checks: OverflowChecks) -> Result<String, String> {
    Ok(emit_module(program, checks, &[])?.ir)
}

pub struct Module {
    pub ir: String,
    pub runtime: bool,
    pub libraries: std::collections::BTreeSet<String>,
}

pub fn emit_module(
    program: &mir::Program,
    checks: OverflowChecks,
    sources: &[clust_frontend::source::Source],
) -> Result<Module, String> {
    emit_baseline(Input::Raw(program), checks, sources)
}

/// The default path for compiler-owned, verified MIR. Raw MIR entry points
/// verify their input independently and never manufacture a COLI proof.
pub fn emit_verified(
    verified: &mir::verify::Verified,
    checks: OverflowChecks,
    sources: &[clust_frontend::source::Source],
) -> Result<Module, String> {
    crate::puro::PhysicalPlan::build(verified, checks, crate::puro::Mode::default(), false)
        .emit(sources)
}

pub(crate) enum Input<'a> {
    Raw(&'a mir::Program),
    Verified(&'a mir::verify::Verified),
}

pub(crate) fn emit_baseline(
    input: Input<'_>,
    checks: OverflowChecks,
    sources: &[clust_frontend::source::Source],
) -> Result<Module, String> {
    emit_planned(
        input,
        checks,
        sources,
        &Default::default(),
        &Default::default(),
        false,
        &Default::default(),
    )
}

pub(crate) fn emit_planned(
    input: Input<'_>,
    checks: OverflowChecks,
    sources: &[clust_frontend::source::Source],
    planned: &crate::puro::CodegenHints,
    bytes: &std::collections::BTreeMap<usize, crate::puro::BytePlan>,
    embed_children: bool,
    storage: &crate::puro::regions::Layouts,
) -> Result<Module, String> {
    let mut times = mir::Timings::start();
    let original = match input {
        Input::Raw(p) => p,
        Input::Verified(v) => v.program(),
    };
    let aliased = mir::exclusivity::aliased_callees(original);
    let unchanged = matches!(input,Input::Verified(v) if v.unchanged_for_llvm());
    let lowered;
    let program = if unchanged {
        original
    } else {
        let guards = mir::exclusivity::insert_checks(original);
        times.mark("LLVM exclusivity");
        lowered = mir::copy_in_out::apply(&guards);
        times.mark("LLVM value ABI");
        &lowered
    };
    let effects = mir::suspension::infer(program);
    let in_place = in_place_parameters(program, &effects);
    let cold = planned.bootstrap.then(|| p9::cold_functions(program));
    let mut runtime = false;
    let mut libraries = std::collections::BTreeSet::new();
    times.mark("LLVM parameter planning");
    if !unchanged {
        mir::verify::verify(program).map_err(|d| format!("{}: {}", d.code, d.message))?;
        times.mark("LLVM verification");
    } else {
        times.mark("LLVM reused verification");
    }
    if !crate::puro::regions::validate(program, &effects, storage) {
        return Err("invalid PURO storage plan after ABI lowering".into());
    }
    // Connect actual call sites only after copy-in/out and guard insertion.
    let placed;
    let storage = if planned.placements {
        placed = crate::puro::regions::place(program, &effects, storage, planned.explain);
        &placed
    } else {
        storage
    };
    // Recompute storage after ABI lowering, which can add scalar locals.
    let frames = embed_children.then(|| crate::puro::frames::select(program, &effects));
    let runtime_entry = if frames
        .as_ref()
        .is_some_and(|plans| plans.iter().any(|plan| plan.words != 0))
    {
        "clust_runtime_root_v2"
    } else {
        "clust_runtime_root_v1"
    };
    let no_fault = effects::no_fault(program, &effects, checks);
    let worker_phases = if effects.iter().any(|&v| v) {
        let safe = mir::suspension::movable_tasks(program, &effects);
        mir::suspension::worker_phases(program, &safe)
    } else {
        Vec::new()
    };
    let exports = program.functions.iter().any(|f| f.c_export.is_some());
    if exports && program.main.is_some() {
        return Err("combined executable and C exports require separate fault conventions".into());
    }
    let mut module = String::from("declare void @abort() noreturn\n");
    module.push_str(
        "@clust.fault_site = internal thread_local global ptr null\n\
define internal void @clust.fault(ptr %site) cold noinline {\n\
  %old = load ptr, ptr @clust.fault_site\n\
  %first = icmp eq ptr %old, null\n\
  br i1 %first, label %store, label %done\n\
store:\n\
  store ptr %site, ptr @clust.fault_site\n\
  br label %done\n\
done:\n\
  ret void\n\
}\n",
    );
    // Fault sites: the first fault of a thread records a pointer to its
    // site constant; `main` formats the message only when it reports.
    // Each site is its own constant, so sites of removed code disappear.
    let mut sites: Vec<Option<(String, usize, usize, String)>> = Vec::new();
    let weak_targets = weak::targets(program);
    let identities = if planned.placements && !weak_targets.is_empty() {
        mir::objects::stack_identities(program, &effects, &weak_targets, planned.explain)
    } else {
        Default::default()
    };
    let mut weak_destructors = std::collections::BTreeSet::new();
    if !weak_targets.is_empty() {
        module.push_str(include_str!("llvm/weak_registry.ll"));
    }
    let mut glue = glue::Glue::new(program, &weak_targets);
    let mut declarations = std::collections::BTreeSet::new();
    let mut literals = std::collections::BTreeMap::new();
    let mut pending: Vec<_> = program
        .main
        .into_iter()
        .chain(
            program
                .functions
                .iter()
                .enumerate()
                .filter_map(|(id, f)| f.c_export.is_some().then_some(id)),
        )
        .collect();
    if pending.is_empty() {
        pending.extend(0..program.functions.len());
    }
    let columns: std::collections::BTreeSet<_> = storage
        .values()
        .flat_map(|layout| layout.columns.values().copied())
        .collect();
    let mut hints = reductions::Hints::default();
    let mut seen = std::collections::BTreeSet::new();
    // Emit specializations only for reachable callers. Each variant keeps
    // the original scalar control flow and substitutes certified load offsets.
    let mut variants: Vec<(usize, usize, &crate::puro::regions::Reader)> = vec![];
    while let Some((id, variant)) = pending
        .pop()
        .or_else(|| glue.required.pop())
        .map(|id| (id, None))
        .or_else(|| {
            variants
                .pop()
                .map(|(owner, pc, r)| (r.target, Some((owner, pc, r))))
        })
    {
        if variant.is_none() && !seen.insert(id) {
            continue;
        }

        let f = &program.functions[id];
        if vector::native_method(&f.name) {
            let element = vector::element_type(f).ok_or("invalid vector storage")?;
            layout::plain_nested(
                element,
                program,
                &weak_targets,
                &mut Default::default(),
                &mut declarations,
                &mut glue,
            )?;
            let drop = glue.element_drop(program, &weak_targets, element)?;
            module.push_str(&vector::method(
                element,
                f,
                id,
                None,
                drop,
                &mut declarations,
            )?);
            for &(_, index) in columns.range((id, 0)..=(id, usize::MAX)) {
                module.push_str(&vector::method(
                    element,
                    f,
                    id,
                    Some(index),
                    drop,
                    &mut declarations,
                )?);
            }
            continue;
        }
        if let Some(method) = string::method(f) {
            module.push_str(&string::definition(method, id, &mut declarations));
            continue;
        }
        pending.extend(
            program.functions[id]
                .locals
                .iter()
                .filter_map(|l| program.destructors.entry(&l.ty)),
        );
        let region = storage.get(&id);
        if let Some(region) = region {
            if variant.is_some() {
                return Err("nested packed reader".into());
            }
            variants.extend(region.readers.iter().map(|(&pc, r)| (id, pc, r)));
        }
        let entry_suffix =
            variant.map_or_else(String::new, |(owner, pc, _)| format!(".packed{owner}.{pc}"));
        for (pc, block) in f.blocks.iter().enumerate() {
            // Fixed stack storage has no growth call. A different owner
            // that needs the same helper will still enqueue its own use.
            if region.is_some_and(|r| r.growth.contains_key(&pc)) {
                continue;
            }
            if let Terminator::Evaluate {
                operation:
                    Operation::Spawn(callee, _)
                    | Operation::Call(callee, _)
                    | Operation::CallView {
                        function: callee, ..
                    }
                    | Operation::CallStorage {
                        function: callee, ..
                    },
                ..
            } = &block.terminator
            {
                pending.push(*callee);
            }
        }

        if f.name.starts_with("$core_string.")
            && !matches!(
                f.name.as_str(),
                "$core_string.clone"
                    | "$core_string.char_count"
                    | "$core_string.equals"
                    | "$core_string.write"
                    | "$core_string.matches_at"
                    | "$core_string.starts_with"
                    | "$core_string.ends_with"
                    | "$core_string.find"
                    | "$core_string.contains"
                    | "$core_string.next_boundary"
                    | "$core_string.append_range"
                    | "$core_string.trim"
                    | "$core_string.split"
                    | "$core_string.replace"
            )
        {
            return Err("reachable String operations require owned storage".into());
        }
        // A private core.sync intrinsic moves the vector descriptor. This
        // does not change the byte-loan contract for user C imports.
        if f.name.starts_with("$core_sync_exchange") {
            runtime = true;
            declarations.insert("declare i32 @clust_std_exchange_v1(ptr, i64, i32)".into());
            writeln!(module, "define internal i32 @clust.f{id}(ptr noalias %fault, ptr %slot, i64 %id, i32 %op) {{\n  %r = call i32 @clust_std_exchange_v1(ptr %slot, i64 %id, i32 %op)\n  ret i32 %r\n}}").unwrap();
            continue;
        }
        if let Some(import) = &f.foreign_import {
            runtime |= import.path.starts_with("clust_std_");
            if let crate::hir::ForeignAbi::C { library: Some(lib) } = &import.abi {
                libraries.insert(lib.clone());
            }
            module.push_str(&foreign::wrapper(id, f, import, &mut declarations)?);
            continue;
        }
        let resumable = effects[id];
        if resumable {
            if (program.main == Some(id) && (!f.parameters.is_empty() || f.result_view.is_some()))
                || f.c_export.is_some()
            {
                return Err("unsupported root frame ABI".into());
            }
            runtime = true;
            declarations.insert(format!("declare void @{runtime_entry}(ptr, ptr, ptr, ptr)"));
        }
        let scratch = shared::scratch(f);
        if scratch != 0 {
            runtime = true;
            declarations.insert("declare ptr @clust_shared_new_v1(ptr, i64)\ndeclare void @clust_shared_load_v1(ptr,ptr,i64)\ndeclare i8 @clust_shared_commit_v1(ptr,ptr,i64)\ndeclare void @clust_shared_retain_v1(ptr)\ndeclare void @clust_shared_drop_v1(ptr)".into());
        }
        if f.locals
            .iter()
            .any(|local| matches!(local.ty, Type::Task(_)))
        {
            runtime = true;
            declarations.insert("declare void @clust_task_drop_v1(ptr)".into());
            if f.blocks.iter().any(|b| {
                matches!(
                    b.terminator,
                    mir::Terminator::Evaluate {
                        operation: mir::Operation::Unary("task_ready", _),
                        ..
                    }
                )
            }) {
                declarations.insert("declare i32 @clust_task_ready_v1(ptr)".into());
            }
        }
        let mut owners = cleanup::owners(program, f, &weak_targets, &mut glue)?;
        let mut moved: std::collections::BTreeMap<usize, Vec<Vec<mir::Projection>>> =
            Default::default();
        // A computed move or replacement needs one flag per element in index order.
        // Constant-only arrays retain their sparse list of affected paths.
        let indexed_places = f
            .blocks
            .iter()
            .flat_map(|block| match &block.terminator {
                Terminator::Evaluate {
                    destination,
                    operation: Operation::Move(source),
                    ..
                } => [Some(destination), Some(source)],
                Terminator::Evaluate { destination, .. } => [Some(destination), None],
                _ => [None, None],
            })
            .flatten();
        for place in indexed_places {
            if !matches!(place.projections.as_slice(), [mir::Projection::Index(_)])
                || moved.contains_key(&place.local)
                || !owners.iter().any(|(id, _)| *id == place.local)
            {
                continue;
            }
            if let Type::Array(_, count @ 1..=64) = &f.locals[place.local].ty {
                if glue
                    .field_write(program, &weak_targets, f, place)?
                    .is_some()
                {
                    moved.insert(
                        place.local,
                        (0..*count)
                            .map(|index| vec![mir::Projection::ConstantIndex(index)])
                            .collect(),
                    );
                }
            }
        }
        let mut moved_fields = Vec::new();
        for block in &f.blocks {
            let Terminator::Evaluate {
                operation: Operation::Move(source),
                ..
            } = &block.terminator
            else {
                continue;
            };
            if source.projections.is_empty() {
                continue;
            }
            let Some(write) = glue.field_write(program, &weak_targets, f, source)? else {
                continue;
            };
            if let Some(mask) = write.mask {
                moved_fields.push((source.clone(), mask));
            } else if owners.iter().any(|(owner, _)| *owner == source.local) {
                if matches!(source.projections.as_slice(), [mir::Projection::Index(_)])
                    && matches!(f.locals[source.local].ty, Type::Array(_, 1..=64))
                {
                    // The checked move marks the selected slot when it loads the value.
                    continue;
                }
                if source
                    .projections
                    .iter()
                    .any(|p| matches!(p, mir::Projection::Index(_) | mir::Projection::Dereference))
                {
                    return Err("moving an element at a computed index needs drop flags".into());
                }
                let paths = moved.entry(source.local).or_default();
                if !paths.contains(&source.projections) {
                    paths.push(source.projections.clone());
                }
            } else {
                return Err(
                    "moving a part out of a borrowed value needs its owner's drop flags".into(),
                );
            }
        }
        let mut field_writes = std::collections::BTreeMap::new();
        let mut constructed: Vec<(usize, usize, usize, String, usize)> = Vec::new();
        for (n, block) in f.blocks.iter().enumerate() {
            if let Terminator::Evaluate { destination, .. } = &block.terminator {
                if let Some(mut write) = glue.field_write(program, &weak_targets, f, destination)? {
                    // Without a liveness bit, a failed replacement would leave
                    // a destroyed value where the owner's glue drops it again.
                    if write.mask.is_none() {
                        let place = glue::root_place(f, destination);
                        if let [mir::Projection::Index(index)] = destination.projections.as_slice()
                        {
                            let paths = moved.get(&destination.local)
                                .ok_or("computed replacement requires a locally owned array of up to 64 elements")?;
                            if paths.iter().any(|path| path.len() != 1) {
                                return Err(
                                    "replacing a partially moved element needs nested cleanup"
                                        .into(),
                                );
                            }
                            write.element_flag =
                                Some((destination.local, glue::FlagIndex::Local(*index)));
                        } else {
                            if !glue::static_element_path(
                                &f.locals[place.local].ty,
                                &place.projections,
                            ) || !owners.iter().any(|(id, _)| *id == place.local)
                            {
                                return Err("replacing a resource element needs a drop flag".into());
                            }
                            let paths = moved.entry(place.local).or_default();
                            if paths.iter().any(|p| {
                                p != &place.projections
                                    && (p.starts_with(&place.projections)
                                        || place.projections.starts_with(p))
                            }) {
                                return Err(
                                    "replacing a partially moved element needs nested cleanup"
                                        .into(),
                                );
                            }
                            let index = paths
                                .iter()
                                .position(|p| p == &place.projections)
                                .unwrap_or_else(|| {
                                    paths.push(place.projections);
                                    paths.len() - 1
                                });
                            write.element_flag =
                                Some((place.local, glue::FlagIndex::Constant(index)));
                        }
                    }
                    if let (Some(field), Some(mask)) = (write.constructor, &write.mask) {
                        if !constructed.iter().any(|(k, ..)| *k == field) {
                            constructed.push((
                                field,
                                mask.position,
                                write.drop,
                                mask.class.clone(),
                                mask.slot,
                            ));
                        }
                    }
                    field_writes.insert(n, write);
                }
            }
        }
        for (owner, drop) in &mut owners {
            if let Some(paths) = moved.get(owner) {
                *drop = glue.partial(program, &weak_targets, &f.locals[*owner].ty, paths)?;
            }
        }
        for local in &f.locals {
            if string::is_string(&local.ty) || vector::is_vector(&local.ty) {
                if weak_targets.contains_key(&local.ty.class_key()) {
                    return Err(
                        "weak identity of a native collection requires a stable collection owner"
                            .into(),
                    );
                }
                continue;
            }
            if let Type::Class { .. } = &local.ty {
                let fields = &f.classes[&local.ty.class_key()].fields;
                let mut types = Vec::new();
                for field in fields {
                    layout::plain_nested(
                        &field.ty,
                        program,
                        &weak_targets,
                        &mut Default::default(),
                        &mut declarations,
                        &mut glue,
                    )?;
                    types.push(llvm_type(&field.ty)?);
                }
                if let Some(&drop) = weak_targets.get(&local.ty.class_key()) {
                    // A dispatch wrapper has its own address. The registry would
                    // have to recover the concrete target and adapt the callback.
                    if matches!(&local.ty, Type::Class { name, .. } if name.starts_with("$poly$")) {
                        return Err("native weak identity requires a concrete class target".into());
                    }
                    if !matches!(&local.ty, Type::Class { copy: false, .. }) {
                        return Err("weak owner requires native identity".into());
                    }
                    let nominal = llvm_type(&local.ty)?;
                    types.insert(0, "%weak.header".into());
                    if glue.mask(program, &weak_targets, &local.ty)?.is_some() {
                        types.push("i64".into());
                    }
                    declarations.insert(format!(
                        "{nominal}.payload = type {{ {} }}",
                        types.join(", ")
                    ));
                    declarations.insert(format!("{nominal} = type {{ ptr }}"));
                    declarations.insert("declare ptr @calloc(i64, i64)".into());
                    declarations.insert("declare void @free(ptr)".into());
                    if weak_destructors.insert(drop) {
                        let fields = glue.weak_fields(program, &weak_targets, &local.ty)?;
                        module.push_str(&weak::destructor(
                            drop,
                            program.destructors.entry(&local.ty),
                            fields,
                        ));
                    }
                    continue;
                }
                if fields.iter().all(|field| zero_sized_field(&field.ty)) {
                    // LLVM may give zero-sized allocas the same address.
                    types.push("i8".into());
                }
                if glue.mask(program, &weak_targets, &local.ty)?.is_some() {
                    types.push("i64".into());
                }
                declarations.insert(format!(
                    "{} = type {{ {} }}",
                    llvm_type(&local.ty)?,
                    types.join(", ")
                ));
            } else if matches!(
                local.ty,
                Type::Array(..) | Type::Record { .. } | Type::Enum { .. } | Type::Tuple(..)
            ) {
                layout::plain_nested(
                    &local.ty,
                    program,
                    &weak_targets,
                    &mut Default::default(),
                    &mut declarations,
                    &mut glue,
                )?;
            }
        }
        let ret = if f.result_view.is_some() {
            "ptr".to_owned()
        } else {
            llvm_type(&f.result)?
        };
        let mut aliases = if resumable {
            Aliases::default()
        } else {
            reference_aliases(f, &owners, Some((&program.functions, &in_place)))
        };
        // Write in place only where every caller passes a dead temporary.
        let refused: Vec<_> = aliases
            .in_place
            .difference(&in_place[id])
            .copied()
            .collect();
        for root in refused {
            let pointer = format!("%a{root}");
            aliases.in_place.remove(&root);
            aliases.map.retain(|local, (base, _)| {
                *base != pointer || !f.locals[*local].mutable || f.parameters.contains(local)
            });
        }
        let reads = if !resumable && !aliased[id] && owners.is_empty() {
            vector_reads::Reads::analyze(f, &program.functions)
        } else {
            vector_reads::Reads::default()
        };
        let mut args = Vec::new();
        for p in &f.parameters {
            let local = &f.locals[*p];
            match parameter_by_reference(local).filter(|_| !resumable) {
                // The callee writes the caller's dead argument temporary.
                Some(bytes) if aliases.in_place.contains(p) => {
                    args.push(format!("ptr noalias dereferenceable({bytes}) %a{p}"))
                }
                Some(bytes) => args.push(format!(
                    "ptr noalias readonly dereferenceable({bytes}) %a{p}"
                )),
                None => {
                    // COLI gives a `var` borrow exclusive access and keeps a
                    // read-only borrow free of writes for the whole call.
                    let attributes = match local.view {
                        // Research: `CLUST_EXCLUSIVITY=nocheck` accepted a
                        // possibly aliased argument for this callee.
                        _ if aliased[id] => "",
                        _ if reads.parameters.contains(p) => " readonly",
                        _ if shared_writes(&local.ty, &f.classes, &weak_targets, 0) => "",
                        Some(mir::loans::Access::Mutable) => " noalias",
                        Some(mir::loans::Access::Readonly) => " noalias readonly",
                        None => "",
                    };
                    args.push(format!("{}{attributes} %a{p}", slot_type(local)?));
                }
            }
        }
        if let Some(symbol) = &f.c_export {
            let supported = |ty: &Type| matches!(ty,Type::Integer(i) if matches!(i.bits(),32|64));
            if f.result_view.is_some()
                || symbol == "abort"
                || !(supported(&f.result) || f.result == Type::Unit)
                || f.parameters
                    .iter()
                    .any(|p| f.locals[*p].view.is_some() || !supported(&f.locals[*p].ty))
            {
                return Err("unsupported LLVM C export signature".into());
            }
            let call_args = std::iter::once("ptr %fault".to_string())
                .chain(args.iter().cloned())
                .collect::<Vec<_>>()
                .join(", ");
            let args = args.join(", ");
            let begin = "%fault = alloca i1\n  store i1 false, ptr %fault";
            let check = "%failed = load i1, ptr %fault\n  br i1 %failed, label %panic, label %ok\npanic:\n  call void @abort()\n  unreachable\nok:";
            if f.result == Type::Unit {
                writeln!(module,"define void @{symbol}({args}) nounwind {{\n  {begin}\n  call {ret} @clust.f{id}({call_args})\n  {check}\n  ret void\n}}").unwrap();
            } else {
                writeln!(module,"define {ret} @{symbol}({args}) nounwind {{\n  {begin}\n  %r = call {ret} @clust.f{id}({call_args})\n  {check}\n  ret {ret} %r\n}}").unwrap();
            }
        }
        args.insert(0, "ptr noalias %fault".into());
        if resumable && !constructed.is_empty() {
            return Err("a suspending constructor needs field cleanup in its frame".into());
        }
        let p8 = if planned.bootstrap
            && region.is_none()
            && variant.is_none()
            && !resumable
            && weak_targets.is_empty()
        {
            crate::puro::regions::p8::select(program, id, &effects)
        } else {
            Default::default()
        };
        let release = if cold.as_ref().is_some_and(|eligible| eligible[id])
            && region.is_none()
            && variant.is_none()
            && !resumable
            && weak_targets.is_empty()
            && !effects[id]
            && scratch == 0
            && constructed.is_empty()
            && moved.is_empty()
            && p8 == Default::default()
        {
            p9::select(program, id, &owners)
        } else {
            Default::default()
        };
        let mut b = Body {
            constructed: constructed.clone(),
            moved: moved.clone(),
            moved_fields,
            glue_start: glue.start,
            f,
            functions: &program.functions,
            weak_targets: &weak_targets,
            effects: &effects,
            no_fault: &no_fault,
            owners: &owners,
            pending: &mut pending,
            out: if resumable {
                frame::header(
                    f,
                    id,
                    &ret,
                    program.main == Some(id),
                    runtime_entry,
                    frames.as_ref().map_or(0, |plans| plans[id].words),
                    &mut declarations,
                    &owners,
                    &moved,
                )?
            } else {
                format!(
                    "define internal {ret} @clust.f{id}{entry_suffix}({}){} {{\nentry:\n",
                    args.join(", "),
                    if planned.functions.contains(&id) {
                        " alwaysinline"
                    } else {
                        ""
                    }
                )
            },
            serial: 0,
            declarations: &mut declarations,
            literals: &mut literals,
        };
        if let Some(sites) = identities.get(&id) {
            for &pc in sites {
                let Terminator::Evaluate {
                    destination,
                    operation: Operation::AllocateClass(_),
                    ..
                } = &f.blocks[pc].terminator
                else {
                    return Err("invalid identity allocation site".into());
                };
                let local = &f.locals[destination.local].ty;
                if !b.tracked(local) {
                    return Err("invalid identity payload".into());
                }
                let ty = llvm_type(local)?;
                writeln!(b.out, "  %puro.identity{pc} = alloca {ty}.payload").unwrap();
            }
        }
        if let Some(region) = region {
            pool::entry(&mut b, &region.arena);
            for &slot in region.snapshots.keys() {
                let ty = llvm_type(&f.locals[slot].ty)?;
                writeln!(b.out, "  %puro.row{slot} = alloca {ty}").unwrap();
                if region.readers.values().any(|r| r.slot == slot)
                    || region.writes.values().any(|r| r.slot == slot)
                {
                    writeln!(b.out, "  %puro.base{slot} = alloca ptr").unwrap();
                }
            }
            for &(root, count) in region.stack.values() {
                if b.tracked(&f.locals[root].ty) {
                    return Err("tracked PURO vector".into());
                }
                let element = llvm_type(f.vector_element(root).ok_or("missing PURO element")?)?;
                writeln!(b.out,"  %puro.stack{root} = alloca [{count} x {element}]\n  %puro.view{root} = alloca {}",vector::LAYOUT).unwrap();
            }
            for root in region.views.values() {
                if b.tracked(&f.locals[*root].ty) {
                    return Err("tracked PURO buffer".into());
                }
                writeln!(b.out, "  %puro.view{root} = alloca {}", vector::LAYOUT).unwrap();
            }
        }
        if let Some(&plan) = bytes.get(&id) {
            if resumable
                || crate::puro::BytePlan::discover(f, &program.functions, checks) != Some(plan)
            {
                return Err("invalid PURO byte operation".into());
            }
            bytes::emit(&mut b.out, b.declarations, f, plan);
            if matches!(
                plan,
                crate::puro::BytePlan::Match
                    | crate::puro::BytePlan::Find
                    | crate::puro::BytePlan::Count
            ) {
                b.out.push_str("}\n");
                module.push_str(&b.out);
                continue;
            }
        }
        if f.blocks.iter().any(|b| {
            matches!(
                b.terminator,
                Terminator::Evaluate {
                    operation: Operation::Binary("weak_access", ..),
                    ..
                }
            )
        }) {
            b.out.push_str("  %weak_receiver = alloca ptr\n");
        }
        if scratch != 0 {
            writeln!(b.out, "  %shared_words = alloca i64, i64 {scratch}").unwrap();
        }
        for (k, (owner, paths)) in moved.iter().enumerate() {
            if resumable {
                writeln!(
                    b.out,
                    "  %moved{owner} = getelementptr %frame{id}, ptr %frame, i32 0, i32 {}",
                    3 + f.locals.len() + 2 * owners.len() + k
                )
                .unwrap();
            } else {
                writeln!(
                    b.out,
                    "  %moved{owner} = alloca [{} x i8]\n  store [{} x i8] zeroinitializer, ptr %moved{owner}",
                    paths.len(),
                    paths.len()
                )
                .unwrap();
            }
        }
        for (field, ..) in &constructed {
            writeln!(
                b.out,
                "  %constructed{field} = alloca i64\n  store i64 0, ptr %constructed{field}"
            )
            .unwrap();
        }
        if !owners.is_empty() || !field_writes.is_empty() {
            b.out.push_str("  %drop_fault = alloca i1\n");
            if resumable {
                writeln!(
                    b.out,
                    "  %clock = getelementptr %frame{id}, ptr %frame, i32 0, i32 2"
                )
                .unwrap();
            } else {
                b.out
                    .push_str("  %clock = alloca i64\n  store i64 0, ptr %clock\n");
            }
            for (index, (local, _)) in owners.iter().enumerate() {
                if resumable {
                    writeln!(
                        b.out,
                        "  %stamp{local} = getelementptr %frame{id}, ptr %frame, i32 0, i32 {}",
                        3 + f.locals.len() + index
                    )
                    .unwrap();
                } else {
                    writeln!(
                        b.out,
                        "  %stamp{local} = alloca i64\n  store i64 0, ptr %stamp{local}"
                    )
                    .unwrap();
                }
            }
        }
        for (n, l) in f.locals.iter().enumerate() {
            if aliases.map.contains_key(&n) {
                continue;
            }
            if resumable {
                writeln!(
                    b.out,
                    "  %l{n} = getelementptr %frame{id}, ptr %frame, i32 0, i32 {}",
                    n + 3
                )
                .unwrap();
            } else {
                writeln!(b.out, "  %l{n} = alloca {}", slot_type(l)?).unwrap();
            }
        }
        for (n, (base, _)) in &aliases.map {
            // Uses the caller's argument memory or a dead source's slot.
            writeln!(
                b.out,
                "  %l{n} = getelementptr inbounds i8, ptr {base}, i64 0"
            )
            .unwrap();
        }
        if !resumable {
            for p in &f.parameters {
                let local = &f.locals[*p];
                let ty = slot_type(local)?;
                if parameter_by_reference(local).is_some() {
                    // A promoted parameter copies the value once on entry.
                    if local.mutable {
                        writeln!(
                            b.out,
                            "  %copy{p} = load {ty}, ptr %a{p}\n  store {ty} %copy{p}, ptr %l{p}"
                        )
                        .unwrap();
                    }
                    continue;
                }
                writeln!(b.out, "  store {ty} %a{p}, ptr %l{p}").unwrap();
            }
            for id in &f.parameters {
                if owners.iter().any(|(owner, _)| owner == id) {
                    b.initialize(*id);
                }
            }
        }
        if resumable {
            frame::dispatch(&mut b, id);
        } else {
            p8::entry(&mut b, &p8);
            reads.entry(&mut b.out);
            writeln!(b.out, "  br label %b{}", f.entry).unwrap();
        }
        let guards = if planned.placements && !resumable {
            crate::puro::conditional::select(f, planned.explain)
        } else {
            Default::default()
        };
        let loops = if checks == OverflowChecks::Wrapping && !resumable {
            hints.plan(f, &program.functions, &reads)
        } else if let Some(hint) = planned.unroll.get(&id).filter(|_| !resumable) {
            let mut plan = reductions::Plan::default();
            if matches!(f.blocks.get(hint.latch).map(|b| &b.terminator),
                Some(Terminator::Goto(to)) if *to == hint.header)
            {
                plan.tags.insert(hint.latch, hints.unroll(hint.count));
            }
            plan
        } else {
            reductions::Plan::default()
        };
        for (n, block) in f.blocks.iter().enumerate() {
            writeln!(b.out, "b{n}:").unwrap();
            match &block.terminator {
                Terminator::Evaluate { next, .. }
                    if aliases.map.values().any(|(_, block)| *block == Some(n)) =>
                {
                    writeln!(b.out, "  br label %b{next}").unwrap();
                }
                Terminator::Evaluate {
                    operation,
                    destination,
                    next,
                    unwind: _,
                } => {
                    let unwind = &(f.blocks.len() + n);
                    let (ty, ptr) = b.place(destination, *unwind)?;
                    let element_slot = match field_writes
                        .get(&n)
                        .and_then(|write| write.element_flag)
                    {
                        Some((owner, index)) => {
                            let index = match index {
                                glue::FlagIndex::Local(local) => {
                                    b.operand(&Operand::Local(local))?.1
                                }
                                glue::FlagIndex::Constant(index) => index.to_string(),
                            };
                            Some(b.tmp(format!("getelementptr i8, ptr %moved{owner}, i64 {index}")))
                        }
                        None => None,
                    };
                    if resumable {
                        if element_slot.is_some()
                            && matches!(operation, Operation::Call(callee, _) if effects[*callee])
                        {
                            return Err(
                                "suspended element replacement requires staged writeback".into()
                            );
                        }
                        if let Operation::Spawn(callee, args) = operation {
                            let child = &program.functions[*callee];
                            if !effects[*callee]
                                || !destination.projections.is_empty()
                                || !child.result.task_payload()
                            {
                                return Err("unsupported native spawn signature".into());
                            }
                            let child_owners =
                                cleanup::owners(program, child, &weak_targets, &mut glue)?;

                            frame::child(
                                &mut b,
                                child,
                                *callee,
                                args,
                                operation,
                                &ptr,
                                *next,
                                *unwind,
                                &child_owners,
                                Some(destination.local),
                                false,
                            )?;
                            continue;
                        }
                        if let Operation::Unary(kind @ ("task_join" | "task_cancel"), arg) =
                            operation
                        {
                            let (_, handle) = b.operand(arg)?;
                            b.forget_consumed(operation);
                            let status = if *kind == "task_cancel" {
                                writeln!(b.out, "  store i8 0, ptr {ptr}").unwrap();
                                6
                            } else {
                                5
                            };
                            for (index, value) in [(1, handle), (3, ptr)] {
                                let field=b.tmp(format!("getelementptr {{ i64,ptr,ptr,ptr }}, ptr %delay, i32 0, i32 {index}"));
                                writeln!(b.out, "  store ptr {value}, ptr {field}").unwrap();
                            }
                            writeln!(b.out,"  store i32 {next}, ptr %frame\n  store i32 {unwind}, ptr %error_pc\n  ret i32 {status}").unwrap();
                            continue;
                        }
                        if let Operation::Unary(wait @ ("task_yield" | "task_sleep"), arg) =
                            operation
                        {
                            let sleeping = *wait == "task_sleep";
                            if sleeping {
                                let (t, ms) = b.operand(arg)?;
                                if t != "i64" {
                                    return Err("invalid native timer duration".into());
                                }
                                writeln!(b.out, "  store i64 {ms}, ptr %delay").unwrap();
                            }
                            writeln!(b.out,"  store i8 0, ptr {ptr}\n  store i32 {next}, ptr %frame\n  store i32 {unwind}, ptr %error_pc\n  ret i32 {}",if sleeping {2} else {1}).unwrap();
                            continue;
                        }
                        if let Operation::Call(callee, args)
                        | Operation::CallView {
                            function: callee,
                            arguments: args,
                            ..
                        }
                        | Operation::CallStorage {
                            function: callee,
                            arguments: args,
                            ..
                        } = operation
                        {
                            if matches!(operation, Operation::Call(..))
                                && worker_phases[*callee]
                                && destination.projections.is_empty()
                                && frame::worker(&mut b, *callee, args, &ptr, *next, *unwind)?
                            {
                                continue;
                            }
                            if effects[*callee] {
                                let child = &program.functions[*callee];
                                // A validated view result writes the caller's address into
                                // its dedicated pointer slot, with no owner to commit.
                                let (result_ptr, success) = if destination.projections.is_empty() {
                                    match owners
                                        .iter()
                                        .position(|(owner, _)| *owner == destination.local)
                                    {
                                        Some(index) => (
                                            frame::result_slot(&mut b, id, index),
                                            2 * f.blocks.len() + n,
                                        ),
                                        None => (ptr.clone(), *next),
                                    }
                                } else {
                                    (ptr.clone(), *next)
                                };
                                let child_owners =
                                    cleanup::owners(program, child, &weak_targets, &mut glue)?;
                                frame::child(
                                    &mut b,
                                    child,
                                    *callee,
                                    args,
                                    operation,
                                    &result_ptr,
                                    success,
                                    *unwind,
                                    &child_owners,
                                    None,
                                    frames
                                        .as_ref()
                                        .is_some_and(|plans| plans[id].children.contains(callee)),
                                )?;
                                continue;
                            }
                        }
                        if let Operation::CallIndirect(callee, args, contract) = operation {
                            if mir::suspension::suspends(operation, &effects) {
                                if contract.targets.is_empty() {
                                    return Err("missing indirect continuation targets".into());
                                }
                                let target = b.operand(callee)?.1;
                                for &id in &contract.targets {
                                    let child = &program.functions[id];
                                    if !plain_field(&child.result) || child.result_view.is_some() {
                                        return Err(
                                            "indirect continuation result needs managed storage"
                                                .into(),
                                        );
                                    }
                                    b.pending.push(id);
                                    let callee = if effects[id] {
                                        format!("@clust.resume{id}")
                                    } else {
                                        format!("@clust.f{id}")
                                    };
                                    let selected = b.tmp(format!("icmp eq ptr {target}, {callee}"));
                                    let label = b.serial;
                                    writeln!(b.out,"  br i1 {selected}, label %target{label}, label %other{label}\ntarget{label}:").unwrap();
                                    if effects[id] {
                                        let child_owners = cleanup::owners(
                                            program,
                                            child,
                                            &weak_targets,
                                            &mut glue,
                                        )?;
                                        frame::child(
                                            &mut b,
                                            child,
                                            id,
                                            args,
                                            operation,
                                            &ptr,
                                            *next,
                                            *unwind,
                                            &child_owners,
                                            None,
                                            false,
                                        )?;
                                    } else {
                                        let value = b.operation(
                                            &Operation::Call(id, args.clone()),
                                            checks,
                                            &ty,
                                            *unwind,
                                            destination,
                                        )?;
                                        writeln!(
                                            b.out,
                                            "  store {ty} {value}, ptr {ptr}\n  br label %b{next}"
                                        )
                                        .unwrap();
                                    }
                                    writeln!(b.out, "other{label}:").unwrap();
                                }
                                b.out.push_str("  unreachable\n");
                                continue;
                            }
                        }
                        if mir::suspension::suspends(operation, &effects) {
                            return Err(
                                "child suspension requires a nested continuation frame".into()
                            );
                        }
                    }
                    let target = &f.locals[destination.local];
                    let bytes = (destination.projections.is_empty() && target.view.is_none())
                        .then(|| by_reference(&target.ty))
                        .flatten();
                    if let Some(bytes) = bytes {
                        // A block copy lets LLVM forward or elide the copy,
                        // which a first-class aggregate load and store of
                        // this size prevents; a constant aggregate is copied
                        // from a private global.
                        let from = match operation {
                            Operation::Copy(source) | Operation::Move(source) => {
                                Some(b.place(source, *unwind)?.1)
                            }
                            Operation::Use(Operand::Local(source))
                                if f.locals[*source].view.is_none() =>
                            {
                                Some(b.place(&mir::Place::local(*source), *unwind)?.1)
                            }
                            Operation::Aggregate(elements)
                                if elements.iter().all(|e| matches!(e, Operand::Constant(_))) =>
                            {
                                let value =
                                    b.operation(operation, checks, &ty, *unwind, destination)?;
                                let mut hasher = std::collections::hash_map::DefaultHasher::new();
                                std::hash::Hash::hash(&(&ty, &value), &mut hasher);
                                let name = format!(
                                    "@clust.constant.{:016x}",
                                    std::hash::Hasher::finish(&hasher)
                                );
                                b.declarations.insert(format!(
                                    "{name} = private unnamed_addr constant {ty} {value}"
                                ));
                                Some(name)
                            }
                            _ => None,
                        };
                        if let Some(from) = from {
                            b.declarations.insert(
                                "declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)".into(),
                            );
                            writeln!(
                                b.out,
                                "  call void @llvm.memcpy.p0.p0.i64(ptr {ptr}, ptr {from}, i64 {bytes}, i1 false)\n  br label %b{next}"
                            )
                            .unwrap();
                            continue;
                        }
                    }
                    if let Some(&(root, count)) = region.and_then(|r| r.stack.get(&n)) {
                        let layout = vector::LAYOUT;
                        let base = b.tmp(format!(
                            "insertvalue {layout} zeroinitializer, ptr %puro.stack{root}, 0"
                        ));
                        let descriptor =
                            b.tmp(format!("insertvalue {layout} {base}, i64 {count}, 2"));
                        writeln!(b.out, "  store {layout} {descriptor}, ptr %puro.view{root}")
                            .unwrap();
                    }
                    if let Some(layout) = region {
                        pool::prepare(&mut b, &layout.arena, n, *unwind);
                    }
                    let update = region.and_then(|r| r.writes.get(&n)).copied();
                    if matches!(p8.grow, Some((push, _)) if push == n) {
                        p8::hint(&mut b, operation, *unwind)?;
                    }
                    let value = if matches!(p8.spare, Some((copy, _)) if copy == n) {
                        p8::reuse(&mut b, operation, *unwind)?
                    } else if identities.get(&id).is_some_and(|s| s.contains(&n)) {
                        writeln!(
                            b.out,
                            "  store {ty}.payload zeroinitializer, ptr %puro.identity{n}"
                        )
                        .unwrap();
                        let tag = b.tmp(format!(
                            "getelementptr %weak.header, ptr %puro.identity{n}, i32 0, i32 3"
                        ));
                        writeln!(b.out, "  store i8 1, ptr {tag}").unwrap();
                        b.tmp(format!(
                            "insertvalue {ty} zeroinitializer, ptr %puro.identity{n}, 0"
                        ))
                    } else if let Some((parameter, offset)) = variant.and_then(|(_, _, r)| {
                        r.offsets
                            .get(&n)
                            .map(|&offset| (f.parameters[r.argument], offset))
                    }) {
                        let address =
                            b.tmp(format!("getelementptr i8, ptr %a{parameter}, i64 {offset}"));
                        b.tmp(format!("load {ty}, ptr {address}, align 1"))
                    } else if let Some(write) =
                        update.filter(|_| matches!(operation, Operation::Call(..)))
                    {
                        b.planned_operation(
                            operation,
                            checks,
                            &ty,
                            *unwind,
                            destination,
                            operations::Hint::WriteBack(write),
                        )?
                    } else if let Some(reader) = region.and_then(|r| r.readers.get(&n)) {
                        b.planned_operation(
                            operation,
                            checks,
                            &ty,
                            *unwind,
                            destination,
                            operations::Hint::Reader {
                                caller: id,
                                call: n,
                                argument: reader.argument,
                                slot: reader.slot,
                            },
                        )?
                    } else if let Some(&root) = region.and_then(|r| r.views.get(&n)) {
                        bytes::view(&mut b, root, operation, destination, *unwind, checks)?
                    } else if let Some(root) = region.and_then(|r| r.reads.get(&n)) {
                        format!("%puro.view{root}")
                    } else if let Some(&root) = region.and_then(|r| r.growth.get(&n)) {
                        vector::stack_growth(&mut b, root, operation)?
                    } else if let Some(&(_, mask)) = region.and_then(|r| r.columns.get(&n)) {
                        let base = b.planned_operation(
                            operation,
                            checks,
                            &ty,
                            *unwind,
                            destination,
                            operations::Hint::Column(
                                mask,
                                if region.is_some_and(|s| s.arena.members.contains_key(&n)) {
                                    0
                                } else {
                                    region.and_then(|r| r.initial.get(&n)).copied().unwrap_or(4)
                                },
                            ),
                        )?;
                        if let Some(&reads) =
                            region.and_then(|r| r.snapshots.get(&destination.local))
                        {
                            let slot = destination.local;
                            if region.is_some_and(|s| {
                                s.readers.values().any(|r| r.slot == slot)
                                    || s.writes.values().any(|r| r.slot == slot)
                            }) {
                                writeln!(b.out, "  store ptr {base}, ptr %puro.base{slot}")
                                    .unwrap();
                            }
                            vector::restore(&mut b, slot, base, mask, reads)?
                        } else {
                            base
                        }
                    } else if matches!(operation,Operation::Call(target,_) if planned.sites.get(&(id,n))==Some(target))
                    {
                        b.planned_operation(
                            operation,
                            checks,
                            &ty,
                            *unwind,
                            destination,
                            operations::Hint::Inline,
                        )?
                    } else if let Some(&(slot, offset)) = region.and_then(|r| r.loads.get(&n)) {
                        let row = b.tmp(format!("load ptr, ptr %l{slot}"));
                        let address = b.tmp(format!("getelementptr i8, ptr {row}, i64 {offset}"));
                        b.tmp(format!("load {ty}, ptr {address}, align 1"))
                    } else if let Some(&(predicate, neutral)) = guards.terms.get(&n) {
                        let (_, test) = b.operand(&Operand::Local(predicate))?;
                        let term = b.operation(operation, checks, &ty, *unwind, destination)?;
                        b.tmp(format!("select i1 {test}, {ty} {term}, {ty} {neutral}"))
                    } else if let Some(value) = reads.emit(&mut b, n, *unwind)? {
                        value
                    } else if let Some(value) = loops.sum(&mut b, n)? {
                        value
                    } else {
                        b.operation(operation, checks, &ty, *unwind, destination)?
                    };
                    if matches!(p8.grow, Some((_, len)) if len == n) {
                        writeln!(b.out, "  %p8.bound = add i64 {value}, 0").unwrap();
                    }
                    if destination.projections.is_empty() {
                        if let Some(&(_, drop)) =
                            owners.iter().find(|(id, _)| *id == destination.local)
                        {
                            b.forget_consumed(operation);
                            b.replace_owner(
                                destination.local,
                                drop,
                                &ty,
                                &value,
                                !matches!(operation, Operation::AllocateClass(_))
                                    || b.tracked(&f.locals[destination.local].ty),
                                *unwind,
                            );
                        }
                    }
                    if let Some(write) = field_writes.get(&n) {
                        b.forget_consumed(operation);
                        b.replace_field(write, &ty, &value, &ptr, element_slot, *unwind);
                    } else {
                        writeln!(b.out, "  store {ty} {value}, ptr {ptr}").unwrap();
                    }
                    if let Some(write) =
                        update.filter(|_| !matches!(operation, Operation::Call(..)))
                    {
                        vector::scatter(&mut b, write)?;
                    }
                    writeln!(b.out, "  br label %b{next}").unwrap();
                }
                Terminator::Return(op) => {
                    p8::retire(&mut b, &p8);
                    let v = match op {
                        Operand::Address(place)
                            if place.projections == [mir::Projection::Dereference]
                                && f.locals[place.local].view.is_some() =>
                        {
                            b.operand(&Operand::Local(place.local))?.1
                        }
                        _ => b.operand(op)?.1,
                    };
                    if let Some(layout) = region {
                        pool::retire(&mut b, &layout.arena);
                    }
                    if resumable {
                        writeln!(b.out, "  store {ret} {v}, ptr %result\n  ret i32 0").unwrap();
                    } else {
                        writeln!(b.out, "  ret {ret} {v}").unwrap();
                    }
                }
                Terminator::Branch { no, .. } if matches!(p8.bulk, Some((test, _)) if test == n) => {
                    p8::bulk(&mut b, p8.bulk.unwrap().1, *no);
                }
                Terminator::Branch { yes, .. } if guards.branches.contains(&n) => {
                    writeln!(b.out, "  br label %b{yes}").unwrap();
                }
                Terminator::Branch { condition, yes, no } => {
                    let (_, v) = b.operand(condition)?;
                    writeln!(b.out, "  br i1 {v}, label %b{yes}, label %b{no}").unwrap();
                }
                Terminator::CheckPlace {
                    place,
                    next,
                    unwind: _,
                } => {
                    b.place(place, f.blocks.len() + n)?;
                    writeln!(b.out, "  br label %b{next}").unwrap()
                }
                Terminator::EndStorage { locals, next } => {
                    if resumable && matches!(f.blocks[*next].terminator, Terminator::ResumePanic) {
                        frame::drain_linked(&mut b, n);
                    }
                    if let Some(extra) = release.get(&n) {
                        let mut shortened = locals.clone();
                        shortened.extend(extra);
                        b.end_storage(&shortened, *next, None)?;
                    } else {
                        b.end_storage(locals, *next, p8.spare.map(|(_, owner)| owner))?;
                    }
                }
                Terminator::Goto(next) => {
                    let hint = loops.tags.get(&n);
                    write!(b.out, "  br label %b{next}").unwrap();
                    if let Some(tag) = hint {
                        write!(b.out, ", !llvm.loop !{tag}").unwrap();
                    }
                    b.out.push('\n');
                }
                Terminator::ResumePanic if resumable => {
                    b.out.push_str("  store i1 true, ptr %fault\n  ret i32 0\n")
                }
                Terminator::ResumePanic => {
                    p8::retire(&mut b, &p8);
                    if let Some(layout) = region {
                        pool::retire(&mut b, &layout.arena);
                    }
                    writeln!(
                        b.out,
                        "  store i1 true, ptr %fault\n  ret {ret} zeroinitializer"
                    )
                    .unwrap()
                }
                Terminator::Unreachable => b.out.push_str("  unreachable\n"),
            }
        }
        if resumable {
            frame::commit_results(&mut b, id)?;
        }
        for (n, block) in f.blocks.iter().enumerate() {
            let unwind = match &block.terminator {
                Terminator::Evaluate { unwind, .. } | Terminator::CheckPlace { unwind, .. } => {
                    unwind
                }
                _ => continue,
            };
            writeln!(b.out, "b{}:", f.blocks.len() + n).unwrap();
            let span = block.span.source_origin();
            let site = sources.get(span.source.0).and_then(|source| {
                source.location(span.start).map(|(line, col)| {
                    let detail = match &block.terminator {
                        Terminator::Evaluate {
                            operation: Operation::Binary("assert_disjoint", ..),
                            ..
                        } => format!(
                            ": `{}` select the same array element",
                            source.text.get(span.start..span.end).unwrap_or("")
                        ),
                        _ => String::new(),
                    };
                    (source.name.clone(), line, col, detail)
                })
            });
            sites.push(site);
            writeln!(
                b.out,
                "  call void @clust.fault(ptr @clust.site.{})\n  br label %b{unwind}",
                sites.len() - 1
            )
            .unwrap();
        }
        module.push_str(&b.out);
        module.push_str("}\n");
    }
    if let Some(id) = program.main {
        declarations.insert("declare i64 @write(i32, ptr, i64)".into());
        let entry = if declarations.contains("declare i32 @clust_std_argc_v1()") {
            declarations.insert("declare void @clust_std_init_v1(i32, ptr)".into());
            "define i32 @main(i32 %argc, ptr %argv) {\n  call void @clust_std_init_v1(i32 %argc, ptr %argv)"
        } else {
            "define i32 @main() {"
        };
        let release = if declarations.contains("declare ptr @clust_text_join_v1(ptr,i64,ptr,i64)") {
            runtime = true;
            declarations.insert("declare void @clust_text_finish_v1()".into());
            "call void @clust_text_finish_v1()\n  "
        } else {
            ""
        };
        let main = &program.functions[id];
        if !main.parameters.is_empty() {
            return Err("LLVM main requires zero parameters".into());
        }
        let ty = llvm_type(&main.result)?;
        let result = match (&main.result, ty.as_str()) {
            (Type::Unit, _) => "0",
            (_, "i32") => "%r",
            _ => return Err("LLVM entry requires an i32 or unit result".into()),
        };
        writeln!(
            module,
            "{entry}\n  %fault = alloca i1\n  store i1 false, ptr %fault\n  %r = call {ty} @clust.f{id}(ptr %fault)\n  {release}%failed = load i1, ptr %fault\n  br i1 %failed, label %panic, label %success\npanic:\n  call void @clust.report_fault()\n  ret i32 101\nsuccess:\n  ret i32 {result}\n}}"
        )
        .unwrap();
    }
    module.push_str(&glue.bodies);
    times.mark("LLVM body emission");
    module.push_str(&fault_table(&sites, &mut literals, &mut declarations));
    for (text, id) in literals {
        let mut bytes = String::new();
        for byte in text.as_bytes() {
            write!(bytes, "\\{byte:02X}").unwrap();
        }
        writeln!(
            module,
            "@str.{id} = private unnamed_addr constant [{} x i8] c\"{bytes}\"",
            text.len()
        )
        .unwrap();
    }
    let mut prelude = String::new();
    // Fixed array initialization and owned strings can request the same
    // intrinsic. Preserve the stronger declaration when both are present.
    if declarations.contains("declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1 immarg)") {
        declarations.remove("declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)");
    }
    for declaration in declarations {
        writeln!(prelude, "{declaration}").unwrap();
    }
    hints.finish(&mut module);
    prelude.push_str(&module);
    Ok(Module {
        ir: prelude,
        runtime,
        libraries,
    })
}

/// The fault-site table and `@clust.report_fault`, which writes
/// `file:line:col: Clust panic` for the recorded site to standard error.
/// Site constants and `@clust.report_fault`, which writes
/// `file:line:col: Clust panic` for the recorded site to standard error.
/// A site is `{ origin, line, column }`; an origin holds the file name and
/// an optional detail, shared by every site with the same pair.
fn fault_table(
    sites: &[Option<(String, usize, usize, String)>],
    literals: &mut std::collections::BTreeMap<String, usize>,
    declarations: &mut std::collections::BTreeSet<String>,
) -> String {
    let mut literal = |text: &str| {
        let next = literals.len();
        let id = *literals.entry(text.into()).or_insert(next);
        (format!("ptr @str.{id}"), text.len())
    };
    let mut out = String::new();
    let mut origins = std::collections::BTreeMap::new();
    for (n, site) in sites.iter().enumerate() {
        let (origin, line, col) = match site {
            Some((file, line, col, detail)) => {
                let next = origins.len();
                let origin = *origins
                    .entry((file.clone(), detail.clone()))
                    .or_insert_with(|| next);
                if origin == next {
                    let (file, file_length) = literal(file);
                    let (detail, detail_length) = literal(detail);
                    writeln!(
                        out,
                        "@clust.origin.{origin} = private unnamed_addr constant {{ ptr, i32, ptr, i32 }} {{ {file}, i32 {file_length}, {detail}, i32 {detail_length} }}"
                    )
                    .unwrap();
                }
                (format!("ptr @clust.origin.{origin}"), *line, *col)
            }
            None => ("ptr null".into(), 0, 0),
        };
        writeln!(
            out,
            "@clust.site.{n} = private unnamed_addr constant {{ ptr, i32, i32 }} {{ {origin}, i32 {line}, i32 {col} }}"
        )
        .unwrap();
    }
    let (located, _) = literal("%.*s:%u:%u: Clust panic%.*s\n\0");
    let (plain, _) = literal("Clust panic\n\0");
    declarations.insert("declare i32 @dprintf(i32, ptr, ...)".into());
    writeln!(
        out,
        "define internal void @clust.report_fault() cold noinline {{
  %site = load ptr, ptr @clust.fault_site
  %none = icmp eq ptr %site, null
  br i1 %none, label %plain, label %lookup
lookup:
  %value = load {{ ptr, i32, i32 }}, ptr %site
  %origin = extractvalue {{ ptr, i32, i32 }} %value, 0
  %known = icmp ne ptr %origin, null
  br i1 %known, label %located, label %plain
located:
  %line = extractvalue {{ ptr, i32, i32 }} %value, 1
  %col = extractvalue {{ ptr, i32, i32 }} %value, 2
  %names = load {{ ptr, i32, ptr, i32 }}, ptr %origin
  %file = extractvalue {{ ptr, i32, ptr, i32 }} %names, 0
  %length = extractvalue {{ ptr, i32, ptr, i32 }} %names, 1
  %detail = extractvalue {{ ptr, i32, ptr, i32 }} %names, 2
  %detail_length = extractvalue {{ ptr, i32, ptr, i32 }} %names, 3
  call i32 (i32, ptr, ...) @dprintf(i32 2, {located}, i32 %length, ptr %file, i32 %line, i32 %col, i32 %detail_length, ptr %detail)
  ret void
plain:
  call i32 (i32, ptr, ...) @dprintf(i32 2, {plain})
  ret void
}}"
    )
    .unwrap();
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use clust_frontend::{parser::parse, source::SourceId};

    #[test]
    fn constant_array_literals_are_one_constant() {
        let elements: Vec<_> = (0..4096).map(|i| i.to_string()).collect();
        let text = format!(
            "fn main(): i32 {{ let xs: {{i64; 4096}} = {{{}}}; return xs[4095] as i32; }}",
            elements.join(", ")
        );
        let parsed = parse(SourceId(0), &text);
        let checked = crate::check::check_clust(&parsed.module.unwrap()).unwrap();
        let program = mir::lower(&checked);
        let main = &program.functions[program.main.unwrap()];
        assert!(main.blocks.len() < 64, "{} blocks", main.blocks.len());
        assert!(main.locals.len() < 32, "{} locals", main.locals.len());
        let ir = emit(&program, OverflowChecks::Checked).unwrap();
        assert!(ir.contains("@clust.constant."), "{ir}");
        assert!(!ir.contains("insertvalue [4096 x i64]"));
        assert!(!ir.contains("load [4096 x i64]"));
    }

    #[test]
    fn fault_sites_share_one_cold_handler() {
        let text = "fn main(): i32 { let a: i32 = 2147483647; return a * 2 + a; }";
        let parsed = parse(SourceId(0), text);
        let checked = crate::check::check_clust(&parsed.module.unwrap()).unwrap();
        let program = mir::lower(&checked);
        let sources = [clust_frontend::source::Source::new("main.cl", text)];
        let ir = emit_module(&program, OverflowChecks::Checked, &sources)
            .unwrap()
            .ir;
        assert!(
            ir.contains("call void @clust.fault(ptr @clust.site.0)"),
            "{ir}"
        );
        assert!(
            ir.contains("call void @clust.fault(ptr @clust.site.1)"),
            "{ir}"
        );
        assert_eq!(ir.matches("@clust.origin.0 = ").count(), 1, "{ir}");
        assert!(!ir.contains("select i1"), "{ir}");
    }

    #[test]
    fn recursive_fault_proofs_respect_overflow_and_transitive_failures() {
        fn guards(text: &str, mode: OverflowChecks) -> usize {
            let parsed = parse(SourceId(0), text);
            let checked = crate::check::check_clust(&parsed.module.unwrap()).unwrap();
            let ir = emit(&mir::lower(&checked), mode).unwrap();
            ir.matches("load i1, ptr %fault").count()
        }
        let fib = "fn fib(n:i32):i32 { if n<2 {return n;} return fib(n-1)+fib(n-2); }
                   fn main():i32 {return fib(10);}";
        // Only the entry point guard survives in wrapping mode.
        assert_eq!(guards(fib, OverflowChecks::Wrapping), 1);
        assert_eq!(guards(fib, OverflowChecks::Checked), 4);
        let indirect = "fn divide(n:i32):i32 {return 100/n;}
                        fn relay(n:i32):i32 {return divide(n);}
                        fn main():i32 {return relay(0);}";
        assert_eq!(guards(indirect, OverflowChecks::Wrapping), 3);
    }

    #[test]
    fn checked_and_wrapping_multiplication_have_different_control_flow() {
        let parsed = parse(SourceId(0), "fn main(): i32 { return 2147483647 * 2; }");
        let checked = crate::check::check_clust(&parsed.module.unwrap()).unwrap();
        let program = mir::lower(&checked);
        let ir = emit(&program, OverflowChecks::Checked).unwrap();
        assert!(ir.contains("@llvm.smul.with.overflow.i32"));
        assert!(ir.contains("br i1"));
        let wrapping = emit(&program, OverflowChecks::Wrapping).unwrap();
        assert!(wrapping.contains("mul i32"));
        assert!(!wrapping.contains("with.overflow"));
    }
}
