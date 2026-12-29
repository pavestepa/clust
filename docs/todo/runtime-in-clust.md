# Rewrite the runtime in Clust and measure performance

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Hypothesis

Clust can specialize task and buffer lifetimes across runtime calls, reducing allocation traffic or scheduling cost. Compare that change with the current [Rust runtime](../../runtime/src/README.md). A language change alone gives no speed guarantee.

## First control

Use the [matching release runtime](../../compiler/README.md#build-and-verify) from the repository root.

```sh
CLUST_RUSTC=/missing/rustc CLUST_CARGO=/missing/cargo target/release/clust run examples/clust_continuations_resources/main.cl --release
```

The [fixture](../../examples/clust_continuations_resources/main.cl) combines owned resources with a yielding child and a timer. The current Rust runtime prints `40`, `1` and `1` on separate lines as the resources drop. The process exits with status 0. Keep this trace as a first regression check.

## Port in measurable steps

1. Freeze a testable boundary around the [frame ABI](../../runtime/src/native_frame.rs), [LLVM declarations](../../compiler/src/llvm/ir_runtime.cl) and [resume operations](../../compiler/src/llvm/ir_frames.cl). Record symbol names, layouts, ownership on entry, result codes, failure edges and cancellation signals. Identify primitives that cannot yet be expressed in safe Clust.
2. Link one unchanged application object separately with each runtime. Start with frame creation, completion, yield and the owner queue. Add timers, child calls, task cells, join, cancellation and descendant draining. Port worker dispatch after owner-local semantics agree.
3. Move portable I/O orchestration and buffer ownership behind a small platform interface. Keep OS calls, raw allocation and unavoidable synchronization primitives isolated and documented. Cover short transfers, cancellation racing completion and descriptor reuse. Inventory [text](../../runtime/src/text.rs), [shared state](../../runtime/src/shared.rs) and allocation helpers before declaring the port complete.
4. Verify stable addresses, owner affinity, original panic edges and exactly-once cleanup against [runtime invariants](../runtime-invariants.md). Run [frame tests](../../runtime/tests/native_continuations.rs), [yield allocation tests](../../runtime/tests/yield_allocations.rs), [readiness tests](../../runtime/tests/readiness.rs) and [CLI cases](../../cli/tests/commands/native_continuations.rs). Run on macOS and Linux, recording the [actual I/O driver](io-driver-validation.md).

## Performance decision

Measure yield, spawn/join, timers, file, TCP, in-memory Todo and PostgreSQL at matched concurrency, request bytes, worker counts and database pool sizes. Start with the same object and ABI. Report any whole-program specialization separately. Compare throughput, p50 and p99 latency, CPU, allocations, retained bytes, peak RSS and executable size. Include idle and saturated runs.

Publish per-workload regressions and remaining foreign dependencies. Keep Rust available until behavior agrees and a repeatable gain survives a representative service workload. If the ABI prevents a fair comparison, resolve that constraint before attributing a difference to Clust.
