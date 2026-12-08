//! Validate nested value layouts before allowing aggregate loads and stores.
//! A nested owner with a destructor requires a field cleanup plan.
use super::*;
use std::collections::BTreeSet;

pub(super) fn plain_nested(
    ty: &Type,
    program: &mir::Program,
    targets: &weak::Targets,
    active: &mut BTreeSet<String>,
    declarations: &mut BTreeSet<String>,
) -> Result<(), String> {
    if plain_field(ty) {
        return Ok(());
    }
    if program.destructors.entry(ty).is_some() {
        return Err("aggregate needs element cleanup".into());
    }
    match ty {
        Type::Class { .. } => {
            let key = ty.class_key();
            if targets.contains_key(&key)
                || string::is_string(ty)
                || vector::is_vector(ty)
                || !active.insert(key.clone())
            {
                return Err("aggregate requires managed class storage".into());
            }
            let fields = &program.classes[&key].fields;
            let mut layout = Vec::new();
            for field in fields {
                plain_nested(&field.ty, program, targets, active, declarations)?;
                layout.push(llvm_type(&field.ty)?);
            }
            if fields.iter().all(|field| zero_sized_field(&field.ty)) {
                layout.push("i8".into());
            }
            declarations.insert(format!(
                "{} = type {{ {} }}",
                llvm_type(ty)?,
                layout.join(", ")
            ));
            active.remove(&key);
        }
        Type::Enum { variants, .. } => {
            for field in variants.iter().flat_map(|v| &v.fields) {
                plain_nested(field, program, targets, active, declarations)?;
            }
        }
        Type::Tuple(fields) => {
            for ty in fields {
                plain_nested(ty, program, targets, active, declarations)?;
            }
        }
        Type::Array(element, _) => plain_nested(element, program, targets, active, declarations)?,
        Type::Record { fields, .. } => {
            for field in fields {
                plain_nested(&field.ty, program, targets, active, declarations)?;
            }
        }
        Type::Function {
            async_effect: false,
            ..
        } => {}
        _ => return Err("unsupported native aggregate element".into()),
    }
    Ok(())
}
