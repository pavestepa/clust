# Resolve the weak-vector LLVM discrepancy

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Branch resolution, 25 December 2026

The native emitter now routes synthetic weak drop targets through the element adapter. A fresh fault flag isolates each destructor from any pending failure. The [frozen compiler](../../performance/results/2026-12-25/puro-global/raw/g0-verify.json) matched the Rust emitter at execution time but differed in LLVM for all 20 controls. The [candidate](../../performance/results/2026-12-25/puro-global/raw/verified-verify.json) matched both LLVM bytes and execution in every case. The controls combine five cleanup paths, both arithmetic modes and PURO on and off. The two double-failure paths reached real SIGABRT in child processes. The [command regression](../../cli/tests/commands/managed_vectors.rs) also checks cleanup order after replacement.

## Evidence

[Two C9 cases](../../performance/results/2026-12-17/puro-compiler/README.md#additional-ir-mismatch) outside the frozen inventory produced different LLVM. The Rust implementation emitted a fault wrapper. The port called the weak drop helper directly. The recorded panic returned 101 with output `12`. The [double-panic probe](../../performance/results/2026-12-17/puro-compiler/ownership/double-panic.json) redirected abort to an observer returning 86.

## Work and acceptance

Reproduce on the current revision in both target modes. Compare [weak lowering](../../compiler/src/llvm/ir_weak.cl), [drop glue](../../compiler/src/llvm/ir_glue.cl) and the Rust control. Exercise normal replacement, a first destructor failure and a second failure during unwind. Check invalidation, cleanup of remaining elements, preserved first fault and the real abort path in an isolated process. Resolve the difference or document a verified equivalent lowering. Keep inconclusive cases outside speed claims.
