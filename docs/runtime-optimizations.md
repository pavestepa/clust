# Native scheduling and frame placement

## Yield and frame layout

The generator implements `Runnable` on each scalar frame. A yield writes the next program counter and puts the same owned box at the tail of the ready queue. Resource frames requeue their owner-local wrapper, retaining the stable payload address. That wrapper saves the cancel context, fault location and unwind edge for the next resume. Timers retain the same runnable until wakeup. Queue growth, frame creation, nested-call completions and task submission can still allocate.

In the scalar backend, the frame contains parameters, suspension destinations and the union of MIR locals live across any suspension on either the success or unwind edge. Other scalar slots use temporary storage in the current resume invocation. Resource frames retain their original slot, loan and cleanup layout.

## Compile-time worker selection

The compiler checks the transitive synchronous scalar call graph for mobility. A cycle in an eligible callee's control-flow graph identifies a loop that may justify worker dispatch. In the owner-local backend, a direct call from a suspending function can then send its scalar arguments to the worker pool. The owner retains the task frame, receives the result and resumes at the original success or fault edge. The compiler keeps callers with views or raw pointer slots on the owner for this optimization. Straight-line scalar calls inside the same function execute inline. Explicitly spawned eligible scalar jobs retain their existing worker path.

Loop presence estimates potential work. For small iteration counts dispatch can cost more than executing the loop locally. Cancellation remains cooperative while a worker finishes an admitted synchronous call.

## Batched ring submissions

One poll borrows the submission queue once, fills available entries within the outstanding request limit, publishes them together, then flushes. Each operation owns its buffers and descriptor through its terminal completion. Cancellation flushes and reaps after groups of up to 32 control submissions. The existing full-queue retry and partial-submission handling also apply to batches. A control completion never releases the target buffer.

## PURO service plans

