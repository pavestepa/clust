# Experimental native continuations

Normative sources, in order of precedence: [SPEC.md](../SPEC.md), the [language transition](language-transition.md); current plan and status: [native compiler checkpoints](native-compiler-checkpoints.md). This document refines them for its topic.

The native continuation execution path is the default async backend of the main compiler. Legacy Tokio source syntax is restricted to the historical test runner.

## Supported source

```clust
use core.time.{sleep, yield_now};

fn compute(value: i32): async i32 {
    sleep(1);
    yield_now();
    return value * 2;
}

fn main(): async i32 {
    let first = compute(10);
    return first + compute(11);
}
```

`yield_now()` queues the current continuation at the end of the ready queue. `sleep(milliseconds: u64)` parks it until a monotonic timer deadline. Both are `core.time` wrappers over the compiler intrinsics `yield_now` and `sleep_millis`, which applications should not call directly. Calls remain sequential. The reference interpreters model both operations as immediate completion because they are single-task semantic oracles, not wall-clock runtime simulators.

The compiler infers suspension transitively over selected MIR call entries, including recursive calls and specialized generic functions. Checked scalar frames hold typed initialized slots; local references are not retained. Dead values are cleared before suspension using success and panic edge liveness. Nested calls return results through typed single-consumption continuations without recursively running the native executor. A non-suspending call retains its ordinary Rust ABI. The worker sleeps only if no phase is ready.

Resource-bearing programs use owner-local, stable allocated frames. Each slot retains its existing MIR initialization state and initialization stamp. Class payloads, owning collections such as `Vec<T>`, owned parameters and owned results survive a wait without cloning. Borrowed class receivers can call suspending methods: the parent frame stays alive in the child's typed completion callback until the loan ends. The existing drop glue executes explicit cleanup edges, including partial class construction and panic unwinding. Destructors themselves must remain synchronous. See the [resource example](../examples/clust_continuations_resources/main.cl).

The frame owner never crosses threads. It holds the stable allocation through raw storage rather than moving a self-referential Rust object; COLI and the verified MIR continue to control every source loan. The generated code checks that all owned slots are vacant when a frame finishes. An unexpectedly abandoned local frame fails closed rather than silently losing its explicit cleanup obligations. The scalar-only path retains its safe typed option slots. No `Send` or `Sync` implementation is added for resource frames.

Generated native async applications embed the continuation and platform I/O drivers, with compiler-owned Cargo dependencies on rustix and io-uring where applicable. They have no Tokio dependency. The runtime crate defaults to the native implementation; `legacy-tokio` is an explicit opt-in for historical tests and benchmarks.

## Current limits

