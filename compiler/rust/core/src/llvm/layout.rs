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
    glue: &mut glue::Glue,
) -> Result<(), String> {
    if plain_field(ty) {
        return Ok(());
    }
    match ty {
        // These native descriptors transfer their backing allocations on a move.
        // Never expand private RawStorage fields as an inline class payload.
        ty if string::is_string(ty) || vector::is_vector(ty) => {
            if targets.contains_key(&ty.class_key()) {
                return Err(
                    "weak identity of a native collection requires a stable collection owner"
                        .into(),
                );
            }
            if glue.drop_function(program, targets, ty)?.is_none() {
                return Err("nested native collection has no destructor".into());
            }
        }
        Type::Class { .. } => {
            let key = ty.class_key();
            if targets.contains_key(&key) {
                // Only the stable payload pointer moves with this value.
                declarations.insert(format!("{} = type {{ ptr }}", llvm_type(ty)?));
                return Ok(());
            }
            if !active.insert(key.clone()) {
                return Err("recursive inline class layout".into());
            }
            let fields = &program.classes[&key].fields;
            let mut layout = Vec::new();
            for field in fields {
                plain_nested(&field.ty, program, targets, active, declarations, glue)?;
                layout.push(llvm_type(&field.ty)?);
            }
            if fields.iter().all(|field| zero_sized_field(&field.ty)) {
                layout.push("i8".into());
            }
            if glue.mask(program, targets, ty)?.is_some() {
                layout.push("i64".into());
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
                plain_nested(field, program, targets, active, declarations, glue)?;
            }
        }
        Type::Tuple(fields) => {
            for ty in fields {
                plain_nested(ty, program, targets, active, declarations, glue)?;
            }
        }
        Type::Array(element, _) => {
            plain_nested(element, program, targets, active, declarations, glue)?
        }
        Type::Record { fields, .. } => {
            for field in fields {
                plain_nested(&field.ty, program, targets, active, declarations, glue)?;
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
