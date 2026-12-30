# Rewrite the runtime in Clust and measure performance

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#system-subset-and-runtime-port)

## Hypothesis

Clust can specialize task and buffer lifetimes across runtime calls, reducing allocation traffic or scheduling cost. Compare that change with the current [Rust runtime](../../runtime/src/README.md). A language change alone gives no speed guarantee.

## Initial native ABI inventory

On Darwin arm64 the release archive at `60cf0f9` exposes eleven unmangled `clust_` entry points. Recheck with `nm -gU target/release/libclust_runtime.a` and compare against [LLVM frame emission](../../compiler/src/llvm/ir_frames.cl), [shared state](../../compiler/src/llvm/ir_shared.cl) and [text operations](../../compiler/src/llvm/ir_expr.cl). This inventory excludes the separate service host. Internal Rust types are not a foreign layout contract.

| Provider | Symbols | Required behavior |
| --- | --- | --- |
| [Frames](../../runtime/src/native_frame.rs) | `clust_runtime_root_v1`, `clust_runtime_root_v2` | Keep root address, fault byte, result and resume callback valid until drain. Set the fault byte on driver failure. Version 2 permits a child slot retained by the parent until pop. |
| [Task ownership](../../runtime/src/native_frame.rs) | `clust_task_drop_v1` | Consume a live handle through its slot once. Join and cancellation consume the same right. |
| [Worker allocation](../../runtime/clust/worker_packet.cl) | `clust_worker_packet_v1` | Return null on allocation failure, otherwise zero at least one byte even for a zero-size request. The packet owner calls `free` once after completion or cleanup. |
| [Text](../../runtime/src/text.rs) | `clust_text_join_v1`, `clust_text_finish_v1` | Borrow two UTF-8 ranges. Retain the joined bytes until executable drain. Return null on failure and finish only after all users have stopped. |
| [Shared state](../../runtime/src/shared.rs) | `clust_shared_new_v1`, `clust_shared_load_v1`, `clust_shared_commit_v1`, `clust_shared_retain_v1`, `clust_shared_drop_v1` | One strong reference per owning slot. Load n aligned u64 lanes. Commit compares n expected lanes and replaces them with n new lanes atomically, returning a byte. Preserve acquire loads, acquire-release success and acquire failure for a single word, and coherent snapshots for larger records. |

`Resume(frame, fault, result, request) -> u32` uses the C ABI. The request fields in declaration order are a u64 delay or byte count, child pointer, nullable resume pointer and result pointer. Freeze those offsets with target probes before replacing frame dispatch. Status 0 pops, 1 requeues, 2 sleeps, 3 pushes an owned child, 4 spawns, 5 joins, 6 cancels, 7 offloads a packet and 8 pushes a parent-owned child. Check lifetime and cleanup on every edge, including diagnostic replay after worker failure.

The [complete Clust provider](../../runtime/README.md#native-clust-runtime) also exports a [v3 root and service ABI](../../runtime/clust/native.h). Only v3 accepts status 9. Request.child points to a transfer descriptor and Request.result points to a signed 64-bit completion slot. The descriptor borrow ends after submission. A pending read keeps its pinned destination and a private staging buffer until delivery or cancellation. The separate Rust PointTable and BufferFrame are Rust methods with no C export contract. New native hosts use the Clust table and buffer functions directly.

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
