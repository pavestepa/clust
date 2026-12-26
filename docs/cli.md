# CLI, Projects and FFI

Normative sources, in order of precedence: [SPEC.md](../SPEC.md), the [language transition](language-transition.md); current plan and status: [native compiler checkpoints](native-compiler-checkpoints.md). This document refines them for its topic.

The default source profile uses `.cl`, `new`, `self`, methods without `fn`, and colon result types (`: T`). The CLI rejects retired forms with `E0109`: `-> T` results, `fn(...)` closures, `core.weak` imports, `ref`/`ref var` patterns and prefix `*` dereference; the language server reports the same diagnostic. Only the historical `clust-legacy-test` runner still accepts them. Fields and declarations are private unless marked `pub`; constructors are always callable when their class is accessible. A private `fn main()` is a valid entry point. Every class requires one explicit constructor. Constructors cannot return early. Application source has no pointers; foreign calls are written inside `unsafe* { ... }`, and local unsafe function declarations are unsupported.

## Commands

Build the toolchain from the repository root with Rust 1.88 or newer, Python 3.9 or newer, Clang and `ar`. Use a matching runtime archive for continuation programs.

```sh
cargo build --release --locked -p clust -p clust-runtime
export PATH="$PWD/target/release:$PATH"
clust check examples/clust_counter/main.cl
clust emit-llvm examples/clust_counter/main.cl --coli-only
clust build examples/clust_counter/main.cl -o target/counter
clust run examples/clust_counter/main.cl -- argument1 argument2
```

| Compiler option | Effect |
| --- | --- |
| None | Use the [Clust implementation](../compiler/README.md) with PURO. No P14 selector runs. |
| `--coli-only` | Disable PURO for the input program. Keep ownership, initialization, lifetime and cleanup checks, ABI lowering and Clang optimization. |
| `--by-rust-compile` | Select the [Rust implementation](../compiler/rust/). Supported programs still use LLVM. This option selects the compiler implementation, independently of the optimizer. |
| Both | Run the Rust compiler with PURO disabled. |

Both flags work before the command or in its options. `clust --version` reports the selected implementation. Options after the `run` separator `--` belong to the program. `--release` selects the backend optimization level. Debug and release both check integer overflow by default. Use `--overflow-checks=off` for wrapping arithmetic.

`syntax` checks the entry grammar. `check` also verifies module resolution, types, ownership and cleanup. `emit-llvm` prints LLVM IR on stdout. `build` produces an executable, an object with `--emit=object`, or a static library with `--emit=staticlib`. Native async libraries are unsupported. `run` inherits the current directory and standard streams, forwards arguments after `--` and returns the program exit code. File runs remove temporary build products.

The Clust compiler reports an unsupported LLVM operation directly. It can discard an invalid PURO plan and retry baseline LLVM. The Rust implementation can also generate Rust during `build` or `run` when LLVM emission fails. Use `emit-llvm` to require LLVM on either implementation. `eval` and `emit-rust` always use the Rust reference implementation, even without the flag. Evaluation reports `ForeignFunction` for external calls.

```sh
clust run examples/clust_weak_identity/main.cl --by-rust-compile
clust eval examples/clust_counter/main.cl --by-rust-compile
clust emit-rust examples/clust_counter/main.cl --by-rust-compile
```

