# Evaluate independent accumulators and SIMD on more loops

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

Independent accumulators can improve nonperiodic reductions where [existing loop hints](../../performance/results/2026-12-15/deep-optimizations/README.md) have limited benefit.

## Experiment

Compare current lowering, independent accumulators and target-specific vectorization across lengths, strides, tails and alignments. Exercise checked and wrapping arithmetic separately. For descriptor hoisting require proven origins. Keep mutable, escaping or ambiguous inputs conservative unless independently justified. Inspect [loop IR](../../compiler/src/llvm/ir_loops.cl) and generated code.

## Decision

Require identical bounds checks and first overflow, including short tails. Publish runtime, code growth and compile cost on each tested CPU. Adopt only profitable shapes with a verified fallback.
