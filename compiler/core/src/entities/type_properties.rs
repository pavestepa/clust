use super::*;
impl Type {
    pub fn task_payload(&self) -> bool {
        match self {
            Self::Unit
            | Self::Bool
            | Self::Char
            | Self::Integer(_)
            | Self::F32
            | Self::F64
            | Self::Str => true,
            Self::Tuple(fields) => fields.iter().all(Self::task_payload),
            Self::Array(element, _) => element.task_payload(),
            // A non-Copy record may declare a destructor even if every field
            // is scalar. Unjoined task results must not skip that destructor.
            Self::Record {
                copy: true,
                fields,
                name,
            } => {
                !name.starts_with("$shared_") && fields.iter().all(|field| field.ty.task_payload())
            }
            Self::Enum { variants, .. } => variants
                .iter()
                .flat_map(|variant| &variant.fields)
                .all(Self::task_payload),
            _ => false,
        }
    }
    /// Owner-local task transfer may move owned aggregates, but cannot carry
    /// raw provenance, stored loans, callable environments, or other tasks.
    pub fn task_capture(&self, classes: &Classes) -> bool {
        fn valid(
            ty: &Type,
            classes: &Classes,
            seen: &mut std::collections::BTreeSet<String>,
        ) -> bool {
            match ty {
                Type::Class { .. } => {
                    let key = ty.class_key();
                    if !seen.insert(key.clone()) {
                        return true;
                    }
                    classes.get(&key).is_some_and(|class| {
                        class
                            .fields
                            .iter()
                            .all(|field| valid(&field.ty, classes, seen))
                    })
                }
                Type::Record { fields, .. } => {
                    fields.iter().all(|field| valid(&field.ty, classes, seen))
                }
                Type::Tuple(fields) => fields.iter().all(|field| valid(field, classes, seen)),
                Type::Enum { variants, .. } => variants
                    .iter()
                    .flat_map(|variant| &variant.fields)
                    .all(|field| valid(field, classes, seen)),
                Type::Array(element, _) => valid(element, classes, seen),
                _ => ty.task_payload(),
            }
        }
        valid(self, classes, &mut Default::default())
    }
    pub fn contains_task(&self) -> bool {
        match self {
            Self::Task(_) => true,
            Self::Class {
                storage: Some(fields),
                ..
            }
            | Self::Record { fields, .. } => fields.iter().any(|field| field.ty.contains_task()),
            Self::Tuple(fields) => fields.iter().any(Self::contains_task),
            Self::Enum { variants, .. } => variants
                .iter()
                .flat_map(|variant| &variant.fields)
                .any(Self::contains_task),
            Self::Array(element, _)
            | Self::Pointer {
                pointee: element, ..
            }
            | Self::StoredView(element) => element.contains_task(),
            Self::Function {
                parameters, result, ..
            } => parameters.iter().any(|(_, ty)| ty.contains_task()) || result.contains_task(),
            _ => false,
        }
    }
    pub fn copyable(&self) -> bool {
        match self {
            Self::Task(_) => false,
            Self::Class { copy, .. } => *copy,
            Self::Record { copy, fields, .. } => *copy && fields.iter().all(|f| f.ty.copyable()),
            Self::Enum { copy, variants, .. } => {
                *copy && variants.iter().flat_map(|v| &v.fields).all(Type::copyable)
            }
            Self::Tuple(fields) => fields.iter().all(Type::copyable),
            Self::Array(element, _) => element.copyable(),
            _ => true,
        }
    }

    /// Copy classes still own allocations. MIR value operands transfer those
    /// temporary owners; only an explicit Copy operation duplicates identity.
    pub fn owns_storage(&self) -> bool {
        !self.copyable()
            || match self {
                Self::Class { .. } => true,
                Self::Record { name, fields, .. } => {
                    name.starts_with("$shared_") || fields.iter().any(|f| f.ty.owns_storage())
                }
                Self::Enum { variants, .. } => variants
                    .iter()
                    .flat_map(|v| &v.fields)
                    .any(Self::owns_storage),
                Self::Tuple(fields) => fields.iter().any(Self::owns_storage),
                Self::Array(element, count) => *count != 0 && element.owns_storage(),
                _ => false,
            }
    }

    pub fn contains_views(&self) -> bool {
        match self {
            Self::StoredView(_) => true,
            Self::Class {
                storage: Some(fields),
                ..
            } => fields.iter().any(|f| f.ty.contains_views()),
            Self::Record { fields, .. } => fields.iter().any(|f| f.ty.contains_views()),
            Self::Tuple(fields) => fields.iter().any(Self::contains_views),
            Self::Array(element, _) => element.contains_views(),
            Self::Enum { variants, .. } => variants
                .iter()
                .flat_map(|v| &v.fields)
                .any(Self::contains_views),
            _ => false,
        }
    }
    /// Source annotations name the logical type; physical storage modes remain
    /// part of the concrete HIR type and cannot change on assignment/call.
    pub fn logical(&self) -> Self {
        let mut ty = self.clone();
        match &mut ty {
            Self::Task(result) => **result = result.logical(),
            Self::StoredView(target) => return target.logical(),
            Self::Class { storage, .. } => *storage = None,
            Self::Function {
                parameters,
                result,
                contract,
                ..
            } => {
                *contract = None;
                for (_, ty) in parameters {
                    *ty = ty.logical()
                }
                **result = result.logical();
            }
            Self::Record { fields, .. } => {
                for f in fields {
                    f.ty = f.ty.logical();
                }
            }
            Self::Tuple(fields) => {
                for t in fields {
                    *t = t.logical();
                }
            }
            Self::Array(t, _) => **t = t.logical(),
            Self::Enum { variants, .. } => {
                for v in variants {
                    for t in &mut v.fields {
                        *t = t.logical();
                    }
                }
            }
            _ => (),
        }
        ty
    }
    pub fn class_key(&self) -> String {
        let Self::Class { name, storage, .. } = self else {
            panic!("class key requires class")
        };
        if storage.is_some() {
            format!("{name}${storage:?}")
        } else {
            name.clone()
        }
    }
}
