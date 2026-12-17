//! Ownership diagnostics for checked control flow.
use super::{borrow_check, dataflow, Function, Program};
use clust_frontend::source::Diagnostic;

/// Evidence scoped to the exact immutable MIR checked by COLI. A transformed
/// or deserialized program must obtain its own ownership checks.
pub(crate) struct Validated(Program, bool);

impl Validated {
    pub(crate) fn program(&self) -> &Program {
        &self.0
    }
    pub(super) fn into_parts(self) -> (Program, bool) {
        (self.0, self.1)
    }
}

pub(crate) fn checked(program: Program) -> Result<Validated, Vec<Diagnostic>> {
    let (errors, guards) = analyze(&program);
    if errors.is_empty() {
        Ok(Validated(program, guards))
    } else {
        Err(errors)
    }
}

/// Report live loan conflicts and moved or uninitialized places, in source-check order.
pub fn validate(program: &Program) -> Vec<Diagnostic> {
    analyze(program).0
}

fn analyze(program: &Program) -> (Vec<Diagnostic>, bool) {
    let mut guards = false;
    let mut times = super::Timings::start();
    let mut errors: Vec<_> = program
        .functions
        .iter()
        .flat_map(|f| loan_errors(f, "E0381", &mut guards))
        .collect();
    times.mark("COLI loans");
    for function in &program.functions {
        for (block, place) in dataflow::place_initialization_errors(function) {
            errors.push(Diagnostic::new(
                "E0384",
                format!(
                    "use of moved or uninitialized place '{}'",
                    function.locals[place.local].name
                ),
                function.blocks[block].span,
            ));
        }
    }
    times.mark("COLI initialization");
    (errors, guards)
}
pub(super) fn loan_errors<'a>(
    f: &'a Function,
    code: &'static str,
    guards: &mut bool,
) -> impl Iterator<Item = Diagnostic> + 'a {
    let (errors, required) = borrow_check::check(f);
    *guards |= required;
    errors
        .into_iter()
        .map(move |e| borrow_check::diagnostic(f, e, code))
}
pub(crate) mod contracts;
pub mod foreign;
