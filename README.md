# Clust

<img src="docs/clust_logo.svg" alt="Clust logo" width="160">

[![Clust code showing Cat and Dog inheriting from Animal and used together in a vector](docs/clust-generic-inheritance.png)](examples/clust_generic_inheritance/main.cl)

**Write semantics. Compile consequences.**

Clust is an experimental native language with classes, methods and automatic memory cleanup. You describe what a program must do. The compiler aims to work backward from each use to decide which values need storage, which can flow directly to a consumer and which computations can disappear safely.

## Language direction

Imagine parsing a list of users just to sum their IDs. Clust should be able to validate every record and accumulate the IDs without building a list of user objects. If the last record is invalid, the program must still report the same error. If a caller keeps the list, the compiler must provide the data it needs.

**PURO (Pure Utility-Reshaping Optimization)** is the default optimizer for native Clust programs. COLI proves ownership and lifetime constraints. PURO uses those proofs to choose storage and computation based on how the program uses each value. The compiler retains the original verified implementation whenever it cannot validate an optimization.

## What runs today

`clust build`, `clust run` and `clust emit-llvm` use PURO in both debug and release builds. Supported synchronous programs and owner-local continuations lower to LLVM IR. Clang builds native executables and libraries. Checked integer arithmetic remains the default. During migration, `build` and `run` can still fall back to generated Rust for unsupported programs. Use `emit-llvm` when you need to verify native coverage.

PURO can fuse reductions, borrow byte ranges, pack nested rows across calls, reserve exact capacities, share backing storage between disjoint lifetimes and keep local weak targets on the stack. It can also reuse child continuation slots. See the [database and graph experiments](performance/results/2026-12-16/puro-db/README.md) for measured cases and limits. These choices require no source annotations. Set `CLUST_PURO_EXPLAIN=1` to see the decisions or `CLUST_PURO=off` to compare against the same compiler without planning. See the [CLI guide](docs/cli.md#puro), [compiler design](docs/architecture.md#puro-planner-design), [current checkpoints](docs/native-compiler-checkpoints.md#puro-research-and-implementation) and [examples](examples/README.md).

## A counter with the target syntax

```clust
class Counter {
    value: i32
    new(value: i32) {
        self.value = value;
    }
    pub read(self): i32 {
        return self.value;
    }
    pub add(var self, amount: i32): () {
        self.value += amount;
    }
}
fn main(): i32 {
    let counter = Counter.new(2);
    var counter;
    counter.add(3);
    return counter.read();
}
```

Read `i32` as a 32-bit integer and `self` as the current object. The difference between the two methods is visible at the call boundary. `read(self)` can inspect the counter. `add(var self, ...)` can change it. The compiler checks who may change a value and infers when a call can borrow it. When the counter's owner goes out of scope, cleanup happens automatically, without a garbage collector or a manual call to free memory.

The commands below use the current-compiler version of the example. From this checkout, build the compiler and its continuation runtime together. Use Rust 1.88 or newer to build the compiler. Building Clust programs also requires Clang on `PATH` (or `CLUST_CLANG`). The primary development target is Apple Silicon macOS.

```sh
cargo build --release --locked -p clust -p clust-runtime
export PATH="$PWD/target/release:$PATH"
clust eval examples/clust_counter/main.cl
```

The evaluator returns `5`. To build and execute the native version, use `clust run examples/clust_counter/main.cl`. The example communicates its result through process exit code `5`. Use `clust emit-llvm examples/clust_counter/main.cl` to inspect the generated LLVM IR. [CLI guide](docs/cli.md)

## What does native performance look like?

The [Todo backend](performance/todo/README.md) processed 5,160,960 timed HTTP requests on Apple Silicon with PostgreSQL 16.15. The table shows medians of six runs at 1,024 concurrent clients. Peak RSS covers the server process only.

| Implementation | Requests/s | p99 latency | Peak RSS |
| --- | ---: | ---: | ---: |
| Clust with PURO | 117,700 | 12.00 ms | 15.98 MiB |
| Clust with planning off | 115,451 | 11.70 ms | 15.98 MiB |
| Rust Hyper | 107,505 | 12.80 ms | 39.27 MiB |
| Rust Axum | 96,797 | 15.00 ms | 40.08 MiB |

Results depend on load and runtime. At 64 clients Hyper had 1.5% higher throughput and lower p99 latency than Clust with PURO. Much of the memory advantage also appeared with planning off. The [full results](performance/results/2026-12-16/puro-backend/live/README.md) include all five loads, per-operation latency and retries.

The [checked application and algorithm suite](performance/results/2026-12-16/puro-parity/README.md) covers LogQuery, an odd-only prime sieve, edit distance, a histogram and radix sort. The [standalone Todo comparison](performance/results/2026-12-16/puro-backend/README.md#application-builds) measures clean and edited builds with prebuilt dependencies. The [initial build-time ceiling](docs/native-compiler-checkpoints.md#build-time-and-code-size-budget) is 1.50× both Clust with planning off and matched Rust where available.

## What works today?

Clust is a working prototype with inheritance, interfaces, generics, result matching, strings and vectors. Ordinary calls can suspend through the `: async T` effect and resume on a native continuation scheduler. Native tasks support owned captures, plain-data results, descendant draining, cooperative cancellation and verified scalar work stealing. The bundled file library supports bounded reads and writes; the TCP library supports cancellable IPv4 connections. General lexical task groups, channels and full scheduler mobility remain planned. [Classes](examples/clust_animals) · [Collections](examples/clust_iteration) · [Async tasks](examples/clust_async/main.cl) · [Files](examples/file_write/main.cl) · [TCP](examples/tcp_echo/main.cl)

## Where you can contribute

- **Build out Clust std and its FFI boundary.** The [delivery plan](docs/language-transition.md) defines the migration order and acceptance tests.
- **Extend collection iteration.** Today's collection loop reads elements through `len` and `at`. Mutable iteration, ranges and general iterator traits are open language work. [Iteration example](examples/clust_iteration) · [Specification](SPEC.md)
- **Help the next reader learn Clust.** Run an example and describe the first line or diagnostic you had to look up. A small example, a clearer error message or a failing test for an unsupported case gives contributors a concrete starting point. [Examples](examples) · [Language guide](docs/README.md)

For compiler changes, the architecture guide maps syntax, type checking, ownership analysis and Rust generation to their modules. Run `cargo test --workspace --locked` to exercise the project and `cargo fmt --all -- --check` to check formatting. [Compiler architecture](docs/architecture.md)

## Editor support

The [VS Code extension](lsp/vscode/README.md) bundles the Rust server and syntax highlighting. Open a Clust project for compiler diagnostics, completion, navigation, rename, type hints and formatting. Other editors can run the [language server](lsp/README.md) over stdio.
