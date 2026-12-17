use super::*;

impl Nominals {
    pub fn classes(&self) -> h::Classes {
        self.classes.borrow().clone()
    }
}

impl Nominals {
    pub fn fields(&self, ty: &Type) -> Option<Vec<h::RecordField>> {
        match ty {
            Type::Record { fields, .. } => Some(fields.clone()),
            Type::Class {
                storage: Some(fields),
                ..
            } => Some(fields.clone()),
            Type::Class { name, .. } => self.classes.borrow().get(name).map(|c| c.fields.clone()),
            _ => None,
        }
    }
}

impl Nominals {
    pub fn is_enum(&self, name: &str) -> bool {
        matches!(
            self.definitions.get(name).map(|item| &item.kind),
            Some(a::ItemKind::Enum { .. })
        ) || matches!(self.get(name), Some(Type::Enum { .. }))
    }
}

impl Nominals {
    pub fn marker(&self, name: String, constraints: &[a::Type]) -> Type {
        let copy = constraints.iter().any(interfaces::automatic);
        if constraints.iter().any(interfaces::copy) {
            self.explicit_copy_markers.borrow_mut().insert(name.clone());
        } else {
            self.explicit_copy_markers.borrow_mut().remove(&name);
        }
        let ty = Type::Record {
            copy,
            name: name.clone(),
            fields: Vec::new(),
        };
        self.opaque.borrow_mut().insert(name.clone(), copy);
        self.instances.borrow_mut().insert(name, ty.clone());
        ty
    }
}

impl Nominals {
    pub fn derives_eq(&self, ty: &Type) -> bool {
        match ty {
            Type::Class { name, .. } | Type::Record { name, .. } | Type::Enum { name, .. } => self
                .definitions
                .get(&self.origin(name))
                .is_some_and(|item| item.attributes.contains(&a::Attribute::Eq)),
            _ => false,
        }
    }

    pub fn explicit_copy(&self, ty: &Type) -> bool {
        match ty {
            Type::Class { name, .. } | Type::Record { name, .. } | Type::Enum { name, .. } => {
                self.explicit_copy_markers.borrow().contains(name)
                    || self
                        .definitions
                        .get(&self.origin(name))
                        .is_some_and(|item| item.attributes.contains(&a::Attribute::ExplicitCopy))
            }
            Type::Tuple(fields) => fields.iter().all(|field| self.explicit_copy(field)),
            Type::Array(element, _) => self.explicit_copy(element),
            _ => ty.copyable(),
        }
    }

    pub fn copyable(&self, ty: &Type) -> bool {
        ty.copyable()
    }
}
