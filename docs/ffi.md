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
`unsafe*` scope. Application code rejects pointer types, raw address formation
and dereference inside that scope as well. The native adapter owns any
allocations and checks its inputs before accessing a buffer. Reference
execution reports a ForeignFunction trap for imported functions.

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
Aggregate layout contracts, callback signatures, and structured runtime
failure translation are remaining delivery gates.
