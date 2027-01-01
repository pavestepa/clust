mod arguments;
use super::*;
use std::rc::Rc;

// Storage inference snapshots this state before speculative checks. Share
// immutable syntax trees across retries, audit queues and pending entries.
pub(super) type Body = Rc<a::Function>;
pub(super) mod substitute;
use substitute::Substitution;
// Type checking takes a rollback snapshot before each body and speculative
// storage check. Copy a table only on its first mutation after a snapshot.
// Each table has independent value semantics, including nested retries.
#[derive(Clone, Default)]
pub(super) struct Snapshot<T>(Rc<T>);

impl<T> From<T> for Snapshot<T> {
    fn from(value: T) -> Self {
        Self(Rc::new(value))
    }
}

impl<T> std::ops::Deref for Snapshot<T> {
    type Target = T;
    fn deref(&self) -> &T {
        &self.0
    }
}

impl<T: Clone> std::ops::DerefMut for Snapshot<T> {
    fn deref_mut(&mut self) -> &mut T {
        Rc::make_mut(&mut self.0)
    }
}

#[derive(Clone, Default)]
pub(super) struct Monomorphization {
    pub result_contracts: Rc<ReturnContracts>,
    pub consuming: Consuming,
    pub ownership_errors: Vec<Diagnostic>,
    pub forwarding: Vec<consume::Forward>,
    pub entry_keys: Snapshot<BTreeMap<usize, String>>,
    pub result_requests: BTreeMap<String, Type>,
    pub pending_results: Snapshot<std::collections::BTreeSet<usize>>,
    pub bodies: Snapshot<BTreeMap<usize, Body>>,
    pub entries: Snapshot<BTreeMap<String, Signature>>,
    pub templates: Snapshot<BTreeMap<String, Body>>,
    pub pending: Vec<(Signature, Body)>,
    pub declared_entries: usize,
    pub next_id: usize,
    pub shared_calls: Vec<(usize, Span)>,
    pub auditing: bool,
    pub audits: Snapshot<Vec<(Signature, Body)>>,
    pub audit_keys: Snapshot<std::collections::BTreeSet<String>>,
    // A recursive specialization chain must remain bounded independently
    // of unrelated declarations. Counters roll back with speculative checks.
    pub template_counts: Snapshot<BTreeMap<String, usize>>,
    pub entry_counts: Snapshot<BTreeMap<usize, usize>>,
    pub instances: Snapshot<BTreeMap<String, Signature>>,
    pub class_destructor_payloads: Snapshot<std::collections::BTreeSet<String>>,
    pub destructor_types: Snapshot<std::collections::BTreeSet<String>>,
}
impl Checker<'_> {
    pub(super) fn generic_call(
        &mut self,
        name: &str,
        types: &[a::TypeArgument],
        arguments: &[a::Expr],
        expected: Option<&Type>,
        span: Span,
    ) -> Result<h::Expr> {
        let template = self.mono.borrow().templates[name].clone();
        let (mut substitutions, checked) =
            self.generic_arguments(&template, types, arguments, expected, span)?;
        if !self.mono.borrow().auditing {
            let audit_key = format!("{name}:{:?}", substitutions.constants);
            if self.mono.borrow_mut().audit_keys.insert(audit_key.clone()) {
                let mut abstract_substitution = Substitution::default();
                abstract_substitution.constants = substitutions.constants.clone();
                for generic in &template.generics {
                    if let a::GenericKind::Type { constraints, .. } = &generic.kind {
                        let marker = self.nominals.marker(
                            format!("<generic {audit_key}:{}>", generic.name),
                            constraints,
                        );
                        abstract_substitution
                            .types
                            .insert(generic.name.clone(), marker);
                    }
                }
                self.nominals.interfaces.prepare_markers(
                    &template.generics,
                    &abstract_substitution,
                    self.constants,
                    self.nominals,
                )?;
                for marker in abstract_substitution.types.values() {
                    for method in self.nominals.interfaces.marker_methods(
                        marker,
                        self.constants,
                        self.nominals,
                    )? {
                        self.mono
                            .borrow_mut()
                            .templates
                            .insert(method.name.clone(), method.into());
                    }
                }
                let mut declaration = (*template).clone();
                abstract_substitution.function(&mut declaration);
                declaration.generics.clear();
                let parameters = declaration
                    .parameters
                    .iter()
                    .map(|p| {
                        resolve_type_with(p.ty.as_ref().unwrap(), self.constants, self.nominals)
                    })
                    .collect::<Result<Vec<_>>>()?;
                let result = resolve_type_with(&declaration.result, self.constants, self.nominals)?;
                // Audit generic bodies through the owned entry of consuming
                // parameters: the checks must hold for an owner caller.
                let mut audit_modes = methods::parameter_modes(&declaration, &parameters);
                for (index, mode) in audit_modes.iter_mut().enumerate() {
                    if self.consuming_parameter(&declaration, index) {
                        *mode = None;
                    }
                }
                self.mono.borrow_mut().audits.push((
                    Signature {
                        modes: audit_modes,
                        id: 0,
                        parameters,
                        result,
                    },
                    declaration.into(),
                ));
            }
        }
        let key = format!(
            "{name}:{:?}:{:?}",
            substitutions.types, substitutions.constants
        );
        let mut mono = self.mono.borrow_mut();
        let signature = if let Some(signature) = mono.instances.get(&key) {
            signature.clone()
        } else {
            if mono.template_counts.get(name).copied().unwrap_or(0) >= 256 {
                return Err(error(
                    span,
                    "E0372",
                    "specialization limit exceeded; possible infinitely growing generic recursion",
                ));
            }
            let mut function = (*template).clone();
            substitutions.function(&mut function);
            function.generics.clear();
            let parameters = function
                .parameters
                .iter()
                .map(|p| resolve_type_with(p.ty.as_ref().unwrap(), self.constants, self.nominals))
                .collect::<Result<Vec<_>>>()?;
            let result = resolve_type_with(&function.result, self.constants, self.nominals)?;
            let id = mono.next_id;
            mono.next_id += 1;
            function.name = format!("{name}$g{id}");
            let signature = Signature {
                modes: consume::parameter_modes(&function, &parameters, &mono.consuming),
                id,
                parameters,
                result,
            };
            *mono.template_counts.entry(name.to_owned()).or_default() += 1;
            mono.instances.insert(key, signature.clone());
            let function = Rc::new(function);
            mono.bodies.insert(id, function.clone());
            if !mono.auditing || function.body.is_some() {
                mono.pending.push((signature.clone(), function));
            }
            signature
        };
        for (arg, ty) in checked.iter().zip(&signature.parameters) {
            if !self.class_subtype(ty, &arg.ty) {
                same(ty, &arg.ty, arg.span)?;
            }
        }
        if let Some(expected) = expected {
            same(expected, &signature.result, span)?;
        }
        drop(mono);
        self.call_entry(signature, arguments, checked, span)
    }
}

mod complexity;
mod inference;
use self::complexity::validate_complexity;
use self::inference::infer;
