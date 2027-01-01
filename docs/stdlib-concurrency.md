# Standard library concurrency

Use `core.sync` to transfer values between tasks or coordinate access to a value. Use `core.task` to bound, wait for or cancel work. These modules run on the native continuation scheduler with either complete runtime archive on Linux and macOS.

## A bounded queue

```cl
use core.sync.{Sender, channel};
use core.result.unwrap_or;

fn produce(out: Sender<i32>): async {
    out.send(20);
    out.send(22);
}

fn main(): async i32 {
    let (writer, reader) = channel<i32>(1);
    let task = spawn(produce(writer));
    let a = unwrap_or(reader.receive(), 0);
    let b = unwrap_or(reader.receive(), 0);
    task.join();
    assert(a + b == 42);
    return 0;
}
```

`Channel<T>.new(capacity)` is a bidirectional endpoint. Its `sender()` and `receiver()` methods create separate handles. The `channel<T>(capacity)` factory returns only the two directional handles. Cloning any endpoint adds a handle to the same queue. A bidirectional endpoint keeps both sides alive. Capacity must be positive. Capacity zero and allocation failure raise a fault.

The queue accepts owned elements supported by `Array<T>`. Each accepted element has one owner. A successful send moves it into the queue. A successful receive removes the oldest accepted element. Each message goes to one receiver. The admission order of competing waiters is unspecified.

| Operation | Success | Other outcomes |
| --- | --- | --- |
| `try_send(item)` | `Send.Sent` | `Send.Full(item)` or `Send.Closed(item)` returns ownership |
| `send(item)` | `Send.Sent` | Suspends while full, returns `Send.Closed(item)` on closure |
| `try_receive()` | `Result.Ok(item)` | `Result.Err(WOULD_BLOCK)` while empty and open, `Result.Err(CLOSED)` when drained and closed |
| `receive()` | `Result.Ok(item)` | Suspends while empty and open, returns `Result.Err(CLOSED)` when drained and closed |
| `select_receive(left, right)` | `Received.First(item)` or `Received.Second(item)` | `Received.FirstClosed` or `Received.SecondClosed` for a drained, closed side |

Both arguments of `select_receive` are receivers of the same element type. It probes the left queue first and removes at most one element. Use this operation when the other queue must remain untouched. `len()`, `capacity()` and `is_closed()` report snapshots. Use a try operation when the result controls a transfer.

`close()` on either side is idempotent and stops new sends. Buffered values remain readable. Dropping the last sender closes the queue. Dropping the last receiver closes it and destroys all remaining messages using Clust element cleanup. Cancellation drops a suspended sender's pending value. A suspended receiver has no reservation to release. Transfers that have already succeeded remain effective.

See the [channel cases](../cli/tests/fixtures/stdlib/channels.cl) for resource payloads, saturation, competing producers, closure, cancellation and selection.

## Scoped locks and atomics

`Mutex<T>.new(value)` provides `try_lock(action)` and `lock(action)`. The callback has signature `(var T) => ()`. `RwLock<T>.new(value)` provides `try_read`, `read`, `try_write` and `write`. Readers take a `(T) => ()` callback. Writers take a `(var T) => ()` callback. Multiple readers can hold leases together. A writer needs exclusive access. Try operations return false on contention without running the callback. Waiting operations suspend on contention.

Callbacks are synchronous function values. Keep them short. The callback receives access only for the duration of the call. A private guard releases the lease on return or fault. Lock clones share the protected value. No fairness, recursion or poisoning guarantee is provided.

```cl
use core.sync.{Mutex, AtomicI64};

fn increment(var n: i32) { n += 1; }
fn verify(var n: i32) { assert(n == 42); }

fn main(): async i32 {
    let count = Mutex<i32>.new(41);
    count.lock(increment);
    assert(count.try_lock(verify));
    let tickets = AtomicI64.new(0);
    assert(tickets.fetch_add(1) == 0);
    assert(tickets.load() == 1);
    return 0;
}
```

