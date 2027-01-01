# Clust

<img src="docs/clust_logo.svg" alt="Clust logo" width="160">

[![Clust code showing Cat and Dog inheriting from Animal and used together in a vector](docs/clust-generic-inheritance.png)](examples/clust_generic_inheritance/main.cl)

**Write semantics. Compile consequences.**

Clust is an experimental native language with classes, methods and automatic memory cleanup. You describe what a program must do. The compiler aims to work backward from each use to decide which values need storage, which can flow directly to a consumer and which computations can disappear safely.

## Language direction

Imagine parsing a list of users just to sum their IDs. Clust should be able to validate every record and accumulate the IDs without building a list of user objects. If the last record is invalid, the program must still report the same error. If a caller keeps the list, the compiler must provide the data it needs.

Native Clust uses [A8.4 semantic planning](docs/semantic-planning.md#lira-seal-and-arco) with **PURO (Pure Utility-Reshaping Optimization)** by default. LIRA identifies candidate computations on typed MIR before COLI checks ownership and lifetimes. SEAL verifies the candidates against the checked program. ARCO prices the legal schedules, including the cost of extra code. PURO supplies storage and layout decisions for LLVM emission. The compiler retains the original verified implementation whenever it cannot validate an optimization.

## What runs today

The [compiler written in Clust](compiler/README.md) handles `syntax`, `check`, `emit-llvm`, `build` and `run` by default. Both debug and release builds enable PURO and checked integer arithmetic. The compiler emits LLVM IR and Clang produces native executables and libraries. The [Clust runtime](runtime/README.md#native-clust-runtime) is available through `CLUST_RUNTIME=clust`. Rust supplies the default runtime and compiler bootstrap.

| Command | Compiler | Application optimization |
| --- | --- | --- |
| `clust build app.cl` | Clust | A8.4 and PURO with U13 model plans, without P14 |
| `CLUST_PURO_MODELS=0 clust build app.cl` | Clust | A8.4 with the earlier PURO storage rules |
| `CLUST_SEMANTIC=off clust build app.cl` | Clust | Previous PURO pipeline |
| `clust build app.cl --coli-only` | Clust | COLI and baseline LLVM |
| `clust build app.cl --by-rust-compile` | Rust | PURO on the LLVM path |
| `clust build app.cl --by-rust-compile --coli-only` | Rust | COLI without PURO |

The native path reports unsupported programs directly. Inherited weak identity is supported by the native compiler. The [file and TCP examples](examples/README.md#compiler-coverage) also support native LLVM with the Clust runtime. The [checkpoint record](docs/native-compiler-checkpoints.md#native-default-28-december-2026) covers the bootstrap, performance limits and [open tasks and research questions](docs/todo/README.md).

The [U13 model pipeline](docs/native-compiler-checkpoints.md#puro-model-default-31-december-2026) runs in native debug and release builds. It can reuse field allocations, borrow immutable data, compact record metadata and lend temporary buffers across synchronous calls. It keeps checked fallback paths when a proof or a runtime guard fails. See [measurements on Todo and five workloads](performance/results/2026-12-31/model-study/README.md).

PURO can fuse reductions, borrow byte ranges, pack nested rows across calls, reserve exact capacities, share backing storage between disjoint lifetimes and keep local weak targets on the stack. It can also reuse child continuation slots. See the [database and graph experiments](performance/results/2026-12-16/puro-db/README.md) for measured cases and limits. These choices require no source annotations. LIRA reuses conditional summaries only when `CLUST_SEMANTIC_CACHE` names an existing directory. Set `CLUST_PURO_EXPLAIN=1` to see the decisions or `CLUST_PURO=off` to compare against the same compiler without planning. See the [CLI guide](docs/cli.md#puro), [compiler design](docs/architecture.md#puro-planner-design), [current checkpoints](docs/native-compiler-checkpoints.md#puro-research-and-implementation) and [examples](examples/README.md).

## How objects behave

Both compilers use the same [COLI rules](docs/semantics/behavior.md#default-application-behavior) by default. A second name for an ordinary class object sees updates through the first, even when a getter or an async call returned the object. Use `.clone()` for an independent value or declare a copyable type with `[Copy]` for independent assignment. Call a mutating method on an array element directly, as in `items[0].finish()`.

A parent can keep working while its children run. Several tasks may read the same object. Writes can overlap only on paths that COLI proves independent. Waiting for one child leaves the others active. In the [linked tasks example](examples/linked_tasks/main.cl), the parent finishes its own notes before either wait and uses the first draft while the second task is still outstanding.

## A counter in Clust

```clust
class Counter {
    value: i32
    new(value: i32) {
        self.value = value;
    }
    pub fn read(self): i32 {
        return self.value;
    }
    pub fn add(var self, amount: i32): () {
        self.value += amount;
    }
}
fn main(): i32 {
    var counter = Counter.new(2);
    let observed = counter;
    counter.add(3);
    return observed.read();
}
```

Read `i32` as a 32-bit integer and `self` as the current object. The difference between the two methods is visible at the call boundary. `read(self)` can inspect the counter. `add(var self, ...)` can change it. The read through `observed` returns `5` because both names refer to the same counter. COLI checks who may change it and how long it must stay alive. When the counter's owner goes out of scope, cleanup happens automatically, without a garbage collector or a manual call to free memory.

From this checkout, build the compiler and its continuation runtime together. Bootstrap requires Rust 1.88 or newer, Python 3.9 or newer, Clang and `ar`. The runtime also needs development headers for zlib, Expat and SQLite. Install OpenSSL 3 development files for TLS and cryptography. See the [extended library guide](docs/stdlib-extended.md#installation-and-example) for macOS and Linux dependencies. The primary development target is Apple Silicon macOS.

```sh
cargo build --release --locked -p clust -p clust-runtime
export PATH="$PWD/target/release:$PATH"
clust check examples/clust_counter/main.cl
clust run examples/application_semantics/main.cl
clust run examples/linked_tasks/main.cl
```

Both [application semantics](examples/application_semantics/main.cl) and [linked tasks](examples/linked_tasks/main.cl) run assertions and exit with code `0`. The shorter `clust run examples/clust_counter/main.cl` returns `5` through the process exit code. Use `clust emit-llvm examples/clust_counter/main.cl` to inspect the generated LLVM IR. [CLI guide](docs/cli.md)

## What does native performance look like?

The [29 December runtime comparison](performance/results/2026-12-29/native-runtime/README.md) measures the two archives with the same continuation and application objects. To try the Clust implementation after building the CLI, run the following commands.

```sh
python3 -B runtime/clust/build_runtime.py
CLUST_RUNTIME=clust clust run examples/clust_continuations_resources/main.cl --release
```

The [18 December comparison](performance/results/2026-12-17/puro-compiler/todo-p14/README.md) used the Clust compiler with the direct P9 + P10 + P11 configuration on Apple Silicon and PostgreSQL 16.15. These are medians from ten long runs at 1,024 concurrent HTTP connections and 16 database sessions. RSS measures the server process.

| Implementation | Requests/s | p99 latency | Peak RSS |
| --- | ---: | ---: | ---: |
| Clust with PURO, P14 disabled | 88,387 | 19.09 ms | 28.98 MiB |
| Clust with COLI only | 86,741 | 18.88 ms | 29.02 MiB |
| Rust Hyper + Serde | 83,371 | 19.26 ms | 50.16 MiB |

Throughput was 5.41% higher than Hyper in paired rounds. The difference between Clust modes was inconclusive. The P14 selector added about 5 ms to async LLVM emission and produced the same executable. The [in-memory experiment](performance/results/2026-12-17/puro-compiler/todo-memory/README.md) isolates the application work without PostgreSQL. These measurements predate the repository reorganization.

The [checked application and algorithm suite](performance/results/2026-12-16/puro-parity/README.md) covers LogQuery, an odd-only prime sieve, edit distance, a histogram and radix sort. The [standalone Todo comparison](performance/results/2026-12-16/puro-backend/README.md#application-builds) measures clean and edited builds with prebuilt dependencies. The [initial build-time ceiling](docs/native-compiler-checkpoints.md#build-time-and-code-size-budget) is 1.50× both Clust with planning off and matched Rust where available.

## What works today?

Clust is a working prototype with inheritance, interfaces, generics, result matching, strings and vectors. Ordinary calls can suspend through the `: async T` effect and resume on a native continuation scheduler. Native tasks support owned inputs, [linked objects](docs/semantics/behavior.md#several-children-in-one-parent), plain-data results, descendant draining, cooperative cancellation and verified scalar work stealing. The bundled file library supports bounded reads and writes. The TCP library supports cancellable IPv4 connections. The [file and TCP examples](examples/README.md#compiler-coverage) run with the Clust runtime or the Rust fallback. General lexical task groups, channels and full scheduler mobility remain planned. [Classes](examples/clust_animals) · [Collections](examples/clust_iteration) · [Async tasks](examples/clust_async/main.cl) · [Files](examples/file_write/main.cl) · [TCP](examples/tcp_echo/main.cl)

## Where you can contribute

- **Build out Clust std and its FFI boundary.** The [delivery plan](docs/native-compiler-checkpoints.md) defines the migration order and acceptance tests.
- **Extend collection iteration.** Today's collection loop reads elements through `len` and `at`. Mutable iteration, ranges and general iterator traits are open language work. [Iteration example](examples/clust_iteration) · [Specification](SPEC.md)
- **Help the next reader learn Clust.** Run an example and describe the first line or diagnostic you had to look up. A small example, a clearer error message or a failing test for an unsupported case gives contributors a concrete starting point. [Examples](examples) · [Language guide](docs/README.md)

The [source map](compiler/src/README.md) shows where to edit each phase. See the [architecture guide](docs/architecture.md) for invariants and the [self-build procedure](compiler/README.md#rebuild-the-compiler-with-clust) for a compiler change. Build the matching debug runtime before running the workspace tests.

```sh
cargo build --locked -p clust-runtime
cargo test --workspace --locked
cargo fmt --all -- --check
```

## Editor support

The [VS Code extension](lsp/vscode/README.md) bundles the Rust server and syntax highlighting. Open a Clust project for compiler diagnostics, completion, navigation, rename, type hints and formatting. Other editors can run the [language server](lsp/README.md) over stdio.
