# Clust

<img src="docs/clust_logo.svg" alt="Clust logo" width="160">

[![Clust code showing Cat and Dog inheriting from Animal and used together in a vector](docs/clust-generic-inheritance.png)](examples/clust_generic_inheritance/main.cl)

**Write semantics. Compile consequences.**

Clust is an experimental native language with classes, methods and automatic memory cleanup. You describe what a program must do. The compiler aims to work backward from each use to decide which values need storage, which can flow directly to a consumer and which computations can disappear safely.

## Language direction

Imagine parsing a list of users just to sum their IDs. Clust should be able to validate every record and accumulate the IDs without building a list of user objects. If the last record is invalid, the program must still report the same error. If a caller keeps the list, the compiler must provide the data it needs.

This is the research goal of **PURO (Pure Utility-Reshaping Optimization)**. COLI proves ownership and lifetime constraints. PURO searches for a physical implementation within those constraints. We will compare runtime and memory use with hand-optimized Rust. The initial [build-time ceiling](docs/native-compiler-checkpoints.md#build-time-and-code-size-budget) is +50% for clean and incremental release builds, with parity as the longer-term goal.

## What runs today

The compiler lowers supported synchronous programs and owner-local continuations to LLVM IR and builds them with Clang. Other programs still fall back to generated Rust and require rustc and Cargo. Clust supports explicit FFI, async result effects, lexical owner promotion and initial COLI-guided placement. An opt-in PURO prototype analyzes consumer demand and tests two bounded optimizations on the [Todo backend and reduction workload](performance/todo/README.md). See the [research and implementation plan](docs/native-compiler-checkpoints.md#puro-research-and-implementation), [compiler design](docs/architecture.md#puro-planner-design) and [runnable examples](examples/README.md).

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

We ran the same integer loop in Clust and handwritten Rust. Each run performed two million updates. Both versions used the same Rust compiler (1.100.0), optimization level 3 and wrapping arithmetic on arm64 macOS. Clust checks integer overflow by default in both debug and release; this comparison disables the checks on both sides (`--overflow-checks=off`) to measure the same arithmetic. The benchmark alternates run order, checks that both results match and reports the median of nine runs. It times only the loop call.

```mermaid
xychart-beta
    title "Integer loop runtime (lower is faster)"
    x-axis ["Handwritten Rust", "Clust"]
    y-axis "Milliseconds" 0 --> 3.5
    bar [2.883, 2.938]
```

The medians were **2.883 ms for Rust** and **2.938 ms for Clust**. This measures arithmetic throughput on one machine. Allocation-heavy programs exercise different parts of the compiler. [Vector allocation measurements](performance/vec-growth/README.md)

Reproduce the loop comparison from the repository root:

```sh
cargo test --locked -p clust-core --test performance -- --ignored --nocapture
```

## What works today?

Clust is a working prototype with inheritance, interfaces, generics, result matching, strings and vectors. Ordinary calls can suspend through the `: async T` effect and resume on a native continuation scheduler. Native tasks support owned captures, plain-data results, descendant draining, cooperative cancellation and verified scalar work stealing. The bundled file library supports bounded reads and writes; the TCP library supports cancellable IPv4 connections. General lexical task groups, channels and full scheduler mobility remain planned. [Classes](examples/clust_animals) · [Collections](examples/clust_iteration) · [Async tasks](examples/clust_async/main.cl) · [Files](examples/file_write/main.cl) · [TCP](examples/tcp_echo/main.cl)

## Where you can contribute

- **Build out Clust std and its FFI boundary.** The [delivery plan](docs/language-transition.md) defines the migration order and acceptance tests.
- **Extend collection iteration.** Today's collection loop reads elements through `len` and `at`. Mutable iteration, ranges and general iterator traits are open language work. [Iteration example](examples/clust_iteration) · [Specification](SPEC.md)
- **Help the next reader learn Clust.** Run an example and describe the first line or diagnostic you had to look up. A small example, a clearer error message or a failing test for an unsupported case gives contributors a concrete starting point. [Examples](examples) · [Language guide](docs/README.md)

For compiler changes, the architecture guide maps syntax, type checking, ownership analysis and Rust generation to their modules. Run `cargo test --workspace --locked` to exercise the project and `cargo fmt --all -- --check` to check formatting. [Compiler architecture](docs/architecture.md)

## Editor support

The [VS Code extension](lsp/vscode/README.md) bundles the Rust server and syntax highlighting. Open a Clust project for compiler diagnostics, completion, navigation, rename, type hints and formatting. Other editors can run the [language server](lsp/README.md) over stdio.
