# Connect JSON validation, projection and encoding

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

Verified library contracts could let an HTTP consumer read selected fields without storing a complete JSON object.

## Experiment

Follow one [Todo route](../../performance/todo/README.md) from request bytes through validation, projection, database binding and response encoding. Compare retained and projected versions with the same wire format. Include invalid trailing fields, escaped text, repeated observations, delayed consumption, cancellation and extraction into helpers. Force full validation even when a field is unused.

## Decision

Require identical response bytes, database effects, first failure and cleanup. Measure allocations per request, retained bytes, throughput, p99 and build cost before proceeding to [service acceptance](native-acceptance.md).
