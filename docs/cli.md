# CLI, Projects and FFI

Normative sources, in order of precedence: [SPEC.md](../SPEC.md), the [language transition](language-transition.md); current plan and status: [native compiler checkpoints](native-compiler-checkpoints.md). This document refines them for its topic.

The default source profile uses `.cl`, `new`, `self`, methods without `fn`, and colon result types (`: T`). The CLI rejects retired forms with `E0109`: `-> T` results, `fn(...)` closures, `core.weak` imports, `ref`/`ref var` patterns and prefix `*` dereference; the language server reports the same diagnostic. Only the historical `clust-legacy-test` runner still accepts them. Fields and declarations are private unless marked `pub`; constructors are always callable when their class is accessible. A private `fn main()` is a valid entry point. Every class requires one explicit constructor. Constructors cannot return early. Application source has no pointers; foreign calls are written inside `unsafe* { ... }`, and local unsafe function declarations are unsupported.

## Commands

```sh
clust check src/main.cl
clust emit-rust src/main.cl
clust build src/main.cl -o application
clust run src/main.cl -- argument1 argument2
```

`check` performs the implemented type, ownership and cleanup checks. `emit-llvm` prints verified-program LLVM IR for supported synchronous programs and owner-local resumable functions. File and manifest builds and runs use Clang directly for this subset. Set `CLUST_CLANG` to select its executable. LLVM continuations link the prebuilt `libclust_runtime.a` beside the compiler. Set `CLUST_RUNTIME_LIB` to select another archive for the same host ABI. Build both components with `cargo build --release --locked -p clust -p clust-runtime`. Other programs still fall back to the Rust backend during migration; this fallback is currently silent and requires rustc and Cargo (see [checkpoints](native-compiler-checkpoints.md)). `emit-rust` writes generated Rust to stdout. `build` creates an executable. `run` inherits the working directory and standard streams, forwards arguments after `--`, and returns the executable's exit code. File-based runs remove their temporary build directories after execution or compilation failure. The library does not yet provide a program-argument access API.