[Current plan and status](native-compiler-checkpoints.md#puro-async-runtime-and-scheduling) · [R345c measurements](../performance/results/2026-12-25/async-combined/README.md) · [Earlier stages](../performance/results/2026-12-25/async-runtime/README.md)

The [Todo host](../performance/todo/async_pg/src/native.rs) supplies the connection state
machine and selects the generated Clust handler pair. The first two optimizations apply
at this boundary. A standalone Clust application does not automatically acquire them.
The [build script](../performance/todo/async_pg/build.rs) checks the PURO handler definitions
and conservatively disables local continuation selection if the module contains a resume
entry or runtime root. [Native C exports](../compiler/src/llvm/ir_emit.cl) already reject
suspension. These checks cover Clust suspension only. They cannot establish the behavior
of arbitrary foreign functions. Storage, bounded work and scheduling are host obligations.

### R1. Reuse nonblocking mode for an owned stream

A PURO host that controls the flags of all stream leases on its driver can call
`Driver::reuse_stream_setup` before dispatch. The [readiness driver](../runtime/src/io/readiness.rs)
sets nonblocking mode on the first buffered transfer and caches a weak reference only after
success. A direct-mapped table has at most 4,096 entries. A hit requires identical Arc allocation
identity. A reused descriptor number, a new Arc or an evicted entry triggers setup again.
The weak reference retains no descriptor. An idle socket needs no registration.

The opt-in requires exclusive control of nonblocking mode, including any duplicated handles
sharing the open file description. Unknown callers keep setup on admission. Accept and connect
keep their previous behavior. Readiness waits on library-owned sockets never change flags.
File operations and io_uring do not use the cache.

### R2. Finish a completed local operation

The synchronous test map releases its borrow before finishing the reply in the same phase.
This returns the single test slot without a queue turn. At most one response is prepared before
returning an I/O step. The previous path could hold the slot while other clients joined the
pool queue. Measured gains include reduced contention in that adapter. PostgreSQL sessions
still wait for libpq completion. Explicit yields, cancellation and joins retain their ordering.

The independent R2b experiment calls `BufferedSocket::send_local` for one bounded continuation
after the last nonempty write. The driver's completion is already running on the owner.
Short and interrupted transfers still issue new requests. A zero-length send always returns
a queued phase. The regular `send`, `send_all` and `receive_exact` APIs keep their queue boundary.
Only the research build selects R2b.

### R3. Check a scalar decision on the completion path

[The native pass](../compiler/src/llvm/ir_effects.cl) examines verified C exports with
PURO enabled. [Emission](../compiler/src/llvm/ir_emit.cl) requires the same result from the
physical graph when the ABI rebuilds it. The initial proof accepts at most 64 blocks and
64 locals. It rejects suspension, return loans, non-scalar storage, borrowed parameters,
calls and operations that might fault under checked arithmetic. A backwards fixed point
marks returns and their predecessors only when all possible success successors are marked.
Cycles and reachable unwind exits cannot pass. Scalar end-storage blocks need no destructor.
The pass leaves all existing return and fault code intact.

Only optimize mode emits the LLVM comment `; clust.puro.resume.v1 @symbol` in the
compiler's direct output. The host checks it before invoking Clang. A stripped or missing
marker disables local execution. `CLUST_PURO_EXPLAIN=1` prints eligibility or the first
reason for rejection. Analyze mode emits explanations without granting the optimization.

The [generated policy](../performance/todo/async_pg/http.cl) examines the buffered suffix
and response status. Both remain fixed during the exclusive send. In the R3 build a
non-closing response with no buffered suffix can spend **one** credit after its final
successful nonempty write. The next step is a receive. The owner cannot run a second
request inline. Pipelined input, closing responses and unproven exports use the regular
FIFO boundary. Short writes remain pending. A failed transfer still closes the connection.
The Rust adapter retains responsibility for socket ownership, the lack of an observable
intermediate yield or cancellation point and the credit. This is a narrow contract for
one host boundary. It does not derive arbitrary async I/O plans from Clust source.

### R4. Keep the completion inside the transfer frame

`BufferedSocket::send_compact` specializes the exact-transfer loop on the completion
type. The driver owns the callback and original output buffer in flight. Moving the
continuation into a partial retry or the final queued phase removes one separate callback
box. The frame itself can still allocate on each retry. A queued final callback, including
an empty send, retains FIFO ordering and the readiness timestamp. The test allocator counts
the Rust continuation in isolation. It excludes the pre-existing input and output buffers,
driver, allocator metadata and generated code.

### R5. Bound ready turns and signal worker results

`run_scheduled` selects an owner policy. Standard uses 64 ready phases per
turn. ShortBatch uses 16 and retains the original worker, timer and driver quotas.
WorkerWake keeps the standard budget. The first offload lazily registers a nonblocking
socket pair on readiness drivers. Workers publish into the existing channel before writing
a byte. A full socket already signals readiness. The owner drains at most 256 bytes per
event and requests another turn if it might have missed the channel publication. Both
wake descriptors use persistent level-triggered registrations. Worker signals consume no
user I/O admission capacity. The 2 ms watchdog still bounds waits if signaling fails or the
backend has no wake descriptor. With no pending I/O the scheduler can wait on the channel
directly. Only the original Send closure runs remotely. Socket state, task frames,
cancellation tokens and completion callbacks stay on their owner.

### Combined transfers and adaptive scheduling

The native PURO Todo server defaults to [R345c](../performance/results/2026-12-25/async-combined/README.md).
It selects `Schedule::AdaptiveIo` and uses the load hint for verified sends. The COLI
adapter and general `run_with_driver` entry retain `Schedule::Standard`. Build the
server with `TODO_RUNTIME_STAGE=r2` to reproduce the earlier PURO baseline.

The [reply path](../performance/todo/async_pg/src/native.rs) chooses the transfer
before submitting the send. It samples the owner's load hint once. The same callback
owns the stream through every partial retry, even if the budget changes in the meantime.

| Condition in the default build | Transfer | Successful completion |
| --- | --- | --- |
| COLI handler or missing PURO resume proof | `send` | Queue the callback. |
| Verified PURO handler with a buffered suffix, closing response or no local preference | `send_compact` | Queue the callback in FIFO order. |
| Verified PURO handler with no suffix, an open connection and local preference | `send_local_compact` | Submit one receive after the final nonempty write. |

An empty send always queues the callback. A failed transfer ends the connection.
Only the last case may skip a queue turn. It cannot parse another request inline
or bypass an explicit yield.

`Schedule::Adaptive` samples the runnable queue after collecting completions and timers.
At 16 or fewer ready phases the budget becomes 16. At 32 or more it becomes 64.
Between thresholds it retains its previous value, initially 64. Neither timer nor
I/O admission quotas increase. `run_scheduled_with_budget` publishes the initial
budget and changes to the owner. Its local preference is a hint, with no authority
over explicit waits, user-visible yields or cancellation.

`Schedule::AdaptiveIo` also asks the driver for the number of outstanding requests.
On readiness drivers this includes queued submissions and pending operations. The
following rules use a one-turn capacity of 64. The sum is a load estimate and does
not need to equal the number of open connections.

| Ready state | Ready plus outstanding | Turn limit | Eligible send completion |
| --- | --- | ---: | --- |
| Sparse | At most 64 | 16 | Queue |
| Bulk | At most 64 | 64 | Queue |
| Sparse | Above 64 | 64 | Queue |
| Bulk | Above 64 | 64 | May resume locally |

Keeping the ready state separate from the turn limit prevents many inactive sockets
from enabling local work by themselves. A driver without an outstanding count retains
the queue-only policy. The workload size, connection count and benchmark mode are
never passed to the scheduler.

Both adaptive policies gate the R5 worker signal. Only an owner about to wait on I/O
with outstanding offloads arms the gate. The owner checks the result channel once
more after arming. A worker publishes its result before atomically clearing the gate.
Only the first worker that saw an armed gate writes to the wake socket. The owner
disarms on every return from the wait, including errors. The 2 ms watchdog remains.


### R6. Separate owner scaling from transport

The [owner sweep](../performance/todo/async_owners.py) distributes existing streams
round-robin across isolated server processes. Each connection has its own ID. In memory,
the maps are independent. In database mode all processes share a disposable cluster and
split a fixed connection pool evenly. The driver is explicitly selected. An unavailable
backend fails the run. The standalone Darwin assembly server is eligible only for
in-memory Darwin samples. Compare identical owner counts and transports. One client
process can saturate before the servers do. The sum of per-process RSS peaks bounds the
combined peak from above.


### Bounded request and reply streams

[Plan and decisions](native-compiler-checkpoints.md#r7-through-r13-specialization-study) · [Measurements](../performance/results/2026-12-26/stream-specializations/README.md) · [Implementation](../runtime/src/io/readiness/framed.rs)

A synchronous handler can use the [read-only export ABI](ffi.md#borrowed-byte-buffers)
independently of its scheduler. The C caller lends each initialized range for the
duration of the call. The Todo adapter passes headers and bodies directly and
writes replies to the owned output buffer through checked append operations.
Decoding a title still materializes owned data. No foreign pointer becomes part
of an outstanding operation.

The optional `framed::Owner` manages a fixed set of nonblocking streams and
calls a concrete `Service` with mutable per-stream state. A handler can request
more bytes, return a reply with explicit consumed and written lengths, or close.
The owner checks these lengths, retains the suffix and resumes partial sends at
their previous offset. A blocked send switches interest to writability. Explicit
cancellation unregisters the socket and retires the token. Tokens are local to
one poller and are never reused.

The FIFO processes at most 64 distinct ready streams per turn. With fusion
enabled, one successful read can proceed directly through one handler call
and one send attempt. A suffix, short write or interrupted call returns to the
queue. A connection cannot use this shortcut to drain its whole pipeline.
Choose either separate buffers or small, bounded arrays in the stream allocation.
The indexed option maps one-based tokens directly to slots. On kqueue only this
owner can keep level-triggered read filters armed between replies. Writes still
use one-shot filters. The ordinary task driver retains its own registration rules.

Darwin permits a separate optimization when a caller owns the socket settings.
The framed owner can set `SO_NOSIGPIPE` once during construction. On the regular
driver, `Driver::reuse_send_setup` enables a bounded weak lease cache. It applies
the option at the first send and retries after a cache collision, a new lease
or a failed setup. An observed descriptor number alone never establishes identity.
The cache does not keep a descriptor open. Receive-only operations and readiness
waits for other libraries do not change this option. Linux uses per-call
`MSG_NOSIGNAL` and needs no such cache.

Choose the ordinary driver for accept loops, explicit yields, timers, task joins,
worker jobs and application-level suspension such as PostgreSQL. There is no
automatic conversion of arbitrary async code to this owner. The experimental
adapters select it only for preconnected memory-backed sessions. The R12 table
is an application storage choice. R13 selects a bounded four-byte delimiter
search on NEON targets with a scalar tail and a portable fallback.

## Verification

- `cargo test --locked --workspace` covers generated native programs, faults, cancellation and the allocation counter. The isolated allocator test compares one yield with 65,536 yields. The mixed resource/scalar CLI test checks the result, owner cleanup and the number of worker submissions.
- `cargo run --release --locked -p clust-runtime --features legacy-tokio --example compare_continuations` compares 1,024 runnable frames yielding 128 times with two single-worker Tokio configurations. It measures the scheduler in isolation from generated application code and I/O.
- On a Linux host permitting io_uring, run `cargo test --locked -p clust-runtime --test uring -- --ignored`. Cancellation coverage includes a two-entry ring and an 80-request workload on a 64-entry ring. Both check buffer ownership and exactly-once completion through shutdown.

On December 7, 2026, the seven-round release probe on macOS ARM64 (rustc 1.100.0) measured 0.475 ms median for native reusable frames, 3.043 ms for Tokio current-thread and 3.520 ms for the single-worker Tokio multi-thread executor. Development checks were also running. The probe exercises ready-queue throughput; it excludes task scope creation, sockets, file I/O and cross-worker transfers.

The proposed [application experiment](language-transition.md#application-performance-experiment) holds the scheduler fixed to isolate the contribution of COLI.
