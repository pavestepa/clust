# Recompute only affected functions

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

A worklist keyed by function inputs and summaries can reduce repeated checks in [body feedback](../../compiler/src/check/bodies.cl). The [912.04 MB live observation](../../performance/results/2026-12-17/puro-compiler/p11/README.md) includes objects from earlier phases. Cached summaries can also increase retained memory.

## Experiment

Compare full recomputation with invalidation after a local edit, a changed signature, a changed dependency and an edit inside a recursive group. Recheck a changed body, then propagate changed summaries to callers until the affected group converges. Include unchanged callers, deleted edges and a change that introduces an error. Distinguish work within one invocation from caching between builds.

## Decision

Require identical diagnostics, verified graphs and emitted code on fresh and edited inputs. Record visited functions, invalidation depth, elapsed time, live bytes and RSS, including the cache. Reject any stale result. Compare scale behavior in [large projects](project-scaling.md).
