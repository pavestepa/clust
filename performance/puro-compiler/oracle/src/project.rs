use super::*;
use std::path::Path;

pub(super) fn project(mut input: &[u8], phase: u8) -> Option<Vec<u8>> {
    let count = take_number(&mut input)?;
    if !(1..=4096).contains(&count) {
        return None;
    }
    // A nonexistent namespace keeps the pinned loader on its overlay path.
    let root = Path::new("/__puro_project_overlay__");
    assert!(!root.exists());
    let mut files = BTreeMap::new();
    let mut entry = None;
    for i in 0..count {
        let name = take_blob(&mut input)?;
        if name.contains('\0')
            || name.split('/').any(|p| matches!(p, "" | "." | ".."))
            || (i == 0 && name.contains('/'))
        {
            return None;
        }
        let path = root.join(name);
        entry.get_or_insert_with(|| path.clone());
        if files
            .insert(path, take_blob(&mut input)?.to_owned())
            .is_some()
        {
            return None;
        }
    }
    if !input.is_empty() {
        return None;
    }
    let mut loaded = clust_frontend::modules::load_buffers(
        &entry?,
        &files,
        clust_frontend::parser::parse_application,
    );
    let mut out = b"PR01".to_vec();
    for file in &mut loaded.sources {
        if let Ok(path) = Path::new(&file.name).strip_prefix(root) {
            file.name = path.to_str()?.to_owned();
        }
        record(&mut out, 20, file.name.as_bytes());
    }
    if let Some(module) = loaded.module {
        let validation = if phase == 1 {
            contracts::validate(&module)
        } else {
            Ok(())
        };
        match validation {
            #[cfg(matched)]
            Ok(()) if (10..=20).contains(&phase) => {
                match puro_project_oracle::check::flow(&module, phase) {
                    Ok(data) => out.extend(data),
                    Err(errors) => {
                        for d in errors {
                            diagnostic(&mut out, &d, &loaded.sources);
                        }
                    }
                }
            }
            #[cfg(matched)]
            Ok(()) if phase == 9 => match puro_project_oracle::check::bodies(&module) {
                Ok(functions) => {
                    for f in &functions {
                        typed(&mut out, f);
                    }
                }
                Err(errors) => {
                    for d in errors {
                        diagnostic(&mut out, &d, &loaded.sources);
                    }
                }
            },
            #[cfg(matched)]
            Ok(()) if phase == 8 => match puro_project_oracle::check::signatures(&module) {
                Ok(entries) => {
                    for entry in entries {
                        let mut row = vec![entry.template as u8];
                        number(&mut row, entry.id);
                        number(&mut row, entry.types.len());
                        record(&mut out, 22, &row);
                        segments(&mut out, &[entry.name]);
                        for ty in entry.types {
                            let mut row = vec![ty.mode, ty.properties];
                            row.extend(ty.size.to_le_bytes());
                            row.extend(ty.align.to_le_bytes());
                            record(&mut out, 23, &row);
                            segments(&mut out, &[ty.name]);
                        }
                    }
                }
                Err(errors) => {
                    for error in errors {
                        diagnostic(&mut out, &error, &loaded.sources);
                    }
                }
            },
            #[cfg(matched)]
            Ok(()) if phase == 7 => match puro_project_oracle::check::prepare_declarations(&module)
            {
                Ok(lowered) => modules(&mut out, &lowered),
                Err(error) => diagnostic(&mut out, &error, &loaded.sources),
            },
            #[cfg(matched)]
            Ok(()) if phase == 6 => match puro_project_oracle::check::prepare_bases(&module) {
                Ok(lowered) => modules(&mut out, &lowered),
                Err(error) => diagnostic(&mut out, &error, &loaded.sources),
            },
            #[cfg(matched)]
            Ok(()) if phase == 5 => match puro_project_oracle::check::prepare_defaults(&module) {
                Ok(lowered) => modules(&mut out, &lowered),
                Err(error) => diagnostic(&mut out, &error, &loaded.sources),
            },
            #[cfg(matched)]
            Ok(()) if phase == 4 => match puro_project_oracle::check::prepare_inner(&module) {
                Ok((prepared, symbols)) => {
                    modules(&mut out, &prepared);
                    for symbol in symbols {
                        let flags = (symbol.export as u8) << 2
                            | (symbol.safety.is_some() as u8) << 1
                            | (symbol.library.is_some() as u8);
                        record(&mut out, 21, &[flags]);
                        let mut parts = vec![symbol.name, symbol.path];
                        parts.extend(symbol.library);
                        parts.extend(symbol.safety);
                        segments(&mut out, &parts);
                    }
                }
                Err(error) => diagnostic(&mut out, &error, &loaded.sources),
            },
            #[cfg(matched)]
            Ok(()) if phase == 3 => {
                match puro_project_oracle::check::prepare_application(&module) {
                    Ok(lowered) => modules(&mut out, &lowered),
                    Err(error) => diagnostic(&mut out, &error, &loaded.sources),
                }
            }
            Ok(()) if phase == 2 => match closures::prepare(&module) {
                Ok(lowered) => modules(&mut out, &lowered),
                Err(error) => diagnostic(&mut out, &error, &loaded.sources),
            },
            Ok(()) => modules(&mut out, &module),
            Err(error) => diagnostic(&mut out, &error, &loaded.sources),
        }
    }
    for d in &loaded.diagnostics {
        diagnostic(&mut out, d, &loaded.sources);
    }
    record(&mut out, 255, &[]);
    Some(out)
}

#[cfg(matched)]
fn typed(out: &mut Vec<u8>, node: &puro_project_oracle::check::TypedNode) {
    let mut row = vec![node.kind, node.flags];
    span(&mut row, node.span);
    number(&mut row, node.slot);
    row.extend(node.bits.to_le_bytes());
    number(&mut row, node.children.len());
    record(out, 24, &row);
    segments(out, &[node.name.clone(), node.ty.clone()]);
    for child in &node.children {
        typed(out, child);
    }
}
