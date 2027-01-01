# CLI, Projects and FFI

Normative sources, in order of precedence: [SPEC.md](../SPEC.md), the [language transition](language-transition.md); current plan and status: [native compiler checkpoints](native-compiler-checkpoints.md). This document refines them for its topic.

The default source profile uses `.cl`, `new`, `self`, `fn` methods, and colon result types (`: T`). The CLI rejects retired forms with `E0109`: `-> T` results, `fn(...)` closures, `core.weak` imports, `ref`/`ref var` patterns; the language server reports the same diagnostic. Only the historical `clust-legacy-test` runner still accepts them. Fields and declarations are private unless marked `pub`; constructors are always callable when their class is accessible. A private `fn main()` is a valid entry point. Every class requires one explicit constructor. Constructors cannot return early. Native raw pointer operations, [atomic operations](../SPEC.md#atomic-memory-operations) and foreign calls require `unsafe* { ... }`. The native compiler accepts synchronous `unsafe fn` declarations. Calls require an explicit unsafe block, including indirect calls. The Rust fallback and editor parser report native-only syntax for raw pointers, unsafe free functions and C callback types.

## Commands

Build the toolchain from the repository root with Rust 1.88 or newer, Python 3.9 or newer, Clang and `ar`. Use a matching runtime archive for continuation programs and [console applications](stdlib-console.md).

```sh
cargo build --release --locked -p clust -p clust-runtime
export PATH="$PWD/target/release:$PATH"
clust check examples/clust_counter/main.cl
clust run examples/application_semantics/main.cl
clust run examples/linked_tasks/main.cl
clust emit-llvm examples/clust_counter/main.cl --coli-only
clust build examples/clust_counter/main.cl -o target/counter
clust run examples/clust_counter/main.cl -- argument1 argument2
```

| Compiler option | Effect |
| --- | --- |
| None | Use the [Clust implementation](../compiler/README.md) with A8.4 semantic planning and PURO. No P14 selector runs. |
| `--coli-only` | Disable PURO for the input program. Keep ownership, initialization, lifetime and cleanup checks, ABI lowering and Clang optimization. |
| `--by-rust-compile` | Select the [Rust implementation](../compiler/rust/). Supported programs still use LLVM. This option selects the compiler implementation, independently of the optimizer. |
| Both | Run the Rust compiler with PURO disabled. |

The [object and task rules](semantics/behavior.md#default-application-behavior) are the same in all four modes. The examples check [assignment and field updates](../examples/application_semantics/main.cl) and [two outstanding tasks](../examples/linked_tasks/main.cl). Both exit with code `0`. `--coli-only` keeps these rules, including the checks for conflicting task access.

Both flags work before the command or in its options. `clust --version` reports the selected implementation. Options after the `run` separator `--` belong to the program. `--release` selects the backend optimization level. Debug and release both check integer overflow by default. Use `--overflow-checks=off` for wrapping arithmetic.

`syntax` checks the entry grammar. `check` also verifies module resolution, types, ownership and cleanup. Native `check` also validates target lowering without invoking the assembler or linker. `emit-llvm` prints LLVM IR on stdout. `build` produces an executable, an object with `--emit=object`, or a static library with `--emit=staticlib`. LLVM objects and archives can contain continuation frames. Link a matching runtime when producing the executable. `run` inherits the current directory and standard streams, forwards arguments after `--` and returns the program exit code. File runs remove temporary build products.

The Clust compiler reports an unsupported LLVM operation directly. It can discard an invalid PURO plan and retry baseline LLVM. The Rust implementation can also generate Rust during `build` or `run` when LLVM emission fails. Use `emit-llvm` to require LLVM on either implementation. `eval` and `emit-rust` always use the Rust reference implementation, even without the flag. Evaluation reports `ForeignFunction` for external calls.

```sh
clust run examples/clust_weak_identity/main.cl
clust eval examples/clust_counter/main.cl --by-rust-compile
clust emit-rust examples/clust_counter/main.cl --by-rust-compile
```

Set `CLUST_CLANG` or `CLUST_AR` to choose the application compiler driver or archiver. Continuations link `libclust_runtime.a` beside the CLI unless `CLUST_RUNTIME_LIB` specifies another matching archive. See [PURO modes](#puro) for diagnostic settings.

### Selecting the Clust runtime

`CLUST_RUNTIME=clust` selects the independent [Clust runtime](../runtime/README.md#native-clust-runtime) and v3 I/O lowering in the native compiler. With the variable unset or set to `rust`, the compiler preserves the v1/v2 reference path. `CLUST_RUNTIME_LIB` overrides the path after selecting the ABI. A v3 object requires a v3 archive. The separate `--by-rust-compile` option changes the compiler implementation.

```sh
python3 -B runtime/clust/build_runtime.py
CLUST_RUNTIME=clust target/release/clust run examples/clust_continuations_resources/main.cl --release
```

### Selecting a synchronous runtime

A synchronous LLVM object or static library can reference runtime symbols for text and shared cells. Build it without a preinstalled runtime, then choose one provider at the final link. This also applies to the Rust reference compiler when it emits LLVM. A program with continuation frames or task cleanup requires a complete runtime at final link.

To use the [independent synchronous archive](../runtime/README.md#independent-synchronous-runtime) with a single executable, run the following from the repository root after building the CLI.

```sh
python3 runtime/clust/build_leaf.py
CLUST_RUNTIME_LIB="$PWD/target/release/libclust_leaf.a" \
  target/release/clust run cli/tests/fixtures/system/leaf.cl --release
```

To defer the choice, emit an application object and link it directly. The second command selects the Clust provider.

```sh
target/release/clust build cli/tests/fixtures/system/leaf.cl --release --emit=object -o target/app.o
clang target/app.o target/release/libclust_leaf.a -pthread -o target/app
```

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

- `Vec<T>`: `new`, `len`, `capacity`, `reserve`, `push`, `pop` (Option), `at`, `clone`, `set` and `clear`. Writable indices support calls such as `items[i].finish()`. Index reads use `at`; indexed assignment uses `set` and destroys the replaced element. Growth moves elements without cloning. Live element borrows prevent invalidating growth/replacement.
- `String`: `new(str)`, `clone`, byte `len`, `char_count`, `byte_at`/`at`, `append(str)`, `append_string(String)`, `push(char)`, `equals(String)`, `is_empty`, `clear` and `write`. The byte buffer remains private to preserve valid UTF-8.
- `for value in collection` performs read-only iteration with `len` and `at`. String elements are bytes.
- `weak T`: created implicitly from an owner where `weak T` is expected; supports `is_alive` and `with<R>(callback)`. The `core.weak` import and the `Weak<T>.new(target)` form are retired in application source. See [weak semantics](semantics/closures-and-weak.md).

Runnable fixtures include `clust_animals`, `clust_dynamic`, `clust_generic_inheritance`, `clust_generic_dynamic`, `clust_string`, `clust_iteration`, `clust_closures`, `clust_captures`, `clust_weak`, `clust_weak_identity` and `clust_weak_backedge`. Use `CLUST_RUNTIME=clust` or `--by-rust-compile` for the [three I/O examples](../examples/README.md#compiler-coverage). Several examples return a nonzero result as the process exit code.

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

`spawn` transfers eligible owned arguments. Use `is_finished()` to observe readiness. Both `join()` and `cancel()` consume the handle and wait for descendant cleanup. See [standard library concurrency](stdlib-concurrency.md) for channels, locks, atomics, timeouts, selection and bounded task groups. Task results are scalars or plain-data aggregates. `core.fs` provides owned file open/create, `read_at` and `write_at`; the [network library](stdlib-network.md) supports IPv4, IPv6, DNS, Unix sockets, datagrams, TLS and streaming HTTP/1.1. The original IPv4 TCP and file requests use the selected native driver. Use `CLUST_RUNTIME=clust` for the [file and TCP examples](../examples/README.md#compiler-coverage) with native LLVM, or `--by-rust-compile` for the reference application path. Proven scalar CPU tasks may run on a work-stealing pool (`CLUST_WORKERS`); resource and suspending frames stay pinned to their owner.

The [extended standard library](stdlib-extended.md) covers the bundled data formats, calendar, time zones, SQLite, templates, compression, cryptographic operations and profiling. See [installation and example](stdlib-extended.md#installation-and-example) for the runtime dependencies and a complete CSV-to-HTML application.

The historical Rust adapter and Tokio profiles are archived in the [historical Rust integration record](rust-interop.md#archived-cli-profiles).

## Semantic planning

Native `emit-llvm`, `build` and `run` use [A8.4](semantic-planning.md#a84-reusing-conditional-summaries-and-pricing-code-growth) in debug and release. An unset or empty `CLUST_SEMANTIC` selects `a8.4`. LIRA identifies candidates before COLI, SEAL proves legality on the current graph and ARCO prices code growth. The cache is disabled unless `CLUST_SEMANTIC_CACHE` names an existing directory.

| Setting | Native application behavior |
| --- | --- |
| No override or `CLUST_SEMANTIC=a8.4` | A8.4 with PURO and U13 model plans. Checked rewrites require checked arithmetic. |
| `CLUST_SEMANTIC=off` | Previous PURO planning with the semantic stages disabled. |
| `CLUST_PURO=analyze` | Report analysis and emit baseline LLVM. |
| `CLUST_PURO=off` or `--coli-only` | Skip both planning layers and keep COLI validation. |

To compare against the earlier pipeline, run both commands from the repository root.

```sh
CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm performance/universality/composition.cl --release > target/current.ll
CLUST_SEMANTIC=off target/release/clust emit-llvm performance/universality/composition.cl --release > target/previous.ll
```

The remaining selectors reproduce earlier checkpoints. Stages `s0` through `s6` start on verified MIR. S0 collects summaries. S1–S6 can change checked native output in PURO optimize mode. Stages `u0` through `u3` keep the S6 schedules and move conditional discovery before COLI. U1 adds symbolic byte sums, U2 extends independent updates and U3 composes read-only helper calls. Stages `v0` through `v3` extend U3 with typed read bounds, nested fields, guards across control-flow paths and bounded unsigned sums. COLI validates the original program in all modes. With `CLUST_PURO=analyze` the planner only reports summaries. PURO off, COLI-only and the Rust compiler skip semantic planning.

```sh
CLUST_SEMANTIC=s6 CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
  performance/universality/incremental.cl --release --overflow-checks=on > target/updates.ll
```

Look for `SEM S5` on stderr to confirm that the update loop maintains the sum. With `CLUST_SEMANTIC=u3`, compare `provisional` and `confirmed` in the `SEM U0` lines using the [summary bits](semantic-planning.md#conditional-analysis-before-coli). For S0–S6 add `CLUST_SEMANTIC_TRACE=1` for MIR operations. Set `CLUST_SEMANTIC_PORTABLE=1` to disable the optional ARM64 dot-product schedule only. The remaining native target assumptions still apply. The [stage definitions](native-compiler-checkpoints.md#semantic-planning) describe the limits.

Use the [typed example](../performance/universality/observations.cl) to inspect read proofs and guarded sums.

```sh
CLUST_SEMANTIC=v3 CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
  performance/universality/observations.cl --release --overflow-checks=on > target/observations.ll
```

`SEM V0` identifies each proved read. `SEM V1` adds a field path depth. `SEM V2` indicates that the proof needed the reverse control-flow search. `SEM V3` reports a selected reduction and the leaf type. Read proofs may also appear with `CLUST_PURO=analyze`. A V3 reduction requires optimize mode and checked arithmetic. See the [proof conditions](semantic-planning.md#typed-symbolic-analysis).

### LIRA, SEAL and ARCO

Use `CLUST_SEMANTIC=a0` for the V3-equivalent split into named phases. The next stages are cumulative. A1 handles two-index expressions, A2 checks unrelated writes to private arrays and A3 compares accumulator widths for unsigned words on ARM64. These native compiler settings select earlier checkpoints. No source annotation is required.

```sh
CLUST_SEMANTIC=a3 CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
  performance/universality/planning.cl --release --overflow-checks=on > target/planning.ll
```

Look for `LIRA` proposal counts, `SEAL` contract counts and individual `SEAL A1` or `SEAL A2` read proofs on stderr. `ARCO A3` identifies the guarded schedule, lower and upper lengths and fallback. A missing proof leaves checked execution in place. See the [phase contracts](semantic-planning.md#lira-seal-and-arco) and [checkpoint record](native-compiler-checkpoints.md#lira-seal-and-arco).

### Experimental service selection

Use `CLUST_SEMANTIC=f0` on top of A3 for synchronous byte handlers or `CLUST_SEMANTIC=f1` to include private integer point storage. Both require checked arithmetic and optimization for publication. The host must still accept the contract. Analysis mode only explains candidates.

```sh
CLUST_SEMANTIC=f1 CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
  performance/universality/planning.cl --release --overflow-checks=on > target/handlers.ll
grep '^; clust.service' target/handlers.ll
```

A `clust.service.v1` comment is a possible binding for a compatible host. A `clust.points.v1` comment supplies a mask of eligible key arguments. An ordinary linker ignores these comments. The example above exports `study` with a read-only byte input. Its machine code stays unchanged. See [host contracts](semantic-planning.md#host-obligations) and the [benchmark adapter](../performance/todo/README.md#automatic-service-selection).

Use `CLUST_SEMANTIC=f2` to include direct byte transfers. This selector inherits F0 and F1. The [packet example](../performance/specializations/buffers.cl) uses no application-specific handler.

```sh
CLUST_SEMANTIC=f2 CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
  performance/specializations/buffers.cl --release --overflow-checks=on > target/relay.ll
grep '^; clust.buffers' target/relay.ll
```

Look for `SEAL F2` and `ARCO F2` in the explanation and a `clust.buffers.v1` offer in the IR. The usual `relay` export still uses the original callbacks. Only a host that satisfies the [buffer contract](semantic-planning.md#f2-direct-byte-transfers) can use the second entry point.

Use `CLUST_SEMANTIC=f3` in the same command to enable [buffer pricing](semantic-planning.md#f3-pricing-direct-access). On Darwin ARM64, `ARCO F3` reports `direct-min-input` and `buffered-min-input` in bytes. The two trailing numbers in `clust.buffers.v2` carry those minimums to the host. For the packet relay both are zero. An input-only handler has minimums of 384 and zero. Other targets report `reason=unpriced-target` for eligible transfers and keep the ordinary export. A8.4 includes F3 pricing.

## PURO

Native `check`, `build`, `run` and `emit-llvm` use A8.4 with PURO and U13 model plans by default for standalone files and manifest projects. The choice applies to debug and release builds, including supported object and archive outputs. COLI checks ownership before physical planning in every mode.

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
| `CLUST_PURO_TRIALS=''` | Disable T1–T5 and retain the other PURO optimizations |
| `CLUST_PURO_TRIALS=t1` | Guarded byte sum without the explicit SIMD path |
| `CLUST_PURO_TRIALS=t3` | Vector sum including the T1 proof and a scalar tail |
| `CLUST_PURO_TRIALS=t5` | Scoped byte storage alone |
| `CLUST_PURO_TRIALS=t1,t2,t3,t4,t5` | Default rules plus T5 |

Use lowercase names separated by commas without spaces. A malformed or
unknown list disables the entire T1–T5 set. `CLUST_PURO_EXPLAIN=1` shows
which rules the compiler actually applied.

### Model plans

Native PURO selects the complete [U13 pipeline](native-compiler-checkpoints.md#puro-model-default-31-december-2026) by default. `CLUST_PURO_MODELS` is independent of the T1–T5 trial list.

| Model selector | Effect in native optimize mode |
| --- | --- |
| Unset | U13 with A8.4. Earlier named semantic stages keep their historical behavior. |
| `0` | Disable the model rules while retaining the other PURO optimizations. |
| `1` through `10` | Apply the cumulative M rules through that level. |
| `11`, `12`, `13` | Keep M1–M10 and add the cumulative generalizations through the selected level. |
| `14` | Add M14 to U13 and specialize a loader when a caller overwrites a byte field before observing its snapshot. |
| `15` | Include M14 and skip a byte comparison when a snapshot returns unchanged to the same indexed row. Preserve the normal setter when capacity or cleanup could change. |
| Empty or malformed | Disable the model rules. |

M1–M5 cover owned snapshots, changed-field writes, immutable reads, allocation reuse and compact record metadata.
M6 adds interprocedural lifetime analysis. M7 through M10 cover temporary
byte ranges, short text literals, decimal output and storage for owned
model bytes. Levels 11–13 retain M10 and add the cumulative
[generalization stages](native-compiler-checkpoints.md#generalizing-model-plans-through-lira-seal-and-arco).
U11 handles typed snapshots, scalar fields and record alignment. U12 checks
multiple byte fields and bulk writers. U13 follows text wrappers, verifies
unsigned decimal writers and selects storage for persistent collections.
See the [original rules and limits](native-compiler-checkpoints.md#model-storage-experiments).
The model rules apply only in native optimize mode. Use `CLUST_PURO_EXPLAIN=1` to distinguish a selected
guard from an unsupported program shape. Runtime guard success counts
require separate instrumentation.

```sh
CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm performance/todo/objects/main.cl --release > target/models.ll
CLUST_PURO_MODELS=0 target/release/clust emit-llvm performance/todo/objects/main.cl --release > target/pre-models.ll
```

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

Native `check` plans and validates lowering without writing artifacts. Use matching runtime and optimizer selections for `check` and `build`. The grammar check, Rust reference checker, `eval` and `emit-rust` skip physical planning. The explicit Rust fallback also bypasses PURO if native emission is unavailable during `build` or `run`. Use `emit-llvm` to require LLVM coverage.

### Related arrays, helper effects and storage selection

The cumulative order continues from `f3` through `a4`, `a5` and `a6`. The [release review](semantic-planning.md#a7-release-review) selector `a7` keeps the proofs and revises two A6 choices. A8.4 inherits the A7 decisions. Use the same checked release flags to compare selectors.

```sh
CLUST_SEMANTIC=a4 CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
  performance/universality/relations.cl --release --overflow-checks=on >/dev/null
CLUST_SEMANTIC=a5 CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
  performance/universality/effects.cl --release --overflow-checks=on >/dev/null
CLUST_SEMANTIC=a6 CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
  performance/universality/kernels.cl --release --overflow-checks=on >/dev/null
CLUST_SEMANTIC=a7 CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
  performance/universality/kernels.cl --release --overflow-checks=on >/dev/null
```

Look for `SEM V0` on each proven read, `SEAL A5` for direct helper classifications and `ARCO A6` for selected representations on ARM64. Use `observations.cl` in the same directory to inspect the word-sum guard. See the [proof conditions](semantic-planning.md#a4-related-lengths-and-strides) and [measurements](../performance/results/2026-12-27/advance/README.md).

On the eligible graph, `ARCO A7` reports `stride=8` and the reason it rejected compact indices. On dynamic word sums it reports `guard=paired`. The release review keeps the wide work list and omits the second sum loop only for known callers below 16 words. Turn off explanations during performance runs.

### Independent computation fragments

The experimental [A8.1 selector](semantic-planning.md#a8-independent-computation-fragments) extends A7. To see the decision on a word sum whose consumer also reads the final loop index, run the following from the repository root.

```sh
CLUST_SEMANTIC=a8 CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
  performance/universality/fragments.cl --release --overflow-checks=on >/dev/null
```

Look for `LIRA A8` with preheader and continuation block numbers, `SEAL A8` for the live outputs, `ARCO A8` for the guarded schedule and `SEM V3` for the typed reduction. Set `CLUST_SEMANTIC=a7` on the same input to compare. Unset the variable to return to A8.4.

### Internal entries and observed loop counters

To compare [A8.2](semantic-planning.md#a82-internal-entries-and-additional-outputs) to A8.1 on the same reduction after a branch, run both selectors.

```sh
for stage in a8 a8.2
do
  CLUST_SEMANTIC="$stage" CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
    performance/universality/entries.cl --release --overflow-checks=on >/dev/null
done
```

The new decision names the initialization block under `LIRA A8.2`. `SEAL A8.2` confirms the input loan and seeds. `ARCO A8.2` lists the restored outputs. In this example the loop must preserve both `total` and `index`. Earlier matches can still use the existing `A8` diagnostics. Both selectors are experimental.

### Several loop regions in one function

Compare [A8.3](semantic-planning.md#a83-composing-disjoint-regions) with A8.2 on two sums separated by an early return.

```sh
for stage in a8.2 a8.3
do
  CLUST_SEMANTIC="$stage" CLUST_PURO_EXPLAIN=1 target/release/clust emit-llvm \
    performance/universality/composition.cl --release --overflow-checks=on >/dev/null
done
```

Look for two different preheaders and continuations in the `LIRA A8` messages, then `SEAL A8.3` and `ARCO A8.3` with `composed fragments=2`. A single successful match retains the earlier diagnostics. Omit the environment variable to include the A8.4 code budget.

For [A8.4](semantic-planning.md#a84-reusing-conditional-summaries-and-pricing-code-growth), use an existing writable directory to retain conditional LIRA summaries between checked optimized emissions.

```sh
cache=$(mktemp -d)
for run in 1 2
do
  CLUST_SEMANTIC_CACHE="$cache" CLUST_PURO_EXPLAIN=1 \
    target/release/clust emit-llvm performance/universality/composition.cl \
    --release --overflow-checks=on > "$cache/run-$run.ll"
done
cmp "$cache/run-1.ll" "$cache/run-2.ll"
```

The first invocation reports `cache=miss` and the second reports `cache=hit`. Both report fresh SEAL verification. Look for `ARCO A8.4` to see the estimated extra bytes, budget and number of deferred loops. Omit `CLUST_SEMANTIC_CACHE` to measure A8.4 with fresh analysis. Removing the generated `lira-a84-v1.bin` clears the summaries.
