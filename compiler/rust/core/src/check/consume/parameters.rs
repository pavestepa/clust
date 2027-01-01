use super::*;

/// Consumption selects the default owned entry. A live class input may
/// select a separate entry if its field storage can be proved independently.
pub(in super::super) fn parameter_modes(
    declaration: &a::Function,
    types: &[Type],
    consuming: &Consuming,
) -> Vec<Option<Access>> {
    let mut modes = methods::parameter_modes(declaration, types);
    if let Some(flags) = consuming.borrow().demands.get(base_name(&declaration.name)) {
        for (mode, consumes) in modes.iter_mut().zip(flags) {
            if *consumes != Demand::Borrow {
                *mode = None;
            }
        }
    }
    modes
}
