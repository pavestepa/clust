# Extend shared state to named payloads

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Extend the [shared state rules](../semantics/behavior.md#shared-t) from supported scalar and ordered record payloads to named payloads with defined copy and commit semantics. Compare local slots, immutable publication, atomic word transitions and a record-wide lock. Keep escaping callbacks and arbitrary shared object graphs out of scope until separate proofs exist.

## Acceptance

Test consistent snapshots, concurrent writes, nested field updates, failed arithmetic, cancellation and retry. A failed operation must never publish a draft. Verify that observable transitions remain atomic. Measure contention and implementation overhead. Track [strong owners](strong-owners.md) independently.
