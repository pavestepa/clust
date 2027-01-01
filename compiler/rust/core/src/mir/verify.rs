//! Validation at the public MIR/backend boundary. Run structural checks before
//! analyses, which deliberately assume valid indices. Recompute provenance
//! rather than trusting serialized/caller-supplied result contracts.
use super::*;
use clust_frontend::source::Diagnostic;
use std::collections::BTreeSet;

pub fn verify(program: &Program) -> Result<(), Diagnostic> {
    verify_inner(program, true).map(drop)
}

/// Immutable semantic or physical MIR. Consuming it as raw MIR discards the proof.
pub struct Verified {
    program: Program,
    suspension: Vec<bool>,
    guards: bool,
}

impl Verified {
    pub fn program(&self) -> &Program {
        &self.program
    }

    pub fn suspension(&self) -> &[bool] {
        &self.suspension
    }

    // A check-free graph needs no exclusivity rewrite. An ABI rewrite
    // invalidates this evidence even if it preserves the function count.
    pub(crate) fn unchanged_for_llvm(&self) -> bool {
        !self.guards && !copy_in_out::may_rewrite(&self.program)
    }

    pub fn into_program(self) -> Program {
        self.program
    }
}

pub(crate) fn after_coli(checked: coli::Validated) -> Result<Verified, Diagnostic> {
    let (program, guards) = checked.into_parts();
    verify_inner(&program, false)?;
    let suspension = suspension::infer(&program);
    suspension::validate(&program, &suspension)?;
    Ok(Verified {
        program,
        guards,
        suspension,
    })
}

/// Only a full check can bind new evidence to transformed MIR.
pub(crate) fn physical(program: Program, expected: &[bool]) -> Result<Verified, Diagnostic> {
    let guards = verify_inner(&program, true)?;
    let suspension = suspension::infer(&program);
    if suspension != expected {
        return Err(Diagnostic::new(
            "E0401",
            "physical plan changed suspension effects",
            program.functions[0].span,
        ));
    }
    suspension::validate(&program, &suspension)?;
    Ok(Verified {
        program,
        suspension,
        guards,
    })
}

