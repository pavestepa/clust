pub fn prepare_application(module: &a::Module) -> Result<a::Module> {
    let prepared = closures::prepare(module)?;
    inheritance::validate(&prepared)?;
    construction_contracts::validate(&prepared)?;
    Ok(prepared)
}

pub struct Symbol {
    pub name: String,
    pub path: String,
    pub export: bool,
    pub library: Option<String>,
    pub safety: Option<String>,
}

pub fn prepare_inner(module: &a::Module) -> Result<(a::Module, Vec<Symbol>)> {
    let outer = prepare_application(module)?;
    let lowered = closures::prepare(&outer)?;
    let foreign = rust_adapters::prepare(&lowered)?;
    let prepared = interface_parameters::prepare(&foreign.module);
    inheritance::validate(&prepared)?;
    let mut symbols = Vec::new();
    for item in &lowered.items {
        let a::ItemKind::Function(f) = &item.kind else {
            continue;
        };
        if !f.c_abi {
            continue;
        }
        let name = f.name.clone();
        if let Some(path) = foreign.exports.get(&name) {
            symbols.push(Symbol {
                name,
                path: path.clone(),
                export: true,
                library: None,
                safety: None,
            });
        } else {
            let import = &foreign.imports[&name];
            let h::ForeignAbi::C { library } = &import.abi else {
                unreachable!()
            };
            assert!(import.unsafe_);
            symbols.push(Symbol {
                name,
                path: import.path.clone(),
                export: false,
                library: library.clone(),
                safety: import.safety.clone(),
            });
        }
    }
    Ok((prepared, symbols))
}

pub fn prepare_defaults(module: &a::Module) -> Result<a::Module> {
    let (inner, _) = prepare_inner(module)?;
    default_methods::prepare(&inner)
}

pub fn prepare_bases(module: &a::Module) -> Result<a::Module> {
    class_bases::prepare(&prepare_defaults(module)?)
}

pub fn prepare_declarations(module: &a::Module) -> Result<a::Module> {
    let dispatch = polymorphism::prepare(&prepare_bases(module)?)?;
    let classes = classes::prepare(&dispatch)?;
    let lifecycle = lifecycle::prepare(&classes)?;
    Ok(methods::collect(&lifecycle))
}

pub struct Provisional {
    pub name: String,
    pub id: usize,
    pub template: bool,
    pub types: Vec<TypeInfo>,
}

pub struct TypeInfo {
    pub name: String,
    pub mode: u8,
    pub properties: u8,
    pub size: u64,
    pub align: u64,
}

fn type_name(ty: &Type, nominals: &records::Nominals) -> String {
    let name = |ty| type_name(ty, nominals);
    match ty {
        Type::Unit => "()".into(),
        Type::Bool => "bool".into(),
        Type::Char => "char".into(),
        Type::F32 => "f32".into(),
        Type::F64 => "f64".into(),
        Type::Str => "str".into(),
        Type::Integer(i) => format!("{i:?}").to_lowercase(),
        Type::Pointer { mutable, pointee } => format!("*{mutable}{}", name(pointee)),
        Type::Task(result) => format!("Task<{}>", name(result)),
        Type::Array(ty, n) => format!("{{{};{n}}}", name(ty)),
        Type::Tuple(fields) => format!(
            "({})",
            fields.iter().map(name).collect::<Vec<_>>().join(",")
        ),
        Type::Function {
            parameters,
            unsafe_,
            async_effect,
            mutable_receiver,
            result,
            ..
        } => format!(
            "fn{unsafe_}:{async_effect}:{mutable_receiver}({})->{}",
            parameters
                .iter()
                .map(|(m, t)| format!("{m}{}", name(t)))
                .collect::<Vec<_>>()
                .join(","),
            name(result)
        ),
        Type::Record { name: n, .. } | Type::Class { name: n, .. } | Type::Enum { name: n, .. } => {
            let args = nominals.arguments(n);
            if args.is_empty() {
                return nominals.origin(n);
            }
            format!(
                "{}<{}>",
                nominals.origin(n),
                args.iter()
                    .map(|arg| match arg {
                        records::Argument::Type(t) => name(t),
                        records::Argument::Const(n) => n.to_string(),
                    })
                    .collect::<Vec<_>>()
                    .join(",")
            )
        }
        Type::StoredView(t) => format!("view<{}>", name(t)),
    }
}

fn type_info(ty: &Type, mode: u8, nominals: &records::Nominals) -> TypeInfo {
    let layout = crate::layout::layout(ty).unwrap();
    TypeInfo {
        name: type_name(ty, nominals),
        mode,
        properties: (ty.copyable() as u8)
            | (ty.task_payload() as u8) << 1
            | (nominals.explicit_copy(ty) as u8) << 2,
        size: layout.size(),
        align: layout.align(),
    }
}

pub fn signatures(module: &a::Module) -> std::result::Result<Vec<Provisional>, Vec<Diagnostic>> {
    let decls = prepare_declarations(module).map_err(|e| vec![e])?;
    let constants = crate::constants::evaluate(&decls).map_err(|e| vec![e])?;
    let nominals = records::collect(&decls, &constants).map_err(|e| vec![e])?;
    pipeline::initial_signatures(&decls, &constants, &nominals)
}
