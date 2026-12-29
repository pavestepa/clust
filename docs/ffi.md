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
the original allocation is released. The [pointer export test](../cli/tests/commands/system_pointers.rs) verifies that an address returned to C still identifies the caller's storage.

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

A callback and its context form a single borrow. Keep both live and at stable addresses until the foreign caller has finished all invocations. If registration can outlive the registering call, the API needs an explicit completion or unregister operation that also waits for in-flight calls. An error result alone need not end that borrow. The callback must obey the thread and synchronization contract of its host.

The [Clust fixture](../cli/tests/fixtures/system/callback_abi.cl) passes an opaque context and a nullable function pointer in a C record. The [C host](../cli/tests/fixtures/system/callback_abi.c) owns all storage and finishes each invocation before changing that record. It checks a missing handler, a C import and a Clust export. Returning a binding that points to a local variable fails with `E0506`.

## Atomic words

[Atomic operations](../SPEC.md#atomic-memory-operations) accept compile-time order literals. The following example uses acquire-release on success and acquire on failure. An unsuccessful commit leaves the word untouched.

```clust
pub unsafe fn commit_word(address: var *u64, before: u64, after: u64): bool {
    unsafe* {
        return atomic_compare_exchange(address, before, after, "acq_rel", "acquire") == before;
    }
}
```

The [publication test](../cli/tests/fixtures/system/atomic_threads.cl) uses release and acquire in both directions. The writer publishes a completed payload. The reader acknowledges after consuming it, so the writer can safely reuse the same storage. A relaxed counter alone cannot establish this handoff.

## Borrowed byte buffers

The LLVM backend supports synchronous C imports with `Array<u8>` parameters. Each such parameter expands in place to two C arguments. Read-only data uses `const uint8_t *` and `size_t`. A `var` buffer uses `uint8_t *` and `size_t`. Length counts initialized bytes. It excludes spare capacity and does not imply a terminator. An empty buffer may pass a null pointer and must never be dereferenced.

```clust
extern "C" fn readExact(var bytes: Array<u8>): i32;
extern "C" fn sendBytes(bytes: Array<u8>): i32;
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
