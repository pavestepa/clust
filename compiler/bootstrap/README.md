# Building the native compiler

[build.rs](build.rs) asks [bundle.py](../bundle.py) to check the embedded library and stage the compiler package in Cargo's output directory. The [Rust compiler](../rust/README.md) verifies that package and emits checked, optimized LLVM IR with stable source names. Clang compiles the IR and C support files. The archive is linked into the CLI through the [Rust boundary](src/README.md).

## Optimizations applied to the compiler

| Step | Scope | Validation |
| --- | --- | --- |
| [P8](../rust/core/src/puro/regions/p8.rs) | Bulk copy, scratch buffer reuse and bounded reservation | Check the operation, layout and ownership before lowering. Rounded physical reservations preserve logical capacity. |
| [P9](../rust/core/src/llvm/p9.rs) | End eligible storage earlier on infrequent paths from exported entry points | Exclude shared direct call sites and cycles. Check remaining accesses, initialization and loans on a copy before adding cleanup. |
| [P10](share.c) | Let an identical physical graph borrow verified backing storage | Compare the complete eligible graph and retain the original owner. |
| [P11](reuse.c) | Skip redundant lowering for unchanged planning inputs | Check the graph index, ownership state, live inputs and return mode. Returned views still require reconstruction. |

The [specialization script](specialize.py) pins the input and result of the reviewed LLVM rewrites. [layout.h](layout.h) checks sizes and offsets for the C guards. A different module skips the layout-dependent rewrites and the rounding change with a build warning. Inspect `clust --version` for the actual bootstrap configuration. Review the new ownership masks, drop functions, call sites and fallback edges before updating any hashes. P13 assessed combinations offline. P14 stays in the [research backlog](../../docs/native-compiler-checkpoints.md#research-backlog).

These steps optimize the compiler executable. The `--coli-only` switch affects the input application and does not rebuild the compiler.