- A portable owner worker schedules local phases. A work-stealing pool executes only verified synchronous scalar-only jobs; resource frames stay local; eligible synchronous scalar loop calls inside a suspending function can execute as worker phases. `CLUST_WORKERS` configures the pool, and `CLUST_TASK_DIAGNOSTICS` reports its activity.
- Owned scalar and resource values, pinned scalar loans and borrowed class receivers are supported. Bare pointers across suspension, general borrowed results/storage and unsupported indirect callable targets are rejected conservatively. Frame slots are not compacted by phase yet.
- `spawn(call)` defers a direct call. It can transfer eligible owned inputs or use [linked objects](semantics/behavior.md#several-children-in-one-parent). A linked child stays on the parent's scheduler and can read several class inputs or update one, alongside scalar inputs. Several children can read the same object or write to paths that COLI proves independent. The parent must wait on each linked handle before leaving its scope. On failure or cancellation, cleanup waits for all live children before releasing the parent objects.
- `Task<T>.is_finished()` observes completion without releasing a linked loan. Both `join()` and `cancel()` consume the handle and wait for cleanup, including descendants. A completing task cancels and drains its remaining child scopes before publishing its result. Dropping an unjoined handle requests cancellation. Results may be scalars or plain-data aggregates; ownership-bearing results remain pending. A running CPU job or submitted blocking file request must finish before its resources can be returned. The [library task group](stdlib-concurrency.md#bounded-task-groups) schedules indexed jobs and returns the first reported error. A lexical group construct and general fault aggregation remain separate language questions.
- Bundled `core.fs` exposes owned file handles and bounded offset reads and writes through the selected driver. `core.net` exposes owned IPv4 TCP listeners and streams, cancellable accept/connect/receive/send, and exact-read/all-write helpers. File open/create and close are synchronous FFI operations; TCP listener setup is a synchronous platform bootstrap step. General socket types, DNS and other platforms remain pending.
- The old Tokio backend remains unchanged for regression tests and comparison; it still supports its original distinct source subset.
- The native scheduler retains owned continuation closures, not Rust Future values. Generated yield sites enqueue the existing frame through Runnable. See [frame and scheduler optimizations](runtime-optimizations.md).
- The standard console output operations remain synchronous. General blocking-call classification and a general blocking pool have not been implemented; the readiness drivers have a dedicated regular-file worker.

## Platform I/O drivers

The owner scheduler accepts owned `IoRequest` transitions and schedules their typed completion callbacks. The Linux `UringDriver` uses `io-uring` 0.7.15 with ordinary owned descriptor leases, stable boxed connect addresses and initialized boxed buffers. Supported operations are single-shot TCP accept/connect/receive/send and explicit-offset file read/write. Asynchronous file open/close submission is not implemented. EOF, short transfers, negative CQE results and invalid ranges are handled without discarding the owned buffer.

The bounded submission and operation tables allocate unique non-reused tokens. A completion removes exactly one matching record; an unknown token, dropped SQE or unexpected CQE produces a driver error. Task cancellation selects matching requests through the cancellation tree; unrelated requests remain active. Kernel cancellation tokens are distinct from target tokens, and at most one cancellation is submitted per outstanding target. The target's own terminal CQE, not the control CQE, releases its descriptor/address/buffer. If a cancelled accept succeeds in a race, its accepted descriptor is closed rather than published. An ordinary runtime exit drains the driver. If an error or unexpected unwind leaves outstanding requests, the driver fails closed rather than releasing possibly kernel-visible memory. The scheduler checks required ring features/opcodes at startup.

`clust_runtime::io::IoDriver` exposes the same request/completion protocol and cancellation drain on supported platforms. It can select an explicit backend or `Backend::Auto`:

| Platform | Preferred | Fallback on denied or unsupported initialization | Explicit comparison backend |
| --- | --- | --- | --- |
| Linux | io_uring | epoll | poll |
| macOS | kqueue | poll | poll |

Fallback is selected before any request starts and exposes the actual backend and reason. It does not retry a live driver failure or hide resource exhaustion/invalid configuration. Generated async programs use automatic selection and support `CLUST_IO_BACKEND` and `CLUST_IO_DIAGNOSTICS`. See the runnable [TCP example](../examples/tcp_echo/main.cl).

Readiness drivers queue operations by descriptor and read/write interest. They retain
descriptor leases and assign distinct tokens so stale events cannot address a reused
descriptor. Multiple accepts and independent read/write interests share registrations.
Admission and per-event processing are bounded. On macOS, kqueue uses one-shot filters
for application sockets and persistent filters for the file and worker wake sockets.

The driver establishes nonblocking mode before transfers, including accept and connect.
A readiness-only wait leaves the flags of a library-owned socket unchanged. A host that
controls all aliases of a stream can [reuse its setup](runtime-optimizations.md#r1-reuse-nonblocking-mode-for-an-owned-stream)
across buffered transfers. Reusing the descriptor number alone never authorizes reuse.
Keep all handles sharing the same open file description in nonblocking mode while the
driver owns transfers on that stream.
Connect checks the terminal socket error on write readiness. macOS suppresses SIGPIPE
for socket sends.

The [native PURO Todo server](runtime-optimizations.md#combined-transfers-and-adaptive-scheduling)
uses ready phases and outstanding I/O to choose a turn of 16 or 64 phases. The general
`run_with_driver` entry keeps the standard 64-phase limit. Both preserve explicit yields.

Regular files use a dedicated blocking worker with bounded admission, owned buffers
and a wake socket. Cancelling queued socket requests returns their resources immediately.
Queued file jobs check for cancellation before starting or retrying a syscall. A running
syscall must finish before the owner can recover its resources.

## Validation and benchmark

```sh
cargo test --workspace --locked --offline
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --all-features --locked --offline -- -D warnings
cargo test -p clust-runtime --no-default-features --locked --offline
cargo run -p clust-runtime --features legacy-tokio --example compare_continuations --release --locked --offline
```

Local verification includes the workspace regression suite, class/collection/panic/partial-construction continuation cases, and portable driver/mock tests. The native-only runtime excludes Tokio. The Linux dependency graph includes `io-uring` and `rustix`. The Linux driver, tests and network benchmark cross-check with Rust 1.88 for `aarch64-unknown-linux-gnu`. Real ring integration tests are explicitly ignored by the ordinary workspace run. Linux CI always tests epoll/poll and automatic selection, and runs the real io_uring tests when the probe selects Uring; if the probe selects Epoll, it records a skip notice rather than claiming a ring pass:

```sh
cargo test --locked -p clust-runtime --no-default-features --test uring -- --ignored
cargo test --locked -p clust-runtime --no-default-features --test readiness
cargo run --locked -p clust-runtime --no-default-features --example probe_io
cargo run --locked -p clust-runtime --features legacy-network-bench --example compare_tcp --release
```

Verified locally on 2026-11-26: the full macOS workspace regression run exited zero. The 11 continuation CLI tests, MIR suspension test and five portable runtime tests passed on Rust 1.88. In an ARM64 Linux container, the same 11 CLI tests and six runtime/mock tests passed. The three real kernel tests failed at ring initialization with `EPERM` when explicitly attempted; they are not reported as passing. Formatting, workspace Clippy and Linux-target runtime Clippy passed.

The historical scheduler microbenchmark compares one native worker with Tokio's current-thread executor and with the existing multi-thread executor restricted to one worker, using the existing `tokio_support::spawn` adapter. Seven alternating measured rounds follow a warm-up for each backend. Each runs 1,024 logical tasks with 128 cooperative yields, retains one result per task and validates the same aggregate result. This measures scheduler overhead, not generated Clust code, socket or file I/O, cancellation, or task scope overhead. The harness predates native task handles and uses test-only result cells. No runtime performance superiority is implied.

Initial local release observation before resource-frame/driver integration (2026-11-26, arm64 macOS, Rust 1.100.0, Tokio 1.54.1):

| Backend | Median | Range (7 rounds) |
| --- | ---: | ---: |
| Native continuation | 3.559 ms | 3.486–3.636 ms |
| Tokio current-thread | 3.008 ms | 2.913–3.153 ms |
| Legacy Tokio multi-thread (one worker) | 3.313 ms | 3.289–3.365 ms |

The native prototype took about 7% longer than the legacy multi-thread configuration and 18% longer than the current-thread configuration on this workload. This is a baseline, not a Linux I/O benchmark; results will vary with hardware and runtime versions.

### TCP loopback comparison

The harness uses 16 simultaneous client connections, 256 request/response echoes per client, 128 bytes per message, TCP_NODELAY at both ends, and one runtime worker. Each client verifies every echoed payload. A warm-up and five measured rounds rotate backend order and report median end-to-end throughput and pooled per-message round-trip latency percentiles. Clients are identical blocking threads in all configurations. The native server uses the runtime completion protocol with the selected I/O backend; the old server uses Tokio's actual multi-thread builder with one worker and the existing task adapter. This is a Rust runtime harness, not a generated Clust network application. These are small-loopback workload measurements, not general performance claims.

On 2026-11-27, native macOS ARM64 (Rust 1.100.0, Tokio 1.54.1) measured:

| Backend | Median | Throughput | p50 RTT | p95 RTT | p99 RTT |
| --- | ---: | ---: | ---: | ---: | ---: |
| Native kqueue | 17.045 ms | 240,302 messages/s | 63.6 us | 80.2 us | 98.9 us |
| Native poll | 16.888 ms | 242,535 messages/s | 63.4 us | 78.7 us | 92.5 us |
| Legacy Tokio | 16.349 ms | 250,528 messages/s | 65.2 us | 75.6 us | 82.8 us |

On the same machine in an ARM64 Docker Desktop Linux 6.10.14-linuxkit container (Rust 1.88, Tokio 1.54.1), ordinary Docker security returned `EPERM` from io_uring initialization. Automatic selection reported Epoll and successfully completed the benchmark without changing the container security policy:

| Backend | Median | Throughput | p50 RTT | p95 RTT | p99 RTT |
| --- | ---: | ---: | ---: | ---: | ---: |
| Native epoll | 21.545 ms | 190,116 messages/s | 80.9 us | 101.1 us | 134.5 us |
| Legacy Tokio | 22.100 ms | 185,337 messages/s | 87.7 us | 107.5 us | 135.6 us |
| Native io_uring | Not measured | Not measured | Not measured | Not measured | Not measured |

The reported native epoll median is about 2.5% shorter than legacy Tokio in this run. On macOS the measured kqueue and poll medians are about 4.3% and 3.3% longer than legacy Tokio. The five readiness integration cases (backend selection, partial TCP/accept/timer progress, independent socket directions, offset files, and cancellation/admission) and the unavailable-error classification test passed with Rust 1.88 on macOS and in the ordinary Linux container. The Linux run additionally passed all five portable continuation tests and the ring operation mock test (12 tests total), and `probe_io` reported `Epoll` with the original permission-denied reason. Real io_uring remains unavailable in that environment.

The macOS workspace regression run completed without failures. The loopback test was run separately with local networking allowed because the build sandbox prohibits TCP bind; it passed. The final 11 native continuation CLI tests, formatting check, workspace Clippy and Linux-target Clippy also passed.

By default the benchmark compares kqueue/poll/Tokio on macOS and auto-selected native I/O/epoll/Tokio on Linux (duplicate backends are omitted). Use `-- --epoll`, `-- --uring`, `-- --kqueue`, `-- --poll`, `-- --auto`, or `-- --tokio-only` to select one comparison explicitly. The forced `--uring` mode requires a permitted Linux host.

## Task scopes and TCP verification — December 2, 2026

Native Clust loopback tests exercise a Clust client/server, split reads, exact reads, all-write helpers, cancellation of a pending accept, descendant cancellation of a pending receive, peer EOF after cleanup, and joined child failure. On macOS, all eight readiness tests passed through kqueue and poll, including a 256 KiB transfer under a small socket send buffer with delayed peer reads. The same backpressure case passed in an ordinary offline ARM64 Linux container using Rust 1.88: four runtime unit tests, six portable scheduler tests, eight readiness tests and both generated Clust TCP tests passed. The probe selected Epoll because io_uring initialization returned `EPERM`; no container security settings were changed. The Linux runtime and generated TCP program also passed cross-target checking. Real io_uring connect and selective cancellation have dedicated ignored integration tests for a permitted Linux host; they have not been executed successfully in this environment.

The common task completion path with no remaining descendants does not allocate a drain callback or schedule another drain phase. A regression drains 512 abandoned child tasks before making the parent result visible.

The [task lifecycle probe](../performance/task-scope/README.md) separately measures 4,096 immediate joined children and 4,096 abandoned timer children. One local macOS arm64 release observation measured 0.589 ms and 0.848 ms median, respectively. These workloads are different, the machine was also running development checks, and the values are not a controlled comparison or generated-program performance claim.

## Next milestone

The [runtime migration](todo/runtime-in-clust.md) depends on [I/O driver validation](todo/io-driver-validation.md), ownership and cleanup evidence. The open work covers [owned task results](todo/resource-task-results.md), [lexical task groups](todo/task-groups.md), [channels](todo/channels.md), [shared state](todo/shared-state.md) and [worker mobility](todo/worker-mobility.md). Resource phases remain owner-local until their kernel, ownership and cleanup invariants hold.
