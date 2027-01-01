# Ownership and lifetime inference

[returns.cl](returns.cl) derives result origins and writes. [provenance.cl](provenance.cl) tracks borrowed places. [validation.cl](validation.cl) constructs `Checked`, verifies moves and loan conflicts, and checks initialization and cleanup before publishing a graph. [suspension.cl](suspension.cl) records which boundaries can suspend. PURO consumes these facts only after successful validation.

[Linked task analysis](linked_tasks.cl) follows each active handle from `spawn` to its own `join()` or `cancel()`. For each parent operation and sibling publication, compare the reachable objects and fields against the child's possible accesses. Preserve shared reads and independent writes. The [Rust implementation](../../rust/core/src/mir/suspension/linked.rs) checks the same rules. See the [application contract](../../../docs/semantics/behavior.md#several-children-in-one-parent) and [regressions](../../../cli/tests/local_aliases.rs).

[All compiler phases](../README.md)