fn verify_inner(program: &Program, check_ownership: bool) -> Result<bool, Diagnostic> {
    let mut guards = false;
    let mut times = Timings::start();
    let mut exported = BTreeSet::new();
    let weak_registry = program.functions.iter().any(|function| {
        function.blocks.iter().any(|block| {
            matches!(
                &block.terminator,
                Terminator::Evaluate {
                    operation: Operation::Unary("weak_identity" | "weak_alive", _)
                        | Operation::Binary("weak_access", ..),
                    ..
                }
            )
        })
    });
    for f in &program.functions {
        let fail = |message| Diagnostic::new("E0401", message, f.span);
        if f.entry >= f.blocks.len()
            || f.parameters.iter().any(|p| *p >= f.locals.len())
            || f.parameters.iter().collect::<BTreeSet<_>>().len() != f.parameters.len()
            || f.drop_reads.iter().any(|p| *p >= f.locals.len())
        {
            return Err(fail("invalid MIR entry or local index"));
        }
        let plan = &f.cleanup;
        if let Some(adapter) = &f.foreign_import {
            if !adapter.valid_path()
                || !adapter.valid_type(&f.result, true)
                || f.parameters.iter().any(|id| {
                    if f.byte_buffer(*id) {
                        return !matches!(adapter.abi, h::ForeignAbi::C { .. })
                            || !adapter.unsafe_
                            || f.async_effect;
                    }
                    !adapter.valid_type(&f.locals[*id].ty, false) || f.locals[*id].view.is_some()
                })
            {
                return Err(fail("invalid foreign import signature or path"));
            }
        }
        if let Some(symbol) = &f.c_export {
            if f.foreign_import.is_some()
                || !h::ForeignImport::valid_c_symbol(symbol)
                || !exported.insert(symbol)
                || !h::ForeignImport::c_value(&f.result, true)
                || f.parameters.iter().any(|id| {
                    !h::ForeignImport::c_value(&f.locals[*id].ty, false)
                        || f.locals[*id].view.is_some()
                })
            {
                return Err(fail("invalid or duplicate C export signature"));
            }
        }
        if plan.parents.first() != Some(&None)
            || plan
                .parents
                .iter()
                .enumerate()
                .skip(1)
                .any(|(i, p)| p.is_none_or(|p| p >= i))
            || plan.owners.len() != f.locals.len()
            || plan.owners.iter().any(|s| *s >= plan.parents.len())
            || plan.construction.iter().any(|s| *s >= plan.parents.len())
            || plan.field_order.keys().any(|l| *l >= f.locals.len())
            || f.storage_writes.len() != program.functions.len()
        {
            return Err(fail("invalid MIR cleanup or effect table"));
        }
        for block in &f.blocks {
            let t = &block.terminator;
            if t.successors().iter().any(|b| *b >= f.blocks.len())
                || dataflow::uses(t).iter().any(|l| *l >= f.locals.len())
            {
                return Err(fail("invalid MIR successor or operand index"));
            }
            let mut places = dataflow::required_initialized(t);
            if let Terminator::Evaluate { destination, .. } = t {
                places.push(destination.clone());
            }
            if places.iter().any(|p| place_type(f, p).is_none()) {
                return Err(fail("invalid MIR place projection"));
            }
            if let Terminator::EndStorage { locals, .. } = t {
                if locals.iter().any(|l| *l >= f.locals.len()) {
                    return Err(fail("invalid MIR storage boundary"));
                }
            }
            if let Terminator::Evaluate {
                operation,
                destination,
                ..
            } = t
            {
                if destination.local >= f.locals.len()
                    || destination
                        .projections
                        .iter()
                        .any(|p| matches!(p, Projection::Index(l) if *l >= f.locals.len()))
                {
                    return Err(fail("invalid MIR destination"));
                }
                verify_raw(f, operation, destination).map_err(fail)?;
                // Two uses of the same owner in one aggregate/call would both
                // appear initialized on entry to this block. Check atomically.
                let consumed = dataflow::consumed(f, operation);
                for (i, a) in consumed.iter().enumerate() {
                    if consumed[i + 1..].iter().any(|b| loans::overlaps(a, b)) {
                        return Err(fail("MIR operation duplicates an ownership token"));
                    }
                }
                if let Operation::Copy(p) = operation {
                    if !place_type(f, p)
                        .is_some_and(|ty| ty.copyable() || program.explicit_copies.contains(&ty))
                    {
                        return Err(fail("MIR Copy duplicates a non-Copy owner"));
                    }
                }
                if let Operation::Spawn(target, args) = operation {
                    let Some(target) = program.functions.get(*target) else {
                        return Err(fail("invalid MIR spawn target"));
                    };
                    if args.len() != target.parameters.len()
                        || target.result_view.is_some()
                        || !target.result.task_payload()
                        || program.destructors.plan(&target.result) != drop_plan::Plan::None
                        || place_type(f, destination)
                            != Some(Type::Task(Box::new(target.result.clone())))
                        || target.parameters.iter().zip(args).any(|(id, arg)| {
                            target.locals.get(*id).is_none_or(|parameter| {
                                if weak_registry && parameter.ty.owns_storage(){return true}
                                match (parameter.view,arg) {
                                    (Some(access),Operand::Address(place))=>{
                                        place.projections.as_slice()!=[Projection::Dereference] || f.locals[place.local].view!=Some(access)
                                        || !matches!(parameter.ty,Type::Class{copy:false,..})
                                        || !parameter.ty.logical().task_capture(&program.classes)
                                        || (access==loans::Access::Mutable && !writable(f,place))
                                        || place_type(f,place)!=Some(parameter.ty.clone())
                                    }
                                    (Some(_),_) | (None,Operand::Address(_))=>true,
                                    (None,_)=>!parameter.ty.task_capture(&program.classes)
                                        || matches!(arg,Operand::Local(local) if f.locals[*local].view.is_some())
                                        || operands::operand_type(f,arg)!=Some(parameter.ty.clone()),
                                }
                            })
                        })
                    {
                        return Err(fail("invalid MIR spawn ownership or signature"));
                    }
                }
                if let Some((callee, args)) = storage_writes::call(operation) {
                    let Some(target) = program.functions.get(callee) else {
                        return Err(fail("invalid MIR call target"));
                    };
                    if target.parameters.len() != args.len() {
                        return Err(fail("invalid MIR call arity"));
                    }
                    for (parameter, arg) in target.parameters.iter().zip(args) {
                        let Some(parameter) = target.locals.get(*parameter) else {
                            return Err(fail("invalid MIR callee parameter"));
                        };
                        match (parameter.view, arg) {
                            (Some(access), Operand::Address(place)) => {
                                if access == loans::Access::Mutable && !writable(f, place) {
                                    return Err(fail(
                                        "MIR call upgrades readonly access to mutable",
                                    ));
                                }
                            }
                            (None, Operand::Address(_)) | (Some(_), _) => {
                                return Err(fail("MIR call changes ownership/borrow ABI"));
                            }
                            _ => {}
                        }
                    }
                }
                if let Some((args, contract)) = returns::call_view(operation) {
                    if destination.projections.is_empty()
                        && f.locals[destination.local].view != Some(contract.access)
                    {
                        return Err(fail("MIR result slot changes borrowed access"));
                    }
                    if contract.origins.is_empty()
                        || contract.origins.iter().any(|o| o.parameter >= args.len())
                    {
                        return Err(fail("invalid MIR borrowed result origins"));
                    }
                }
                if let Some((args, contract)) = returns::call_storage(operation) {
                    if contract
                        .iter()
                        .any(|c| c.origins.iter().any(|o| o.parameter >= args.len()))
                    {
                        return Err(fail("invalid MIR storage origins"));
                    }
                }
                if let Operation::CallIndirect(callee, _, contract) = operation {
                    if contract
                        .targets
                        .iter()
                        .any(|t| *t >= program.functions.len())
                    {
                        return Err(fail("invalid MIR indirect call target"));
                    }
                    if let Some(Type::Function { async_effect, .. }) =
                        operands::operand_type(f, callee)
                    {
                        if async_effect != contract.async_effect {
                            return Err(fail(
                                "MIR indirect call effect differs from callable type",
                            ));
                        }
                    }
                }
            }
        }
    }
    times.mark("MIR structure");
    let views = returns::infer(program)
        .map_err(|e| Diagnostic::new("E0401", e.message, program.functions[e.function].span))?;
    for (f, inferred) in program.functions.iter().zip(&views) {
        if &f.result_view != inferred {
            return Err(Diagnostic::new(
                "E0401",
                "MIR result provenance differs from its contract",
                f.span,
            ));
        }
    }
    let storage = returns::infer_storage(program, &views)
        .map_err(|e| Diagnostic::new("E0401", e.message, program.functions[e.function].span))?;
    let writes = storage_writes::infer(program)
        .map_err(|e| Diagnostic::new("E0401", e.message, program.functions[e.function].span))?;
    for f in &program.functions {
        if *f.storage_writes != writes {
            return Err(Diagnostic::new(
                "E0401",
                "MIR storage effects differ from inferred effects",
                f.span,
            ));
        }
    }
    for f in &program.functions {
        for block in &f.blocks {
            if let Terminator::Evaluate { operation, .. } = &block.terminator {
                let mismatch = match operation {
                    Operation::CallView {
                        function, contract, ..
                    } => views[*function].as_ref() != Some(contract),
                    Operation::CallStorage {
                        function, contract, ..
                    } => &storage[*function] != contract,
                    Operation::Call(function, _) => {
                        views[*function].is_some() || !storage[*function].is_empty()
                    }
                    Operation::CallIndirect(_, _, contract) => {
                        contract.targets.iter().any(|target| {
                            let view_mismatch = match (&views[*target], &contract.view) {
                                (None, None) => false,
                                (Some(actual), Some(declared)) => {
                                    !actual.origins.is_subset(&declared.origins)
                                        || (actual.access == loans::Access::Readonly
                                            && declared.access == loans::Access::Mutable)
                                }
                                _ => true,
                            };
                            view_mismatch
                                || storage[*target].iter().any(|actual| {
                                    !contract.storage.iter().any(|declared| {
                                        actual.path == declared.path
                                            && actual.origins.is_subset(&declared.origins)
                                    })
                                })
                                || writes[*target].iter().any(|actual| {
                                    !contract.writes.iter().any(|declared| {
                                        actual.target == declared.target
                                            && actual.origins.is_subset(&declared.origins)
                                    })
                                })
                        })
                    }
                    _ => false,
                };
                if mismatch {
                    return Err(Diagnostic::new(
                        "E0401",
                        "MIR call erases or changes result provenance",
                        block.span,
                    ));
                }
            }
        }
    }
    times.mark("MIR contracts");
    for f in &program.functions {
        cleanup_exits(f)?;
        if !check_ownership {
            continue;
        }
        if let Some((block, _)) = dataflow::place_initialization_errors(f).first() {
            return Err(Diagnostic::new(
                "E0401",
                "uninitialized MIR place",
                f.blocks[*block].span,
            ));
        }
        if let Some(error) = coli::loan_errors(f, "E0401", &mut guards).next() {
            return Err(error);
        }
    }
    times.mark(if check_ownership {
        "MIR ownership and exits"
    } else {
        "MIR exits"
    });
    Ok(guards)
}

mod cleanup_edges;
mod operands;
mod places;
mod raw_operations;
use self::cleanup_edges::cleanup_exits;
use self::cleanup_edges::writable;
use self::operands::operand_type;
pub(crate) use self::places::place_type;
use self::raw_operations::verify_raw;
