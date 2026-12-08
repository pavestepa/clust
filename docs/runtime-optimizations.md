# Native scheduling and frame placement

## Yield and frame layout

The generator implements `Runnable` on each scalar frame. A yield writes the next program counter and puts the same owned box at the tail of the ready queue. Resource frames requeue their owner-local wrapper, retaining the stable payload address. That wrapper saves the cancel context, fault location and unwind edge for the next resume. Timers retain the same runnable until wakeup. Queue growth, frame creation, nested-call completions and task submission can still allocate.

In the scalar backend, the frame contains parameters, suspension destinations and the union of MIR locals live across any suspension on either the success or unwind edge. Other scalar slots use temporary storage in the current resume invocation. Resource frames retain their original slot, loan and cleanup layout.

## Compile-time worker selection

The compiler checks the transitive synchronous scalar call graph for mobility. A cycle in an eligible callee's control-flow graph identifies a loop that may justify worker dispatch. In the owner-local backend, a direct call from a suspending function can then send its scalar arguments to the worker pool. The owner retains the task frame, receives the result and resumes at the original success or fault edge. The compiler keeps callers with views or raw pointer slots on the owner for this optimization. Straight-line scalar calls inside the same function execute inline. Explicitly spawned eligible scalar jobs retain their existing worker path.

Loop presence estimates potential work. For small iteration counts dispatch can cost more than executing the loop locally. Cancellation remains cooperative while a worker finishes an admitted synchronous call.

## Batched ring submissions

One poll borrows the submission queue once, fills available entries within the outstanding request limit, publishes them together, then flushes. Each operation owns its buffers and descriptor through its terminal completion. Cancellation flushes and reaps after groups of up to 32 control submissions. The existing full-queue retry and partial-submission handling also apply to batches. A control completion never releases the target buffer.

## Verification

- `cargo test --locked --workspace` covers generated native programs, faults, cancellation and the allocation counter. The isolated allocator test compares one yield with 65,536 yields. The mixed resource/scalar CLI test checks the result, owner cleanup and the number of worker submissions.
- `cargo run --release --locked -p clust-runtime --features legacy-tokio --example compare_continuations` compares 1,024 runnable frames yielding 128 times with two single-worker Tokio configurations. It measures the scheduler in isolation from generated application code and I/O.
- On a Linux host permitting io_uring, run `cargo test --locked -p clust-runtime --test uring -- --ignored`. Cancellation coverage includes a two-entry ring and an 80-request workload on a 64-entry ring. Both check buffer ownership and exactly-once completion through shutdown.

On December 7, 2026, the seven-round release probe on macOS ARM64 (rustc 1.100.0) measured 0.475 ms median for native reusable frames, 3.043 ms for Tokio current-thread and 3.520 ms for the single-worker Tokio multi-thread executor. Development checks were also running. The probe exercises ready-queue throughput; it excludes task scope creation, sockets, file I/O and cross-worker transfers.

The proposed [application experiment](language-transition.md#application-performance-experiment) holds the scheduler fixed to isolate the contribution of COLI.
