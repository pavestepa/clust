# Test independent strong owners

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Question

Can two owners retain the same payload with a stable identity until the last release? The [C9 ownership probes](../../performance/results/2026-12-17/puro-compiler/README.md#ownership-and-lifetime-limits) rejected `shared Item` with `E0200`. An indexed DAG and read-only metadata cannot establish this property.

## Experiment and decision

Keep the [Rust control](../../performance/puro-compiler/oracle/ownership.rs) with output `770`. Drop one owner, read through the other, then drop the last owner and observe weak invalidation and exactly one destructor. Include escaping owners and shared backing buffers. Record a language gap if no accepted source form expresses the test. Require a language decision before extending the accepted model.