`AtomicI64` and `AtomicBool` support `load`, `store`, `swap`, `compare_exchange`, `fetch_and`, `fetch_or` and `fetch_xor`. The integer type adds wrapping `fetch_add` and `fetch_sub`. All operations use sequential consistency. Swap and fetch operations return the previous value. Compare-exchange returns `Ok(previous)` on success or `Err(observed)` on mismatch. Cloning an atomic creates an independent snapshot. Pass the original to linked tasks to operate on the same cell. The [lock and atomic cases](../cli/tests/fixtures/stdlib/locks.cl) exercise these distinctions.

## Timed waits and selection

`Task<T>.is_finished()` observes completion, including descendant cleanup. It preserves the handle and every protected loan even when it returns true. The task result remains available for a single consuming wait. Existing task result restrictions apply. The generic helpers require copyable task results. Use a channel for a resource-bearing result.

| Call in `core.task` | Behavior |
| --- | --- |
| `timeout(task, duration)` | Compute an absolute monotonic deadline from a `core.time.Duration` at entry |
| `deadline(task, end)` | Wait until a `core.time.Instant` is reached |
| `select(left, right)` | Return `Selected.First(value)` or `Selected.Second(value)`, with the left task winning a tie |

Timed waits return `Result.Ok(value)`, `Result.Err(TIMED_OUT)` or a clock or range error. Use `instant()` and `Instant.checked_add(duration)` to share a deadline across operations. A completed result has priority at each observation. A zero duration permits an already finished result. Selection accepts two different result types. It cancels the other task and waits for cleanup. Both tasks may already have produced side effects.

These helpers consume their handles and wait for cancellation to finish before returning an error or the selected result. Compiler recognition is restricted to the bundled waits. Calling an arbitrary wrapper with a linked handle does not establish that it was drained. See [timed and linked wait cases](../cli/tests/fixtures/stdlib/tasks.cl).

## Bounded task groups

Implement `core.task.Work` with `run(self, index: usize): async i32`. Return zero for success or a nonzero application status. Construct a single-use `TaskGroup.new(limit, work)` with a positive limit. `run(count)` starts at most `min(limit, count)` jobs concurrently. Workers claim distinct indices in the range from zero up to, but excluding, count. The coordinator uses a balanced task tree and keeps a bounded number of handles even for a long batch. The limit applies to job bodies. The scheduler may also run coordinator tasks and children created by the job.

```cl
use core.task.{TaskGroup, Work};

class Batch: Work {
    new() {}
    pub fn run(self, index: usize): async i32 {
        yield_now();
        return 0;
    }
}

fn main(): async i32 {
    let group = TaskGroup.new(3, Batch.new());
    assert(core.result.is_ok(group.run(12)));
    return 0;
}
```

A successful group returns `Result.Ok(())`. A zero count starts no jobs. Counts above the signed 64-bit range return `core.time.OUT_OF_RANGE`. The first recorded job error or explicit `cancel()` wins. Cancellation records `CANCELLED`. Workers stop admitting work when they observe the stop signal, cancel unfinished children and join the task tree before the group returns. `stopped()` reports the stop signal. A second run returns `ALREADY_STARTED`. Clust faults follow normal task unwinding. The group does not aggregate multiple faults. See [bounded work](../cli/tests/fixtures/stdlib/groups.cl) and [cleanup under backpressure](../cli/tests/fixtures/stdlib/group_cleanup.cl).

## Runtime boundary

The compiler only enables whole-vector exchange for the private bundled `core.sync` operation. The [runtime adapter](../runtime/clust/sync.c) swaps owned vector descriptors in a bounded ring. It never follows element pointers, retains a frame address or invokes a destructor. A read lease temporarily shares a descriptor and clears the alias before normal vector cleanup. Ordinary C buffer imports retain their byte-loan contract.

The scheduler observes task readiness on the owner thread. Pending operations retry on cooperative suspension points with a one-millisecond timer. Channels yield once first. The adapter holds its internal mutex only while updating state. Deadlines are cooperative. Scheduling delays, synchronous work, submitted I/O and required cleanup can extend elapsed time beyond a deadline.
