# Foreign function interface

Clust applications use an explicit foreign ABI. Direct Rust source imports,
Cargo dependency declarations, and macro interoperability are retired.
The production target uses direct native code generation. The bootstrap compiler generates Rust, and compiler-selected
bundled standard-library sources may use the temporary bootstrap adapter.

## Imports

```clust
#[link("c")]
extern "C" fn abs(value: i32): i32;

fn main(): i32 {
    unsafe* { return abs(-7); }
}
```

A scalar import uses the platform C ABI. The foreign call requires an explicit
`unsafe*` scope. Reference execution reports a ForeignFunction trap for imported functions.

## Raw pointers

The native LLVM compiler passes a raw pointer as **one** C address, including
pointer results. `*u8` corresponds to `const uint8_t *` and `var *u8` to
`uint8_t *`. No length, ownership transfer, validation or release is implied.
See [SPEC §12.2](../SPEC.md#122-system-operations-in-unsafe) for the caller's obligations.

```clust
extern "C" fn malloc(size: usize): var *u8;
extern "C" fn free(data: var *u8);

fn main(): i32 {
    unsafe* {
        let data = malloc(8);
        if (data as usize) == 0 { return 1; }
        let p = data as var *i32;
        *p = 31;
        *(p + 1) = 11;
        let total = *p + *(p + 1);
        free(data);
        return total;
    }
}
```

The two aligned stores initialize all eight bytes before the reads. Only
the original allocation is released. For a C export with a pointer result,
see [the worker packet allocator](../runtime/clust/worker_packet.cl).

## Native record pointers and storage

Use a field-only C record when the host and Clust share storage. The following function requires a live, aligned, writable packet and exclusive access for the call.

```clust
#[repr(C)]
struct Packet {
    pub tag: u8
    pub count: u32
}

unsafe fn reset(p: var *Packet) {
    unsafe* { (*p).count = 0; }
}
```

Compare `size_of<Packet>()`, `align_of<Packet>()` and `offset_of<Packet>(count)` with the host's `sizeof`, `_Alignof` and `offsetof`. Pass records by pointer. Opaque handles use `*()` or `var *()`. An output slot such as `var *var *u8` holds a writable pointer.

On 64-bit POSIX targets, `core.memory.allocate(count, stride, alignment)` returns a `var *u8`. Zero length, invalid alignment, a byte count beyond the signed address range or allocation failure returns null. A positive power-of-two alignment is increased to at least the pointer width. The caller must initialize successful allocations before reading them and call `release` exactly once on the base. Null release is permitted.

`copy_bytes(dst, src, bytes)` requires disjoint ranges. `move_bytes` supports overlap. `zero_bytes(dst, bytes)` writes zeroes. A length of zero skips the underlying call. All three operations and `release` require an unsafe block. Use byte copies through aligned locals for unaligned input. These routines neither validate bit patterns nor run destructors.

For fixed-capacity owned storage, `core.memory.PlainBuffer<T>` accepts `T: Plain`. Construction reserves space for the given element count. A capacity of zero signals an empty or failed allocation. `push` returns false when full and commits one initialized value on success. `pop` removes the last initialized value or returns `Option.None`. A buffer never reads the uninitialized suffix. `close` discards the remaining plain values and frees the allocation. Repeated close and automatic destruction after close are harmless. An element containing a pointer does not own its pointee.

### Owned storage

`core.memory.OwnedSlots<T>` accepts native vector elements including classes with destructors. Construction reserves a fixed capacity. A zero capacity accepts no values. A failed reservation follows the normal array fault path. The buffer keeps all live elements in its initialized prefix.

| Operation | Ownership and failure behavior |
| --- | --- |
| `initialize(value)` | Append one owner and return `Option.None`. A full buffer returns `Option.Some(value)` to the caller. |
| `take()` | Remove the last initialized value and transfer it to the caller, or return `Option.None`. |
| `move_last_from(source)` | Move one owner between distinct buffers. An empty source or full destination returns false and leaves both unchanged. |
| `drop_last()` | Retire the last slot and destroy its value in place. Return false on an empty buffer. |
| `drop_all()` | Retire the prefix, run destructors in index order and keep the allocation for reuse. |

The native vector lowers `drop_last` directly to a length update followed by element drop glue. If a destructor fails, unwinding visits only the still-owned elements. Bulk cleanup continues after one failure. Repeated cleanup of an empty prefix is harmless. No operation lets a raw write forge a managed owner.

## C callbacks

Declare the platform ABI in the callback type. The following adapter reports a missing handler through a status code chosen by the host protocol.

```clust
pub extern "C" fn apply(handler: extern "C" (i32) => i32, value: i32): i32 {
    unsafe* {
        if handler == null { return -1; }
        return handler(value);
    }
}
```

The C prototype is `int32_t apply(int32_t (*handler)(int32_t), int32_t value)`. A matching C import or export in a callback-typed position selects the C symbol. The address of a Clust closure or an ordinary Clust function has a different calling convention. A null invocation raises a Clust fault. Check for null before dispatch when the C caller needs an ordinary error status. No language exception may unwind through this boundary.

### Borrowed callback lifetime

The [C header](../runtime/clust/resume.h) and [Clust adapter](../runtime/clust/resume.cl) share the public Request and ResumeBinding layouts. The two entries have different ownership contracts.

| Entry | Caller obligation | Completion |
| --- | --- | --- |
| `clust_resume_once_v1` | Provide a writable Request containing a child invocation, plus a disjoint writable fault byte. | Saves the input, clears the record, then invokes the callback once on the current thread. The caller owns the next request. |
| `clust_resume_entry_v1` | Pass a stable ResumeBinding as the frame and a fresh output Request. Keep the binding, callback code, context and result storage live through the last invocation. | Implements the Resume ABI for a root or a borrowed status-8 child. A yield or timer return keeps the loan active. The parent can reclaim child storage after the child pops. Root storage remains borrowed until `clust_runtime_root_v2` returns. |

Both entries preserve an incoming fault for cleanup. A missing entry clears the output, sets the fault byte and returns completion status zero. The scheduler owns dispatch and must keep the callback on its owner thread. A borrowed binding cannot be supplied as a heap-owned status-3 frame. The [scheduler test](../cli/tests/fixtures/system/scheduler.c) links the Clust archive to the current Rust runtime and checks success, child failure and a missing entry.

The [POSIX bindings](../runtime/clust/posix.cl) use a small [platform adapter](../runtime/clust/posix.c). Read `last_error()` immediately after a failed POSIX call. The monotonic clock reports nanoseconds. Clock and thread functions return zero on success or a positive error code. Failed clock reads and failed starts leave the result untouched.

`scoped_thread` starts a joinable worker and waits for its result. `with_worker` additionally invokes an optional owner callback once after a successful start and before joining. The worker may finish before the owner callback runs. The caller keeps both contexts and both code addresses live through return. No callback may unwind or detach the worker. Use exclusive storage or synchronize shared accesses. Neither thread may be cancelled during the borrow. A failed join aborts because the worker may still hold its context.

## Atomic words

[Atomic operations](../SPEC.md#atomic-memory-operations) accept compile-time order literals. The [single-word runtime implementation](../runtime/clust/shared_word.cl) follows the acquisition and commit orders of the existing Rust provider. An unsuccessful commit leaves the word untouched.

```clust
pub unsafe fn commit_word(address: var *u64, before: u64, after: u64): bool {
    unsafe* {
        return atomic_compare_exchange(address, before, after, "acq_rel", "acquire") == before;
    }
}
```

The [publication test](../cli/tests/fixtures/system/atomic_threads.cl) uses release and acquire in both directions. The writer publishes a completed payload. The reader acknowledges after consuming it, so the writer can safely reuse the same storage. A relaxed counter alone cannot establish this handoff.

## Thread-local storage

The [scoped key API](../runtime/clust/thread_local.cl) calls `with_thread_key(cleanup, body, context)` inside an unsafe block. Both callbacks are required. The body receives a key and the supplied context. It may share the stable key with workers that it joins before returning, including on failure. The key must never escape that interval.

- `thread_bind(key, value)` transfers a non-null value to the current thread on success. A null value returns `EINVAL`. An occupied slot returns `EBUSY` and preserves both values.
- `thread_value(key)` borrows the current thread's value, or returns null. A borrow ends by removal or teardown.
- `thread_take(key)` clears the slot and returns its value or null. The caller assumes cleanup responsibility for a removed value.

The platform clears a worker's slot before calling the destructor at thread exit. The Clust wrapper drains the calling thread's slot before deleting the key, even when the body returns an error. The destructor must return normally, must not rebind the slot and must release its value exactly once. Stored values must outlive the thread's last access, including the destructor. A worker's expired stack frame cannot supply such storage. The API aborts on an unrecoverable failure to clear a live slot or delete a drained key.

## Scoped monitors and wake queues

The [Clust synchronization API](../runtime/clust/sync.cl) provides two unsafe scopes. Both take a non-null C callback and an opaque context. The callback receives the handle and context. It must join every participant and release any locks before returning, including on error. No handle or borrowed token may escape the scope. POSIX thread cancellation and unwinding across a callback are unsupported.

Both scopes return a positive platform error if setup fails. The callback is skipped and each initialized resource is released. Once setup succeeds the scope returns the callback's status after teardown. Invalid synchronization or teardown that prevents safe continuation aborts the process.

### Monitor

Use `with_monitor(body, context)` for a nonrecursive mutex and one condition variable. Call `monitor_lock` before reading or changing the protected state. Test the predicate in a loop. Each `monitor_wait` releases the mutex as it starts waiting and reacquires it before returning. A wakeup alone does not establish that the predicate holds. Change the predicate under the lock, call `monitor_signal` for one waiter or `monitor_broadcast` for all waiters, then call `monitor_unlock`. A bare condition does not store notifications.

### Wake queue

Use `with_wake_queue(body, context)` to retain permits published before a wait. The queue starts open with zero permits and serializes all operations with its own monitor.

| Operation | Contract |
| --- | --- |
| `wake_post(queue, count)` | Add the full batch and return `WAKE_READY` (0). Zero is a no-op on an open queue. Reject overflow with `WAKE_FULL` (3) and posts after close with `WAKE_CLOSED` (2). Both rejections preserve the count. |
| `wake_wait(queue, token)` | Block until cancelled, a permit is available or the queue is closed. Check in that order. Cancellation returns `WAKE_CANCELLED` (1) without consuming a permit. A successful wait consumes one and returns `WAKE_READY`. A closed, empty queue returns `WAKE_CLOSED`. |
| `wake_cancel(queue, token)` | Mark the non-null token cancelled and wake all waiters to recheck their own tokens. Cancellation is sticky and idempotent. |
| `wake_close(queue)` | Stop admission and wake all waiters. Previously accepted permits remain available until drained or scope exit. Repeated close is harmless. |
| `wake_waiters(queue)` | Return a snapshot of the blocked waiter count. This is diagnostic information and cannot establish that teardown is safe. |

Pass a null token to wait without cancellation. Otherwise provide a stable, zero-initialized `u32` belonging to one queue. Only `wake_cancel` may mutate it while concurrent users remain. Waiters sharing a token observe the same cancellation. The queue makes no fairness guarantee. These blocking primitives are intended for runtime threads and do not suspend Clust tasks cooperatively.

## Borrowed byte buffers

The LLVM backend supports synchronous C imports with `Array<u8>` parameters. Each such parameter expands in place to two C arguments. Read-only data uses `const uint8_t *` and `size_t`. A `var` buffer uses `uint8_t *` and `size_t`. Length counts initialized bytes. It excludes spare capacity and does not imply a terminator. An empty buffer may pass a null pointer and must never be dereferenced.

```clust
extern "C" fn read_exact(var bytes: Array<u8>): i32;
extern "C" fn send_bytes(bytes: Array<u8>): i32;
```

COLI checks loans in the caller. The generated wrapper reads the address and length from the vector descriptor. The callee must stay in bounds and must not keep the address, transfer ownership, unwind into Clust or modify read-only bytes. These are obligations on the foreign implementation. The compiler cannot verify arbitrary C. Keep calls inside `unsafe*` and handle partial writes and status codes according to the adapter's contract.

Synchronous native C exports also accept immutable `Array<u8>` inputs. For example, `pub extern "C" fn weight(data: Array<u8>): u64` receives `const uint8_t *data, size_t length` on the supported 64-bit targets. The caller must keep these bytes valid and unmodified for the entire call. Read-only inputs may overlap. The wrapper builds a temporary vector descriptor on the stack. The caller retains ownership and Clust cannot consume, grow or retain the buffer.

Mutable buffers are import-only. Buffer returns, asynchronous calls and other element types are unsupported. Use the native LLVM backend for this ABI. See the [Todo transport](../performance/todo/transport.c) for delimiter reads and buffered writes.

## Linking a library

An application manifest may declare link-search directories:

```toml
[package]
name = "ffi-device"
entry = "main.cl"

[ffi]
library_paths = ["."]
```

Directories are resolved relative to the manifest. The `link` attribute
names the library without the platform's filename prefix or extension. A
shared library must also be discoverable by the operating system at run time.
See the [opaque-handle example](../examples/mixed_rust/README.md) for a
static-library build.

Synchronous foreign calls are supported from native async programs. They
execute on the current worker and may block it; pointers used inside trusted
adapters cannot remain live across suspension. Asynchronous I/O uses the native driver once the
standard-library APIs are available.

## Exporting Clust functions

```clust
pub extern "C" fn increment(value: i32): i32 {
    return value + 5;
}
```

Build the source with `clust build source.cl --emit=staticlib -o libexample.a`.
The generated archive exports the declared C symbol. Link it with a C host
using the host platform linker. A Clust
panic cleans up its own frame and aborts at the foreign boundary; no unwind
crosses C. Ordinary error statuses can be returned explicitly by the function.
Passing aggregates by value, unbounded callback retention and translating
arbitrary runtime faults into recoverable statuses remain open.