Debug and release both use [PURO](#puro) and check integer overflow by default. `--release` selects the backend optimization level. Use `--overflow-checks=off` to request wrapping arithmetic explicitly.

Set `CLUST_COMPILER_TIMINGS=1` to report preparation, each ownership/result-contract pass and final MIR verification times on standard error. This is a diagnostic aid and does not change code generation.

`syntax` and bounded reference `eval` are development commands. Reference execution reports `ForeignFunction` for external calls. Use native `run` for FFI.

## Project Manifest

Create `Clust.toml`:

```toml
[package]
name = "application"
entry = "src/main.cl"

[ffi]
library_paths = ["native"]
```

`entry` defaults to `src/main.cl`. The optional FFI directory list is resolved against the Clust project directory. Application Cargo dependency entries are retired. Unknown manifest sections and package keys are diagnosed.

```sh
clust check
clust build --release
clust run --release
clust build path/to/project -o application
```

With no input, the CLI reads `Clust.toml` in the current directory. A directory or an explicit `Clust.toml` path can also be supplied. Cargo builds use `--offline`, generate Rust and a Cargo manifest under `target/clust/generated`, retain Cargo's lockfile, and put executables under `target/clust/artifacts/debug` or `release`. Registry dependencies must already be cached. `CLUST_RUSTC` and `CLUST_CARGO` select the build tools. Object emission currently takes a source-file input rather than a manifest.

## Foreign calls

Use `extern "C"` declarations and call them inside `unsafe* { ... }`. See the [FFI guide](ffi.md) for supported value types and linking.

## Available Library Surface

```clust
use core.option.{Option, is_some, unwrap_or};
use core.result.{Result, is_ok};
```

`Option<T>` has `None` and `Some(T)`. `Result<T, E>` has `Ok(T)` and `Err(E)`. Payload access uses exhaustive `match`; the normal ownership rules apply. These modules are bundled with the compiler and need no dependency entry.

`print(value)` and `println(value)` accept one scalar or string. `assert(condition)` accepts a bool and unwinds on false. Output errors also follow the unwind path. Owned String values also print their UTF-8 contents. Formatting arguments are not implemented.

Experimental scalar and owned-resource programs may use `yield_now()` and `sleep(milliseconds)` from `core.time` inside ordinary functions and supported class methods. They select the main compiler's [native continuation path](native-continuations.md), not the legacy explicit async profile. Reference `eval` models these waits as immediate completion; native `run` executes the scheduler and timer. Resource cleanup remains explicit and destructors may not suspend.

Interfaces support default method bodies and static shorthand parameters such as `fn read(value: Read)`. Each shorthand parameter becomes an independent inferred generic parameter. Explicit implementations take precedence over defaults; conflicting defaults require an explicit implementation. Default bodies are checked against the interface contract rather than concrete implementation fields. Dynamic interfaces and class-polymorphic values retain actual payloads and dispatch through their runtime type. See the implementation status for generic boundaries.


Use `use core.vec.Vec;` and `use core.string.String;` to access the bundled collection and text APIs. Weak references use the built-in `weak T` type qualifier and need no import.

- `Vec<T>`: `new`, `len`, `capacity`, `reserve`, `push`, `pop` (Option), `at`, `at_mut`, `set` and `clear`. Index reads use `at`; indexed assignment uses `set` and destroys the replaced element. Growth moves elements without cloning. Live element borrows prevent invalidating growth/replacement.
- `String`: `new(str)`, byte `len`, `char_count`, `byte_at`/`at`, `append(str)`, `append_string(String)`, `push(char)`, `equals(String)`, `is_empty`, `clear` and `write`. The byte buffer remains private to preserve valid UTF-8.
- `for value in collection` performs read-only iteration with `len` and `at`. String elements are bytes.
- `weak T`: created implicitly from an owner where `weak T` is expected; supports `is_alive` and `with<R>(callback)`. The `core.weak` import and the `Weak<T>.new(target)` form are retired in application source. See [weak semantics](semantics/closures-and-weak.md).

Runnable fixtures include `clust_animals`, `clust_dynamic`, `clust_generic_inheritance`, `clust_generic_dynamic`, `clust_string`, `clust_iteration`, `clust_closures`, `clust_captures`, `clust_weak`, `clust_weak_identity` and `clust_weak_backedge`. Their nonzero exit codes are expected return values, not compiler failures.

## Native async applications

Use `fn main(): async` or `fn main(): async i32`. The native scheduler runs ordinary suspending calls and selects the platform I/O backend automatically. On Linux, io_uring is preferred with epoll fallback. On macOS, kqueue is preferred with poll fallback. Set `CLUST_IO_DIAGNOSTICS=1` to print the chosen backend and fallback reason. The environment variable `CLUST_IO_BACKEND` accepts `auto`, `poll`, and the supported platform-specific names. See [native continuations](native-continuations.md).

```clust
use core.time.{sleep};

fn calculate(value: i32): async i32 {
    sleep(1);
    return value * 2;
}

fn main(): async i32 {
    let task = spawn(calculate(21));
    return task.join();
}
```

`spawn` transfers eligible owned arguments; `join()` and `cancel()` consume the handle without an await expression and wait for descendant cleanup. Task results are scalars or plain-data aggregates. `core.fs` provides owned file open/create, `read_at` and `write_at`; `core.net` provides owned IPv4 TCP listen/connect/accept and bounded receive/send. Both use the selected native driver. Proven scalar CPU tasks may run on a work-stealing pool (`CLUST_WORKERS`); resource and suspending frames stay pinned to their owner.

The historical Rust adapter and Tokio profiles are archived in the [historical Rust integration record](rust-interop.md#archived-cli-profiles).

## PURO

Native `build`, `run` and `emit-llvm` use PURO by default for standalone files and manifest projects. The choice applies to debug and release builds, including supported object and archive outputs. COLI checks ownership before physical planning in every mode.

| `CLUST_PURO` | Native behavior |
| --- | --- |
| Unset or `optimize` | Use verified PURO transformations and bounded inlining. Fall back to the original verified graph when necessary. |
| `analyze` | Compute demand and obligations while emitting the same LLVM IR as `off`. |
| `off` | Bypass PURO for diagnostics and controlled comparisons. |

Set `CLUST_PURO_EXPLAIN=1` to print demand, obligations, parameter field paths, packed strides, connected owners and parameters, write-back masks, arena sizes, local identity slots, guarded updates, capacity choices, inlining costs and fallback reasons to stderr. LLVM IR stays on stdout. Build the CLI and runtime together before using parent-owned continuation frames. These commands exercise the default and both diagnostic modes.

```sh
cargo build --release --locked -p clust -p clust-runtime
CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm performance/puro-db/database.cl --release > target/database.ll
CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm performance/puro-graph/graph.cl --release > target/graph.ll
CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm performance/logquery/main.cl --release > target/logquery.ll
CLUST_PURO=analyze CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm performance/logquery/main.cl --release > target/analysis.ll
CLUST_PURO=off target/release/clust emit-llvm performance/logquery/main.cl --release > target/baseline.ll
cmp target/analysis.ll target/baseline.ll
```

`CLUST_COMPILER_TIMINGS=1` prints per-pass times to stderr. Contract passes include body checks and generic audits. COLI separates loan conflicts from definite initialization. MIR verification separates structure, contracts and ownership. LLVM reports whether verification evidence was reused. PURO timing includes physical MIR validation. See the [timing measurements](../performance/results/2026-12-16/puro-backend/README.md#where-compilation-time-went).

`syntax`, `check`, reference `eval` and `emit-rust` do not run the physical optimizer. The bootstrap Rust emitter also bypasses PURO if native emission is unavailable during `build` or `run`. Use `emit-llvm` to require LLVM coverage.