Set `CLUST_CLANG` or `CLUST_AR` to choose the application compiler driver or archiver. Continuations link `libclust_runtime.a` beside the CLI unless `CLUST_RUNTIME_LIB` specifies another matching archive. See [PURO modes](#puro) for diagnostic settings.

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

With no input the CLI reads `Clust.toml` in the current directory. A directory or an explicit manifest path also works. Native project builds write to `target/clust/artifacts/debug` or `release`. A requested `-o` path gets a copy. The native parser supports the documented manifest schema. General TOML compatibility remains open.

Only the Rust fallback can create generated Cargo projects under `target/clust/generated`. Those builds run offline and require cached dependencies. `CLUST_RUSTC` and `CLUST_CARGO` select those tools.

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

Runnable fixtures include `clust_animals`, `clust_dynamic`, `clust_generic_inheritance`, `clust_generic_dynamic`, `clust_string`, `clust_iteration`, `clust_closures`, `clust_captures`, `clust_weak`, `clust_weak_identity` and `clust_weak_backedge`. Use `--by-rust-compile` for `clust_weak_identity` and the [three I/O examples](../examples/README.md#compiler-coverage). Several examples return a nonzero result as the process exit code.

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

`spawn` transfers eligible owned arguments; `join()` and `cancel()` consume the handle without an await expression and wait for descendant cleanup. Task results are scalars or plain-data aggregates. `core.fs` provides owned file open/create, `read_at` and `write_at`; `core.net` provides owned IPv4 TCP listen/connect/accept and bounded receive/send. Both use the selected native driver. The current [file and TCP examples](../examples/README.md#compiler-coverage) require `--by-rust-compile` to generate the application code around this runtime. Proven scalar CPU tasks may run on a work-stealing pool (`CLUST_WORKERS`); resource and suspending frames stay pinned to their owner.

The historical Rust adapter and Tokio profiles are archived in the [historical Rust integration record](rust-interop.md#archived-cli-profiles).

## Semantic planning

The experimental selector accepts `off` (the default) and cumulative stages `s0` through `s6`. S0 collects summaries. S1–S6 can change checked native output in PURO optimize mode. With `CLUST_PURO=analyze` the planner only reports summaries. PURO off, COLI-only and the Rust compiler skip semantic planning.

```sh
CLUST_SEMANTIC=s6 CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
  performance/universality/incremental.cl --release --overflow-checks=on > target/updates.ll
```

Look for `SEM S5` on stderr to confirm that the update loop maintains the sum. Add `CLUST_SEMANTIC_TRACE=1` for MIR operations. Set `CLUST_SEMANTIC_PORTABLE=1` to disable the optional ARM64 dot-product schedule only. The remaining native target assumptions still apply. The [stage definitions](native-compiler-checkpoints.md#semantic-planning) describe the limits.

## PURO

Native `build`, `run` and `emit-llvm` use PURO by default for standalone files and manifest projects. The choice applies to debug and release builds, including supported object and archive outputs. COLI checks ownership before physical planning in every mode.

| `CLUST_PURO` | Native behavior |
| --- | --- |
| Unset or `optimize` | Use verified PURO transformations and bounded inlining. Fall back to the original verified graph when necessary. |
| `analyze` | Compute demand and obligations while emitting the same LLVM IR as `off`. |
| `off` | Bypass PURO for diagnostics and controlled comparisons. |

Native PURO enables [T1 through T4](native-compiler-checkpoints.md#five-compiler-transformations)
by default. The compiler still needs a proof at each use. T1 and T3 cover
checked byte sums, T2 sizes an initial byte append, and T4 specializes
complete packed little-endian fields on ARM64. T5 uses stack storage for a
bounded temporary buffer and remains experimental.

`CLUST_PURO_TRIALS` replaces the selected rules for a single invocation.
It has no effect in analysis mode, with PURO disabled or in the Rust backend.

| Setting | Rules requested in native optimize mode |
| --- | --- |
| Unset | T1, T2, T3 and T4 |
| `CLUST_PURO_TRIALS=''` | Original PURO before T1, with its other optimizations intact |
| `CLUST_PURO_TRIALS=t1` | Guarded byte sum without the explicit SIMD path |
| `CLUST_PURO_TRIALS=t3` | Vector sum including the T1 proof and a scalar tail |
| `CLUST_PURO_TRIALS=t5` | Scoped byte storage alone |
| `CLUST_PURO_TRIALS=t1,t2,t3,t4,t5` | Default rules plus T5 |

Use lowercase names separated by commas without spaces. A malformed or
unknown list disables the entire T1–T5 set. `CLUST_PURO_EXPLAIN=1` shows
which rules the compiler actually applied.

The explicit `--coli-only` flag takes precedence over `CLUST_PURO`. Set `CLUST_PURO_EXPLAIN=1` to print demand, obligations, parameter field paths, packed strides, connected owners and parameters, write-back masks, arena sizes, local identity slots, guarded updates, capacity choices, inlining costs and fallback reasons to stderr. LLVM IR stays on stdout. Build the CLI and runtime together before using parent-owned continuation frames. These commands exercise the default and both diagnostic modes.

```sh
cargo build --release --locked -p clust -p clust-runtime
CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm performance/puro-db/database.cl --release > target/database.ll
CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm performance/puro-graph/graph.cl --release > target/graph.ll
CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm performance/logquery/main.cl --release > target/logquery.ll
CLUST_PURO=analyze CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm performance/logquery/main.cl --release > target/analysis.ll
CLUST_PURO=off target/release/clust emit-llvm performance/logquery/main.cl --release > target/baseline.ll
cmp target/analysis.ll target/baseline.ll
```

With `--by-rust-compile`, `CLUST_COMPILER_TIMINGS=1` prints per-pass times to stderr. Contract passes include body checks and generic audits. COLI separates loan conflicts from definite initialization. MIR verification separates structure, contracts and ownership. LLVM reports whether verification evidence was reused. PURO timing includes physical MIR validation. See the [timing measurements](../performance/results/2026-12-16/puro-backend/README.md#where-compilation-time-went).

`syntax`, `check`, reference `eval` and `emit-rust` do not run the physical optimizer. The explicit Rust fallback also bypasses PURO if native emission is unavailable during `build` or `run`. Use `emit-llvm` to require LLVM coverage.
