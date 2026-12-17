# Complete standalone COLI storage planning

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Work

Use [provenance](../../compiler/src/coli/provenance.cl), initialization, mutation, identity, foreign retention and liveness across suspension to enumerate legal owned and borrowed choices. Keep a conservative owned representation. Include a small internal view retaining a large allocation and a path with an uncertain final observer. Report the reason for rejected alternatives.

## Acceptance

Force each legal choice on identical input and compare output, identity and cleanup. Reject conflicting mutation while a loan is live. Measure allocations and retained bytes across suspension. Verify the baseline with `--coli-only` independently from [PURO copy selection](copy-timing.md).
