pub(super) fn initial_signatures(
    module: &a::Module,
    constants: &crate::constants::Constants,
    nominals: &records::Nominals,
) -> std::result::Result<Vec<Provisional>, Vec<Diagnostic>> {
    let table = signatures::collect(module, constants, nominals, &Consuming::default())?;
    let mut entries = Vec::new();
    for declaration in &table.declarations {
        let sig = &table.signatures[&declaration.name];
        let mut types = Vec::new();
        for (ty, mode) in sig.parameters.iter().zip(&sig.modes) {
            let code = match mode {
                None => 0,
                Some(crate::mir::loans::Access::Readonly) => 1,
                Some(crate::mir::loans::Access::Mutable) => 2,
            };
            types.push(type_info(ty, code, nominals));
        }
        types.push(type_info(&sig.result, 3, nominals));
        entries.push(Provisional {
            name: declaration.name.clone(),
            id: sig.id,
            types,
            template: false,
        });
    }
    for (id, name) in table.templates.keys().enumerate() {
        entries.push(Provisional {
            name: name.clone(),
            id,
            types: vec![],
            template: true,
        });
    }
    Ok(entries)
}
