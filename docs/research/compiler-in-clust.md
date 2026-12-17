# Testing PURO with a Clust compiler written in Clust

Use the [current handoff and gates](../native-compiler-checkpoints.md#compiler-in-clust-experiment) as the sole progress record. Read [AGENTS.md](../../AGENTS.md), [SPEC.md](../../SPEC.md) and the [language transition](../language-transition.md) first. This protocol defines the experiment on the isolated branch. The language is unchanged. The approved [C1 host extension](../../performance/puro-compiler/checkpoints/c1-001/README.md) is isolated from the frozen Rust control.

The primary workload is compiling real Clust sources with a compiler written in ordinary application Clust. Measure whether PURO can choose efficient layouts and lifetimes for that compiler. Separately test whether its own implementation of PURO preserves the programs it compiles. Keep the existing Clang toolchain and prebuilt runtime fixed. A successful bootstrap establishes coverage of the port's own source. It cannot establish universal optimality.

The [current compiler](../../compiler/README.md) is the default for application builds. Its [source map](../../compiler/src/README.md) replaces the flat experimental layout. The [experiment directory](../../performance/puro-compiler/README.md#current-source-layout) documents how to stage inputs for the older tools. Keep their pinned controls separate from the current CLI.

## Original experiment procedure

1. The original source lived beside the oracle and fixtures under `performance/puro-compiler/`. The [active compiler](../../compiler/README.md) now lives under `compiler/`. Use the original snapshots for hash-pinned reproductions.
2. Resolve implementation and host limitations directly. Reproduce each failure, retain a small test, document the decision, implement the general fix and rerun both modes against the frozen control. Preserve the underlying language contract and record any host changes for matched comparisons.
3. Keep verified and unfinished snapshots separately with `lab.py snapshot NAME`. Use a fresh name and verify recovery over the pinned base. Update the handoff after passing each slice. Keep existing edits intact and avoid switching branches, staging or committing.
4. Escalate only genuinely unresolved external dependencies or decisions requiring user authority. Continue independent work. Keep bootstrap and timing gates tied to verified behavior.

## Reference preflight

The pinned tree is `1fcb467c05262b6a9539cca29259ff76305bf66c`. Its four Rust source roots contain 385 tracked `.rs` files and 58,176 physical lines including tests embedded in source, comments, historical code and blank lines. This inventory estimates scope only.

| Rust root | Files | Lines | Reference boundary |
| --- | ---: | ---: | --- |
| [frontend](../../compiler/rust/frontend/src/lib.rs) | 69 | 7,534 | Sources, lexing, parsing, AST and modules |
| [semantics](../../compiler/rust/semantics/src/lib.rs) | 6 | 646 | Integer operations, layout and storage modes |
| [core](../../compiler/rust/core/src/lib.rs) | 281 | 46,739 | Checker, HIR, MIR, interpreters, PURO and emission |
| [CLI](../../cli/src/main.rs) | 29 | 3,257 | Driver, manifests, diagnostics, tools and output |

On 16 December 2026 the following commands succeeded on macOS ARM64 with Rust 1.100.0 and Apple Clang 21.0.0. The two test commands passed 53 and 43 tests respectively. These checks cover the Rust reference only.

```sh
cargo build --locked --offline --release -p clust -p clust-runtime
cargo test --locked --offline -p clust-frontend -p clust-semantics
cargo test --locked --offline -p clust-core --test mir_verify --test loans --test drop_plan --test suspension --test modules
shasum -a 256 target/release/clust target/release/libclust_runtime.a
```

| Local artifact | Observed SHA-256 |
| --- | --- |
| `clust` | `7c8bc537f86d99663117a220fcbd63245a1437b5f7d53e0b66961c7648f2a4c5` |
| `libclust_runtime.a` | `1c84f55e89c1c278d94ef82970140ab2621b2fc0ba5226b052bdb40314a220a2` |

The inventory treated every tracked `.cl` under `examples/` and `performance/` at that revision as a separate CLI input. It used `--release --overflow-checks=on`, explicit `optimize` for `syntax` and `check`, and all three modes for `emit-llvm`. Explanations and timings were unset. Counts are successful commands.

| Inputs | Files | Syntax | Check | LLVM off | LLVM analyze | LLVM optimize |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Examples | 43 | 43 | 43 | 35 | 35 | 35 |
| Performance | 64 | 64 | 60 | 60 | 60 | 60 |

The `off` and `analyze` status and both output streams matched on all 107 inputs. Two single-active-reference fixtures (`tasks_copy.cl` and `rows_copy.cl`) reported E0381. The separately supplied Todo fragments `async_pg/http.cl` and `clust/postgres.cl` reported E0310 as standalone files. Test their intended assembled inputs separately. The following eight examples passed checking and were refused by native emission in every mode.

| Example directories | Observed reason |
| --- | --- |
| `clust_animals`, `clust_continuations_resources`, `clust_iteration`, `owned_buffer` | Vec elements need individual cleanup |
| `clust_weak_identity` | Aggregate needs managed class storage |
| `file_read`, `file_write` | Unsupported native aggregate element |
| `tcp_echo` | Child suspension needs a nested continuation frame |

Only `examples/typed_array/main.cl` was also linked and executed in this preflight. Both native builds with Rust tools disabled returned 14 with empty output streams. The other emission checks do not establish executable correctness. No performance samples of the port exist.

### Matched host after C1-001

Keep the original Rust build and public frontend oracle pinned to the C0 commit. They preserve the original comparison and its known negative controls. The approved host extends native layout and cleanup for owned vector elements. Use `python3 -B performance/puro-compiler/lab.py host-check` to build both versions and compare the same 107 inputs. The [resolution manifest](../../performance/puro-compiler/checkpoints/c1-001/resolution.json) records the exact host source changes by hash, binary identities, 99 native successes per mode, the changed diagnostic and executions. The pinned runtime is identical. The archived source overlay is sufficient to recreate this host over C0.

For the remaining gates, R denotes the Rust compiler with the [current verified host overlay](../../performance/puro-compiler/checkpoints/c3-syntax/host.json). Build C-off and C-on with this R. Use it for matched IR, refusal, bootstrap and timing comparisons. Keep C0 available separately for historical results. The C0 frontend remains the oracle for source locations, tokens and diagnostics. Verify the source files against the resolution manifest before timing or accepting parity. Preserve the previous matched pair and reproducer when extending the host.

## C0 comparison harness

- Use `git archive` of the pinned tree into a clean, isolated directory. Run the preflight commands there with a dedicated Cargo target directory. Record Rust, Clang, OS, CPU, hashes of binaries, flags, dependency lock, library and runtime. Rebuilds can have different hashes. Use one pinned build per comparison. Never edit the frozen reference to make a case pass.
- Select files from the **pinned** revision with `git ls-tree -r --name-only <sha> -- examples performance` and the `.cl` suffix. Store relative path, input bytes hash, package, dependency hashes, kind, expected outcome at each phase and exact invocation. Keep the 12 bundled `stdlib/*.cl` files in the trusted-module suite. Add the Todo compositions from [compare.py](../../performance/todo/compare.py) and [build.rs](../../performance/todo/async_pg/build.rs) separately.
- For C0 compare public behavior against the unmodified Rust CLI. For internal records, use a small separate Rust executable calling the pinned crates directly, with its own Cargo workspace. Use test-only instrumentation on a separate reference copy if a private boundary cannot be observed. Confirm public output still matches. Never time the instrumented build as the Rust CLI.
- Start with `clust_frontend::lexer::lex`, `Source::location` and `Diagnostic::render`. Use a versioned length-prefixed byte format for fixture transport. Include a stable file ID, path bytes and raw source bytes. Feed identical bytes at runtime. Reject malformed or truncated frames. Keep parsing, name resolution and all compiler decisions inside the implementation under test. The runner may launch tools and collect results.
- Test one command per case with a timeout. Capture status, signal, stdout and stderr separately. Keep the original artifacts. Compare exact ordered records, including tags, raw integer and float bits, payloads, byte spans, generated roles, notes and edge kinds. Replace only the declared temporary root prefix in paths. Never sort diagnostics, strip error locations or compare only counts or hashes. On a mismatch retain the first differing record and its context.
- Validate the comparator with a changed span, a missing note, a swapped edge and a truncated result. Add new records when each phase becomes available. Golden files belong to the runner and must never be readable inputs to the compiler under test.

[CLI dispatch](../../cli/src/sync_command.rs) can silently select the Rust emitter on `build` or `run`. For every candidate binary first require a successful `emit-llvm` and then a native build from the same inputs and settings with Cargo and rustc unavailable. The following example is executable after preflight from the reference root. Use a fresh output directory per invocation.

```sh
(
  set -eu
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/clust-puro-check.XXXXXXXX")
  unset CLUST_PURO_EXPLAIN CLUST_COMPILER_TIMINGS
  export CLUST_RUSTC="$scratch/no-rustc" CLUST_CARGO="$scratch/no-cargo"
  export CLUST_RUNTIME_LIB="$PWD/target/release/libclust_runtime.a"
  src=examples/typed_array/main.cl
  for mode in off optimize
  do
    export CLUST_PURO="$mode"
    target/release/clust emit-llvm "$src" --release --overflow-checks=on > "$scratch/$mode.ll"
    target/release/clust build "$src" --release --overflow-checks=on -o "$scratch/$mode"
    program_exit=0
    "$scratch/$mode" > "$scratch/$mode.out" 2> "$scratch/$mode.err" || program_exit=$?
    test "$program_exit" -eq 14
    test ! -s "$scratch/$mode.out"
    test ! -s "$scratch/$mode.err"
  done
)
```

Record the Clang invocation and hashes of the IR, linked runtime and executable. Reject stale binaries, missing output and any Rust fallback. Keep the normal Rust build tools available for constructing the reference in its own process. During bootstrap also make the old compiler unavailable to the new compiler.

## Phase contracts

### C1 and C2. Source storage and lexing

**First end-to-end slice.** Send an empty input, a nonzero file ID, a word followed by CRLF and an invalid character through both source readers. Compare line starts, valid and invalid byte positions, emitted tokens, the EOF span and rendered errors. Expand to complete lexing before starting the parser.

Probe the necessary shapes in small native programs before each use. Run the same probe with planning off and on. Test growable byte buffers, tagged token records with owned payloads, nested arrays, replacement, cleanup on error, generics and mutation across helper calls. Later probe recursive syntax, ordered key lookup, wide integers, real file I/O and process invocation before relying on them. Classify each as supported, known refusal or new blocker. Do not silently substitute an index for an owning reference.

- Use ordinary application syntax. `main` takes no parameters. A framed stdin/stdout harness can use the documented [scalar C ABI](../ffi.md) for byte transport. Keep foreign calls inside a narrow I/O module. No raw application pointers, parsing in C, Rust callbacks or source-specific answers. Probe `core.fs` separately given the existing native refusals. A runner that invokes Clang externally qualifies only for a phase comparison.
- [Source](../../compiler/rust/frontend/src/source.rs) stores byte offsets but reports one-based Unicode scalar columns. Check CR, LF, CRLF, BOM, multibyte boundaries, end positions and failed UTF-8 reads before lexing. Preserve `Span::synthetic`, its saturating arithmetic and `source_origin`. A generated analysis key must remain distinct even when errors point to the same location.
- [Lexing](../../compiler/rust/frontend/src/lexer.rs) accepts ASCII identifiers and distinguishes unexpected alphabetic scalars (E0110) from other unknown characters (E0001). Preserve the pinned Unicode classification, symbol priority, nested comments with newline tokens, malformed numeric recovery, escape decoding and EOF after errors. Include `1..2`, `>>=`, invalid scalars, embedded zero bytes and input split at every UTF-8 boundary. Run the [lexer tests](../../compiler/rust/frontend/tests/lexer.rs) including the 2,197 three-character combinations.
- Rust `TokenKind` owns string payloads. Keep `Array<Token>` with owned `core.string.String` values as in the [passing probe](../../performance/puro-compiler/fixtures/owned-tokens.cl). Test and repair native representation failures before relying on them. A separate string pool with offsets changes ownership and allocation behavior. It needs a decision and, if selected, a separate matched Rust control.

### C3. Strict parser and modules

Port [AST](../../compiler/rust/frontend/src/ast.rs) variants and [parser](../../compiler/rust/frontend/src/parser.rs) in slices for declarations, expressions and precedence, types and generics, patterns, classes and closures, then concurrency and foreign syntax. Preserve recursive structure, variant payloads, source order and spans. Exercise the `nested` depth guard at 31, 32 and 33. For speculative parses restore the cursor, previous span and token suffix. Rust reverses token edits. The Clust port keeps the original token and tracks the number of characters consumed when splitting `>>`, `>=` or `>>=`. Test comparisons adjacent to nested generic arguments and error recovery after a failed attempt.

`syntax` uses `parse_application` on one input. The [module loader](../../compiler/rust/frontend/src/modules.rs) uses `load_application` with trusted bundled sources parsed internally. Keep the lenient historical parser out of application tests. Preserve canonical paths, buffer overlays where exercised, source numbering, import precedence, glob ambiguity, privacy, cycles and diagnostics for missing modules. Rust `BTreeMap` and `BTreeSet` order can determine visible results. Test reordered inputs, duplicate definitions and fan-in to the same module. Compare the complete resolved AST for every successful parse.

### C4. Types and provisional HIR

1. Port [semantic utilities](../../compiler/rust/semantics/src/lib.rs) and [layout](../../compiler/rust/core/src/layout.rs). Test all 12 integer kinds, 64-bit target sizes, overflow modes, invalid shifts, signed division edges, alignment, padding, enum tags and oversized objects. Preserve literal spelling until the same conversion point. Check floating constants by bits including signed zero. An unavailable 128-bit operation cannot be narrowed.
2. Follow [check_verified](../../compiler/rust/core/src/check.rs) through application validation and preparation. The outer application pass prepares closures, validates inheritance and checks construction contracts. The inner checker prepares closures again, then handles adapters, interface parameters, inheritance, defaults, bases, polymorphism, classes, lifecycle and method collection in order. Respect visibility, constructor initialization, captured owners and generated names.
3. Reproduce [the pass queue](../../compiler/rust/core/src/check/pipeline.rs), declarations, entry modes, monomorphization, recursive specializations, patterns, type inference and ownership errors. Compare signatures, entry keys, typed locals, bodies, call targets and retry reasons on both valid and invalid inputs. Use fixed contract snapshots only for isolated tests. Publish no type-check success until C5 converges.

Rust shares consuming facts via `Rc<RefCell<BTreeMap<...>>>`, mutates instantiation state through `RefCell` and keeps immutable class and write metadata in `Arc` across MIR functions. Trace which changes survive retries and which are pass-local. Preserve visibility of updates, shared identity, lifetime and deterministic iteration. Test diamond dependencies, mutually recursive calls and stale facts after a retry. Deep copies and new shared mutable owners both require evidence. A faithful implementation of the language's own ownership checker still has to pass the host checker.

### C5. Verified MIR and COLI

Use the [contract driver](../../compiler/rust/core/src/check/pipeline/contracts.rs), [inference](../../compiler/rust/core/src/mir/coli/contracts.rs) and [MIR module guide](../../compiler/rust/core/src/mir/README.md) together. The checker has a feedback loop between HIR and MIR.

1. Lower provisional HIR into basic blocks with explicit places, projections, operands, success and unwind edges. Compare edges, local IDs and source spans. Preserve call dependencies, iterative strongly connected components, reverse suspension propagation and convergence within each component. Use the existing 1,024-function chain, 600-hop result loan and 16,384-node synthetic graph at their respective boundaries.
2. Infer returned loans, storage origins and target writes in that order. Feed contracts and consuming changes back to the checker by entry key. Preserve the outer 64-pass limit and E0395 on exhaustion. Keep this limit distinct from the graph solver's budget. Test returned views, nested field aliases, intermediate writes visible on panic (E0396), indirect targets and multi-caller conflicts.
3. On convergence lower final MIR, validate class initialization, run COLI, validate lifecycle and create verified MIR. Compare move paths, liveness on both edges, exclusivity, dynamic cleanup order, partial initialization, drop borrows, weak generations and suspension. Include a conflicting last use, panic during construction, replacement and cancellation.
4. Test forged contracts, malformed indices, missing cleanup and changed suspension using [verification fixtures](../../compiler/rust/core/tests/mir_verify.rs). Structural checks precede analyses that assume valid indices. Keep verification evidence attached only to the exact immutable graph it validates. The port must never accept a serialized flag as proof.

### C6 and C7. LLVM first, then PURO

- Start with `CLUST_PURO=off`. Follow [LLVM emission](../../compiler/rust/core/src/llvm.rs), including exclusivity guards, copy-in/out and fresh verification when the ABI changes. Cover scalar and aggregate layout, foreign ABI, class dispatch, strings, arrays, drop glue, weak registry, panic locations, continuation frames, runtime symbols and linked libraries. Use the original release flags and matching runtime. Test executable, object and static library paths, including their unsupported cases.
- Port [PhysicalPlan](../../compiler/rust/core/src/puro.rs) in slices. Begin with baseline runtime requirements, demands, effects and obligations. Verify `analyze` leaves baseline emission unchanged. Then port checked ranges, reductions, byte operations, tuple and frame decisions, conditional updates, region storage, bounded search and inlining. Preserve deterministic budgets and tie breaking. Cover direct, recursive, opaque and indirect calls with both overflow modes.
- Preserve the exact domain of [translation validation](../../compiler/rust/core/src/puro/proof.rs). Recheck transformed MIR with [physical verification](../../compiler/rust/core/src/mir/verify.rs), including suspension equivalence. Corrupt a candidate, force budget exhaustion and test rejection with stale layout hints removed. A rejected optimization retaining valid native code is legitimate. Switching to Rust emission invalidates the run.
- Compare default, explicit optimize, analyze and off against the **same target mode** of the reference. Capture `CLUST_PURO_EXPLAIN=1` separately. Compare exact IR first. Preserve any diff. Allow only documented, reversible renaming of generated IDs and scratch roots after checking every use. Do not mask changes to flags, attributes, alignment, ordering, control flow, checks or metadata that locates a fault. Assemble and link with the same Clang and run independent expected-output tests. An unexplained difference blocks the gate.

### C8. Integration and bootstrap

Match [driver behavior](../../cli/src/main.rs), [project resolution](../../cli/src/project.rs) and [native tools](../../cli/src/native.rs) for file and manifest inputs, flags, paths, output protection, exit status, program arguments and diagnostics. Test `syntax`, `check`, `emit-llvm`, native `build` and `run`. Compare stdout, stderr, status, fault sites and ordered cleanup including nonzero successful program results. Use the existing HIR and MIR interpreters as additional oracles where supported. Exercise real application tests such as Todo, the database workload and multi-module cases.

The goal here is a **native self-hosting compiler**. Track bounded `eval`, the historical Rust emitter and fallback, legacy interop, LSP, runtime implementation and editor plugins separately. Avoid claiming total command parity when any is absent. Cross-check native refusals at `emit-llvm` even if the historical CLI could compile the same input via Rust. Disclose every host dependency and any I/O adapter.

| Stage | Builder | Exact input | Required output |
| --- | --- | --- | --- |
| R | Cargo and rustc | C0 plus the verified managed storage, Unicode, LLVM declaration and destructor inference fixes | Reference compiler and runtime |
| C-off and C-on | R with host PURO off or optimize | One frozen Clust port source tree | Two independent native compiler executables |
| S2 | C-on | Same tree, target optimize | Rebuilt compiler with no R invocation |
| S3 | S2 | Same tree and flags | Rebuilt compiler for fixed-point comparison |

For S2 and S3 use the same source paths, target, toolchain and environment. Record every external tool. Compare deterministic emitted IR, linked artifacts with known build metadata accounted for, and the complete corpus. Repeat with a small behavior-changing compiler edit and a fixture that exposes it to exclude replay. The port must read, check, plan and emit its own sources. A runner that invokes R for any missing phase fails bootstrap.

## C9. Performance and limits

### Separate the two optimizers

| Question | Comparison | Keep fixed |
| --- | --- | --- |
| Does PURO improve the compiler as an application? | C-on against C-off | Same port source, target mode, workload and output |
| Does it meet the Rust target? | C-on against R, also show C-off | Same compilation command, input tree, target mode, safety and output requirements |
| Does the port optimize generated programs correctly? | Each compiler with target off, analyze and optimize | Same built compiler during a mode sweep, Clang, input, runtime and program requests |
| What does bootstrap cost? | Build C-on and C-off with R, build R with Cargo separately, then time S2 and S3 | Clean and edited builds separately, cached dependencies, fixed job count and explicit commands |

A host mode is used **when building** the compiler. A target mode is selected **when running** that executable on a program. Set both explicitly in separate clean environments. Do not let `CLUST_PURO` inherited from the build choose the target unexpectedly. Keep checked arithmetic enabled in the main comparison. Record Rust host overflow settings, include a matched checked Rust build and keep the ordinary release build visible. Measure wrapping targets as a separate series.

### Measurements

- Predeclare each workload, command, size, seed, repetition count and expected result. Include the frozen inventory, port sources, held-out projects, malformed inputs and generated scale series for module fan-out, repeated generics, deep calls, large literals and recursive components. Keep standalone negative cases separate. Run valid application inputs with known outputs and faults. Do not pool all files into one score.
- At each partial gate compare only the completed phase against the corresponding Rust library routine on equal inputs. Keep transport, trace encoding and file I/O outside kernel timings for both. Consume the full result and verify it independently. Include input and output in CLI timings. Never compare a token scan with a full Rust build.
- Measure elapsed time and peak resident memory per process for `syntax`, `check` and `emit-llvm`. Measure full `build` wall time through linking separately. Identify the compiler, Clang, linker and runtime processes. Report process-tree peak only from simultaneous measurements. Never add separate peak values. Record allocations, requested bytes, peak live bytes and executable size separately where supported. Run allocation instrumentation outside the timing series.
- Reuse the scheduling and measurement approach in [study.py](../../performance/puro-study/study.py) and [paired intervals](../../performance/puro-study/summarize.py) with this experiment's revision and modes. Normalize RSS units per OS. Warm each variant, rotate balanced order, and collect at least nine timed pairs per workload. For short cases batch identical independent inputs equally. Keep raw samples, medians, spread, paired 95% intervals, tool versions, flags, hardware and output hashes. Use `CLUST_COMPILER_TIMINGS=1` and `CLUST_PURO_EXPLAIN=1` only in separate diagnostic runs. Unset both during timing.
- The strict workload target is C-on/R ≤ 1.00 for **both** time and peak RSS on every matched workload. Report an interval crossing 1.00 as inconclusive, and any observed regression explicitly. Claim demonstrated parity or better only when both upper bounds are ≤ 1.00. Also report C-on/C-off to isolate PURO. Keep the existing [1.50 build ceiling](../native-compiler-checkpoints.md#build-time-and-code-size-budget) for matched clean and edited project builds. Compiler construction, compiling an application and running the resulting application are distinct costs. Cargo versus Clust bootstrap times alone cannot establish that budget.
- Save raw measurements and a limitations report under `performance/results/<date>/puro-compiler/`. Show wrong results, unsupported cases, timeouts, missing measurements and regressions. Exclude invalid runs from speed claims. Repeat on another architecture before making cross-platform claims.

### Evidence for the four open questions

For each question record which compiler phase actually exercised the behavior, the representation chosen by PURO, a negative control and the observable result. Distinguish an operation used **inside the compiler** from one merely accepted in an input program. If absent from the compiler, use a separately labelled derived workload with matching Rust semantics. If the language cannot express it, report the gap.

The individual controls cover [strong shared ownership](../todo/strong-owners.md), [mutable links](../todo/mutable-links.md), [per-element destruction](../todo/element-destruction.md) and [cross-task lifetimes](../todo/cross-task-lifetimes.md). Track the [weak-vector IR discrepancy](../todo/weak-vector-unwind.md) separately from the [C9 performance study](../todo/compiler-performance.md).

If a regression appears, first localize it to a phase, compare the off/on IR and allocation traces, and reproduce it with renamed, restructured and unseen inputs. Record missing analysis facts and safe alternatives. Keep optimizer changes in a separate investigation. No rule may depend on the name of the compiler, fixture or benchmark.
