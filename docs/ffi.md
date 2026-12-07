# Foreign function interface

Clust applications use an explicit foreign ABI. Direct Rust source imports,
Cargo dependency declarations, and macro interoperability are retired.
The compiler implementation can still generate Rust, and compiler-selected
bundled standard-library sources may use the temporary bootstrap adapter.

## Imports

```clust
#[link("c")]
#[safety("The destination is valid for one writable byte until the call returns.")]
extern "C" fn memset(destination: var *u8, value: i32, count: usize): var *u8;

fn main(): i32 {
    var value: u8 = 0;
    unsafe* {
        let address = memset(&var value, 7, 1);
        assert(address.* == 7);
    }
    return value as i32;
}
```

Calling an imported C function requires `unsafe* { ... }`, even when no raw
address is formed at the call site. The initial ABI supports fixed-width
integers through 64 bits, pointer-sized integers, bool, f32, f64, unit results,
and raw pointers to supported scalars or other pointers. Clust classes,
collections, strings, callable closures, and aggregate values require an
explicitly specified ABI representation before they can cross this boundary.

Use the read pointer type `*T` for read access and `var *T` for write access.
Provide the applicable nullability, ownership, retention and release obligations
for every borrowed buffer or opaque handle. Imported functions are opaque to
reference execution, which reports a ForeignFunction trap. Native execution
uses the platform C ABI.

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
execute on the current worker and may block it; raw pointers cannot remain
live across suspension. Asynchronous I/O uses the native driver once the
standard-library APIs are available.

## Exporting Clust functions

```clust
pub extern "C" fn increment(value: var *i32): i32 {
    unsafe* {
        value.* += 5;
        return value.*;
    }
}
```

Build the source with `clust build source.cl --emit=staticlib -o libexample.a`.
The generated archive exports the declared C symbol. Link it with a C host
using the host platform's Rust static-library system dependencies. A Clust
panic cleans up its own frame and aborts at the foreign boundary; no unwind
crosses C. Ordinary error statuses can be returned explicitly by the function.
Aggregate layout contracts, callback signatures, and structured runtime
failure translation are remaining delivery gates.
