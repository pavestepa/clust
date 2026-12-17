// Test-only crate built from a separate copy of the matched core.
// The appended probe exposes preparation without changing the host API.
include!(concat!(env!("OUT_DIR"), "/compiler/rust/core/src/lib.rs"));
