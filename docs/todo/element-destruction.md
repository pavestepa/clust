# Verify per-element cleanup with independent allocation counts

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Question

Do packed or growing collections release every committed resource once under failure? The [C9 observations](../../performance/results/2026-12-17/puro-compiler/ownership/observations.json) matched destructor traces on return and panic. The original probes lacked an independent heap leak count.

## Experiment and decision

Grow, replace, partially initialize and discard resource-bearing elements. Inject allocation failures and a panic after each possible commit point. Trace initialized prefixes, destructor identity and deallocations independently. Preserve the observed sequences `209991834567` and `3127` in their original fixtures. Compare against [managed allocation tests](../../cli/tests/commands/managed_vectors.rs) and record live allocations after teardown. Any leak, duplicate release or ordering change rejects the transformation.
