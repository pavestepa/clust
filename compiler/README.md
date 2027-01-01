# Clust compiler

[Clust sources](src/README.md) implement the default compiler. Start at [driver.cl](src/driver/driver.cl) and follow `resolve_project` through declaration preparation, checking and MIR construction. For native emission, [A8.4](../docs/semantic-planning.md#lira-seal-and-arco) discovers candidates before COLI, verifies and prices them with SEAL and ARCO, and uses PURO for physical planning. `CLUST_SEMANTIC=off` retains PURO without these stages. The public [CLI](../cli/src/main.rs) selects the implementation. The [POSIX adapter](io.c) handles files, arguments and processes. The [continuation runtime](../runtime/README.md#native-clust-runtime) defaults to Rust. Set `CLUST_RUNTIME=clust` to select the Clust archive and the v3 file and socket ABI.

The [default COLI rules](../docs/native-compiler-checkpoints.md#default-coli-application-semantics) apply in both implementations. The [native checker](src/coli/linked_tasks.cl) and [Rust checker](rust/core/src/mir/suspension/linked.rs) verify access for each linked child independently of PURO. Keep the [shared regression cases](../cli/tests/local_aliases.rs) in sync when changing either checker.

## Build and verify

Use a 64-bit POSIX host with Rust 1.88 or later, Cargo, Python 3.9 or later, Clang and `ar`. Apple Silicon macOS is the reference platform. From the repository root run

```sh
cargo build --locked --release -p clust -p clust-runtime
target/release/clust --version
target/release/clust check examples/clust_counter/main.cl
target/release/clust run examples/application_semantics/main.cl
target/release/clust run examples/linked_tasks/main.cl
target/release/clust emit-llvm examples/clust_counter/main.cl --coli-only > target/counter.ll
target/release/clust check examples/clust_counter/main.cl --by-rust-compile
cargo test --locked -p clust --test compiler_modes
```

The [bootstrap](bootstrap/README.md) compiles Clust sources into the CLI at build time. The resulting executable does not need the checkout or Python for application compilation. Clang builds programs from LLVM IR. Continuations also need the matching runtime archive beside the executable or at `CLUST_RUNTIME_LIB`.

| Component | Purpose |
| --- | --- |
| [src](src/README.md) | Clust modules grouped by phase, including verification and test drivers |
| [bootstrap](bootstrap/README.md) | Build and link the native compiler, including compiler-specific optimizations |
| [rust](rust/README.md) | Bootstrap compiler, optional fallback, reference engines and editor support |
| [bundle.py](bundle.py) | Generate the embedded library and stage one Clust package |
| [io.c](io.c) | POSIX functions and a standalone entry point for self-builds |

## Rebuild the compiler with Clust

The checked-in modules retain their original flat Clust names. The build stages them by basename in a private Cargo output directory. To use the compiler itself as input, create an independent package and compile it with the installed binary.

```sh
python3 compiler/bundle.py --check --stage target/compiler-source
target/release/clust emit-llvm target/compiler-source/driver.cl --release > target/compiler.ll
clang -O3 -Wno-override-module -c target/compiler.ll -o target/compiler.o
clang -O2 compiler/io.c target/compiler.o -o target/clust-stage2
target/clust-stage2 check examples/clust_counter/main.cl
target/clust-stage2 emit-llvm target/compiler-source/driver.cl --release > target/compiler-stage2.ll
cmp target/compiler.ll target/compiler-stage2.ll
```

This checks self-compilation of the Clust driver with the standalone C entry point. The public CLI adds compiler selection, reference commands and the bootstrap optimizations. The two LLVM files are large. Use the same input paths for both emissions because source paths appear in fault sites.

See the [CLI guide](../docs/cli.md), [architecture](../docs/architecture.md), [status and research tasks](../docs/native-compiler-checkpoints.md) and [original comparison protocol](../docs/research/compiler-in-clust.md).
