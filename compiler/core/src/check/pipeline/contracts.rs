use super::*;
pub(super) fn verify(
    mut program: h::Program,
    contracts: &ReturnContracts,
    mono: &std::cell::RefCell<generics::Monomorphization>,
) -> std::result::Result<Pass, Vec<Diagnostic>> {
    let timings = std::env::var_os("CLUST_COMPILER_TIMINGS").is_some();
    let report = |name: &str, started: std::time::Instant| {
        if timings {
            eprintln!("Clust compiler:   {name} {:?}", started.elapsed());
        }
    };
    let mut typed = contracts.clone();
    for (id, function) in program.functions.iter_mut().enumerate() {
        let signature = Signature {
            id,
            modes: function
                .parameters
                .iter()
                .map(|p| function.locals[*p].view)
                .collect(),
            parameters: function
                .parameters
                .iter()
                .map(|p| function.locals[*p].ty.clone())
                .collect(),
            result: function.result.clone(),
        };
        let key = mono.borrow().entry_keys[&id].clone();
        let mut info = contracts
            .get(&key)
            .filter(|info| info.ty == function.result)
            .cloned()
            .unwrap_or_else(|| ReturnInfo {
                complete: false,
                parameters: signature.parameters.clone(),
                modes: signature.modes.clone(),
                ty: function.result.clone(),
                view: None,
                storage: Vec::new(),
                writes: Vec::new(),
            });
        info.parameters = signature.parameters.clone();
        info.modes = signature.modes.clone();
        function.storage_writes = info.writes.clone();
        typed.insert(key, info);
    }
    if typed.keys().any(|key| !contracts.contains_key(key))
        || typed.iter().any(|(key, info)| {
            contracts.get(key).is_some_and(|old| {
                old.ty != info.ty || old.parameters != info.parameters || old.modes != info.modes
            })
        })
    {
        return Ok(Pass::Retry(typed));
    }
    let started = std::time::Instant::now();
    let mir = crate::mir::lower(&program);
    report("MIR lowering", started);
    let started = std::time::Instant::now();
    let inferred = crate::mir::returns::infer(&mir).map_err(|e| {
        let mut diagnostic = error(program.functions[e.function].span, "E0395", e.message);
        if let Some(origin) = e.origin {
            diagnostic = diagnostic.with_note(
                origin,
                "this owner ends its lifetime when the function exits",
            );
        }
        vec![diagnostic]
    })?;
    report("result loans", started);
    let started = std::time::Instant::now();
    let storage = crate::mir::returns::infer_storage(&mir, &inferred).map_err(|e| {
        let mut diagnostic = error(program.functions[e.function].span, "E0395", e.message);
        if let Some(origin) = e.origin {
            diagnostic = diagnostic.with_note(
                origin,
                "this owner ends its lifetime when the function exits",
            );
        }
        vec![diagnostic]
    })?;
    report("storage origins", started);
    let started = std::time::Instant::now();
    let writes = crate::mir::storage_writes::infer(&mir).map_err(|e| {
        let mut diagnostic = error(program.functions[e.function].span, "E0396", e.message);
        if let Some(origin) = e.origin {
            diagnostic =
                diagnostic.with_note(origin, "this owner cannot outlive the caller's storage");
        }
        vec![diagnostic]
    })?;
    report("storage writes", started);
    let mut next = contracts.clone();
    for (id, ((function, contract), storage)) in program
        .functions
        .iter_mut()
        .zip(inferred)
        .zip(storage)
        .enumerate()
    {
        let signature = Signature {
            id,
            modes: function
                .parameters
                .iter()
                .map(|p| function.locals[*p].view)
                .collect(),
            parameters: function
                .parameters
                .iter()
                .map(|p| function.locals[*p].ty.clone())
                .collect(),
            result: function.result.clone(),
        };
        next.insert(
            mono.borrow().entry_keys[&id].clone(),
            ReturnInfo {
                complete: true,
                parameters: signature.parameters.clone(),
                modes: signature.modes.clone(),
                ty: function.result.clone(),
                view: contract.clone(),
                storage,
                writes: writes[id].clone(),
            },
        );
        function.result_view = contract;
        function.storage_writes = writes[id].clone();
    }
    if &next != contracts {
        return Ok(Pass::Retry(next));
    }
    let started = std::time::Instant::now();
    let mir = crate::mir::lower(&program);
    classes_init::validate(&mir).map_err(|e| vec![e])?;
    report("initialization checks", started);
    let started = std::time::Instant::now();
    let errors = crate::mir::coli::validate(&mir);
    report("COLI", started);
    if errors.is_empty() {
        let started = std::time::Instant::now();
        lifecycle::validate(&program).map_err(|e| vec![e])?;
        crate::mir::verify::verify(&mir).map_err(|e| vec![e])?;
        crate::mir::suspension::validate(&mir, &crate::mir::suspension::infer(&mir))
            .map_err(|e| vec![e])?;
        report("final verified MIR", started);
        Ok(Pass::Ready(program))
    } else {
        Err(errors)
    }
}
