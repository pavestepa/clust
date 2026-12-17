# C9 compiler measurements on macOS ARM64

17 December 2026 · first measurement series · [experiment](../../../puro-compiler/README.md) · [protocol](../../../../docs/research/compiler-in-clust.md#c9-performance-and-limits)

The port misses the strict workload target. Of 101 successful LLVM emissions in the fixed corpus, 85 passed both the time and memory limits. Ten showed a regression and six were inconclusive. The four time regressions are all Todo inputs. All four also have higher peak RSS. Six other inputs have a memory regression despite a lower median time.

Building the port with PURO has a much smaller effect than changing the compiler implementation. For elapsed time on these 101 emissions, the paired C-on/C-off interval included 1 on 88 inputs, favored C-on on eight and favored C-off on five. These are individual tests without adjustment for multiple comparisons. The [C7 comparison](../../../puro-compiler/checkpoints/c7/self.json) found one change in the IR of the compiler itself, an inline attribute on the lexer's `starts` helper. No general speedup from PURO is established here.

## Which compiler ran

| Label | Compiler source | Host arithmetic | Host PURO | Executable bytes |
| --- | --- | --- | --- | ---: |
| R | [Matched Rust control](../../../puro-compiler/checkpoints/c5/verification-host.json) | Ordinary release | N/A | 6,392,736 |
| R-checked | Same Rust sources | Checked release | N/A | 6,433,024 |
| C-on | [C8 port](../../../puro-compiler/checkpoints/c8/build.json) | Checked release | Optimize | 4,405,512 |
| C-off | Same Clust sources | Checked release | Off | 4,405,528 |

The frozen C0 base is `1fcb467c05262b6a9539cca29259ff76305bf66c`. R includes the verified host fixes. C-on is byte-identical to S2 and S3. All four process the same Clust applications. The ordinary and checked Rust **application** builds are separate controls below. The [machine and binaries](focus/plan.json) record macOS 26.6.2 ARM64, T6030, 12 logical CPUs, Apple Clang 21.0.0, rustc 1.100.0 and hashes of the runtime and all four executables. CPU frequency, host load, thermal state and per-core placement were uncontrolled.

## Full compiler as input

All four drivers compiled the complete `driver.cl` module graph to LLVM in a [single warm-up each](self/emit-llvm/warmup.json). The [plan](self/emit-llvm/plan.json) pins the C8 source tree, including the C adapter used to link the drivers. The compiler received an empty tool search path. All four outputs had the expected SHA-256 `0532b499771dd0f56116dafbed8d4bf1d4278400aad445e9c20f2a71cf161935` for the 195,556,369-byte C8 module, with successful exit and empty stderr. These single observations do not support intervals or a speed claim.

| Driver | Seconds | Peak MiB |
| --- | ---: | ---: |
| R | 153.527 | 2,487.9 |
| R-checked | 157.096 | 2,580.3 |
| C-on | 23.261 | 2,305.6 |
| C-off | 23.511 | 2,315.2 |

This command includes parsing, analysis, planning and IR output. The timer stops before assembly and linking. The [bootstrap receipt](../../../puro-compiler/checkpoints/c8/build.json) establishes correctness across generations. Repeated full-tree timings and clean and edited compiler construction costs remain open.

## Corpus results

The [command table](commands.csv) contains all 417 series including controls. A pass requires the upper bounds of both paired C-on/R intervals to be at most 1. A regression means at least one lower bound exceeds 1. The remaining cases are inconclusive. Lower ratios are better.

| Command | Accepted | Expected refusals | Pass | Regression | Inconclusive | Pass / regression / inconclusive vs R-checked |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| `syntax` | 109 | 0 | 72 | 11 | 26 | 58 / 16 / 35 |
| `check` | 105 | 4 | 101 | 4 | 0 | 101 / 4 / 0 |
| `emit-llvm` | 101 | 8 | 85 | 10 | 6 | 87 / 11 / 3 |

The 107 frozen inputs plus the two assembled Todo programs account for 327 series. Six more exercise port sources, nine vary target settings and 75 cover generated inputs. All 36,576 timed CLI invocations and 1,668 warm-ups returned the expected status and matched both output streams. Expected errors have their own status column and are excluded from the counts of performance outcomes. No timed CLI series was discarded. Each command includes the earlier stages it needs. Do not add the three timings.

### Selected checked `emit-llvm` results

Medians are in milliseconds. Peak RSS is in MiB per process. Intervals use paired samples, so their centers can differ from ratios of the displayed medians.

| Input | R | R-checked | C-on | C-off | Time C-on/R interval | RSS R → C-on | Time C-on/C-off interval |
| --- | ---: | ---: | ---: | ---: | --- | --- | --- |
| Lexer and cursor test | 236.12 | 236.51 | 150.35 | 149.39 | 0.628–0.641 | 58.66 → 52.48 | 0.991–1.002 |
| Graph | 28.76 | 28.68 | 19.76 | 20.04 | 0.679–0.694 | 13.07 → 12.25 | 0.973–0.998 |
| Database | 65.72 | 66.11 | 50.89 | 51.66 | 0.755–0.777 | 21.08 → 22.84 | 0.960–1.0001 |
| LogQuery | 54.80 | 54.82 | 38.95 | 38.98 | 0.700–0.712 | 20.64 → 21.04 | 0.991–1.004 |
| Async resources | 25.04 | 24.91 | 16.89 | 17.00 | 0.674–0.681 | 12.27 → 11.46 | 0.980–1.008 |
| Todo HTTP | 45.99 | 45.99 | 63.80 | 63.82 | 1.372–1.400 | 21.05 → 24.23 | 0.994–1.004 |
| Todo PostgreSQL | 57.17 | 57.11 | 102.09 | 102.03 | 1.765–1.802 | 24.23 → 29.12 | 0.999–1.010 |

The cursor test builds a compiler subsystem. `syntax` also has separate entries for lexer, bodies and driver. Those entry-point checks include the mixed-language scan and do not compile the whole compiler. The [previous lexer experiment](../../2026-12-16/puro-compiler/README.md) measures a different boundary.

### Regression controls

Todo PostgreSQL already takes 90.09 ms versus 53.93 ms at `check`, before target planning. Its checked emission has a paired median ratio of 1.784. After renaming two functions the ratio is 1.76, and after also reversing the final branch it is 1.79. A separate eight-level nested conditional takes 3.34 versus 3.57 ms. The two other time regressions are `performance/todo/async_pg/codec.cl` and `performance/todo/clust/main.cl`. Besides Database and LogQuery, the memory-only regressions are `distance.cl` and the three `accounts_*.cl` variants.

The [scale series](scale/plan.json) includes fan-out to 64 modules, 64 generic specializations, a 256-function chain, a 64-function recursive component, a 4,096-element literal and an unseen invoice project. At 64 specializations C-on takes 30.08 versus 35.55 ms but peaks at 25.77 versus 17.63 MiB. The 4,096-element literal takes 10.92 versus 16.04 ms and peaks at 10.95 versus 19.86 MiB. The three dedicated negative inputs exercise parsing, type checking and overlapping exclusive loans. [All 22 valid generated programs](scale/execution.json) produced the expected answers, including both modified Todo routers. The deterministic C client checked HTTP 200, 201, 404 and 400 with a simulated PostgreSQL peer.

## Target PURO and overflow settings

These are C-on medians for `emit-llvm` in milliseconds. Each column is a separate series. The main and sweep sets were collected separately, so differences between columns are descriptive.

| Input | Off, checked | Analyze, checked | Optimize, checked | Optimize, wrapping |
| --- | ---: | ---: | ---: | ---: |
| Graph | 18.16 | 18.42 | 19.76 | 20.41 |
| Database | 46.53 | 47.49 | 50.89 | 50.32 |
| Todo HTTP | 62.53 | 64.20 | 63.80 | 63.99 |

[All 12 output checks](sweep/execution.json) passed after native compilation of the matching C-on IR. These use the fixed input byte `Q` for Graph and Database and the deterministic HTTP client for Todo.

## Project builds through linking

The [build results](builds.csv) measure `build Clust.toml --release --overflow-checks=on`, including the compiler, Clang and system linker. No program execution is included in build time. The projects are synchronous. Each edit starts with the unmodified sources and warmed executable restored. Invoice changes a discount from five to nine. Database increments the printed digest by one on the same input byte `Q`. Both drivers rebuild the application. The clean case removes the product and retains system caches.

| Project | R ms | R-checked ms | C-on ms | C-off ms | C-on with target off ms | C-on/R time interval |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Invoice clean | 63.99 | 62.35 | 60.97 | 60.88 | 61.55 | 0.903–1.038 |
| Invoice edit | 49.46 | 47.83 | 49.30 | 48.24 | 48.30 | 0.930–1.071 |
| Database clean | 166.40 | 169.42 | 158.95 | 155.22 | 147.79 | 0.898–0.985 |
| Database edit | 164.18 | 165.10 | 151.10 | 149.44 | 150.04 | 0.904–0.941 |

The initial Invoice attempt stopped on a linked executable hash mismatch. Two inspected Mach-O binaries differed in their UUID and signature region, which includes a process-specific temporary output name. The replacement series verified the emitted IR at warm-up, executed every build outside the timer, checked its status and both output streams, and kept individual hashes and sizes. The table excludes the aborted attempt. The `run_*` fields in the CSV measure fresh processes for each distinct warm executable, separately from building it. Identical artifacts share one series. Build `wait4` values are retained for inspection. No simultaneous process-tree RSS was measured.

### Application build budget

The [independent budget series](ceiling.csv) compares the C-on driver with target optimization enabled or disabled against equivalent application sources compiled directly by `rustc`. The [plan](ceiling/plan.json) includes a checked Rust variant. Rust uses the standard optimized toolchain, one codegen unit, the system linker and no incremental compilation cache. The Clust builds retain overflow checks. Both tools rebuild after restoring the same clean sources and product. Every resulting executable is checked against the same answer outside its timer. The [Rust database control](../../../puro-db/database.rs) uses its dense queried fields. Invoice has the same two modules, arithmetic and discount change in both languages.

| Project | Clust ms | Target off ms | Rust ms | Rust checked ms | Clust / faster reference |
| --- | ---: | ---: | ---: | ---: | ---: |
| Invoice clean | 61.44 | 61.50 | 83.14 | 82.51 | 0.999 |
| Invoice edit | 47.85 | 46.91 | 66.47 | 68.46 | 1.020 |
| Database clean | 154.92 | 151.13 | 118.43 | 123.44 | 1.308 |
| Database edit | 146.98 | 143.90 | 113.24 | 114.45 | 1.298 |

All four cases passed the 1.50 budget against the faster of target-off Clust and ordinary Rust. Database builds were slower than Rust in both cases. This budget applies to these two application projects only. No Cargo dependency downloads or compiler construction are included.

## Diagnostic evidence

The [phase observations](diagnostics.json) come from a separate Clust build with monotonic clock markers and unmodified semantic passes. Each diagnostic emission matched R's output. R ran with `CLUST_COMPILER_TIMINGS=1`. A separate C-on invocation with `CLUST_PURO_EXPLAIN=1` supplied the explanation hash and line count. The following values are medians of the last three of four instrumented Clust executions, in milliseconds. Phase boundaries differ across implementations, so the numbers describe activity within the port.

| Input | Body feedback and suspension exports | Result origins and storage checks | Planning and IR emission |
| --- | ---: | ---: | ---: |
| Todo PostgreSQL | 49.91 | 20.10 | 11.61 |
| Renamed router | 50.49 | 20.55 | 11.54 |
| Reordered router | 49.84 | 20.57 | 11.66 |
| Todo HTTP | 28.65 | 10.53 | 8.30 |
| Database | 17.02 | 2.31 | 13.47 |
| Graph | 5.51 | 0.26 | 3.19 |
| Lexer and cursor test | 52.63 | 13.81 | 31.31 |

The [feedback pass](../../../../compiler/src/check/bodies.cl) rebuilds functions when representation requirements change. Its `learn_views` step also runs [result inference](../../../../compiler/src/coli/returns.cl). The [final validation](../../../../compiler/src/coli/validation.cl) infers result origins on the verified path again. The diagnostic markers do not count repeated visits per function or prove that any result is reusable. The next investigation should record changed functions, caller dependencies and graph revisions. Reuse requires equality of the relevant graph, contracts, dependencies and type information, with full validation on a miss. No optimizer rule changed in this series.

### Allocation probes

[Allocation measurements](allocations.json) use separate instrumented executables. The [Rust probe](../../../puro-compiler/oracle/allocations.rs) counts successful global allocator requests through the return from `main` in a scratch CLI build. The [Clust probe](../../../logquery/probe.c) sees explicit `realloc` and `free` in compiler IR, excluding C adapter and libc internals. Coverage differs. Each successful resize counts at its new size. Totals include repeated requests over the life of a process. Peak live payload excludes allocator overhead and does not measure RSS.

| Operation | R requests | R total / peak MiB | C-on requests | C-on total / peak MiB |
| --- | ---: | --- | ---: | --- |
| Todo PostgreSQL check | 887,656 | 153.82 / 13.12 | 1,070,254 | 720.64 / 11.73 |
| Todo PostgreSQL emit | 954,755 | 162.62 / 13.12 | 1,242,318 | 750.32 / 13.73 |
| Todo HTTP emit | 740,668 | 121.02 / 10.97 | 804,419 | 400.32 / 10.66 |
| 64 specializations emit | 683,984 | 97.92 / 7.75 | 332,517 | 120.82 / 12.97 |
| Database emit | 1,216,746 | 167.29 / 10.70 | 816,734 | 166.52 / 11.99 |
| Lexer and cursor test emit | 3,100,511 | 649.22 / 39.64 | 2,068,258 | 674.14 / 32.56 |

Todo PostgreSQL requested 720.64 MiB in `check`, 720.64 MiB after renaming and 720.97 MiB after reordering. The volume warrants investigating temporary storage during repeated origin analysis. The probes do not assign those bytes to a particular pass. Rust retained 1,700 measured bytes at the end of `main`, before standard runtime teardown. This alone cannot establish a leak.

The two Clust drivers matched on every recorded counter and output hash for all 36 commands. Both probes ended with zero live tracked bytes. This observation covers the instrumented requests only.

## Ownership and lifetime limits

These are derived programs, separate from the timed corpus. The port uses indexed graphs and synchronously processes source buffers. That workload alone cannot demonstrate general shared ownership or task lifetime behavior. The [control sources](ownership/plan.json), [Rust reference](../../../puro-compiler/oracle/ownership.rs) and [observations](ownership/observations.json) retain the negative controls, both target modes and PURO decisions.

| Question | Phase and representation | Observation and limit |
| --- | --- | --- |
| Strong owners | The frontend rejected a class payload in `shared Item` with E0200 before planning. | Rust `Rc` and `Weak` produced `770` for second-owner access, last destruction and invalidation. The Clust form cannot express the same test. A single weak owner survived vector growth and expired on replacement, producing `102`. |
| Mutable links | A helper updates an owned array of successor indices through the whole mutable array on both sides of a branch and loop. | Reading through another index returned 2. Passing an indexed temporary directly failed with E0317. Two exclusive loans to the same owner failed with E0381. The test establishes indexed updates only. |
| Per-element destruction | Native vector cleanup retained full resource values through growth, replacement and exit. | Rust and Clust produced `209991834567` on return and panic, including the marker `99`. Partial construction produced `3127`. The observed drop sequence accounts for every constructed resource. No independent application heap leak counter was used. |
| Cross-task lifetimes | The task tests use the first 32 bytes of the compiler driver. PURO reported owned storage and a shared child slot of at most 32 bytes. | Passing the parent's buffer to the child failed with E0950. With separate buffers, joining produced `1273` and cancelling produced `173`. Both schedules (zero and eight extra yields) matched the Rust event oracle over 12 executions per target mode. These cover cleanup ordering and separate buffers. They leave shared parent-buffer reuse unverified. |

### Additional IR mismatch

Both weak-vector tests outside the 109-input inventory produced different LLVM IR in R and the port, with target planning both off and on. R emitted a wrapper to record a destructor fault and handle a second fault. The port called the weak drop helper directly. The observations include complete diffs and both executable results. Replacement matched the Rust oracle, including `12` and exit 101 on a destructor panic. In a separate [double-panic probe](ownership/double-panic.json), both compilers reached the abort edge in both modes. The probe redirected LLVM `abort` calls to an observer that exits with status 86. This is a control-flow check only. The IR mismatch remains open and these cases contribute no performance claims.

## Measurement and reproduction

[Command plans and samples](focus/) are split into [selected inputs](focus/samples.jsonl), [remaining inventory](inventory/samples.jsonl), [target variants](sweep/samples.jsonl) and [generated inputs](scale/samples.jsonl). Each folder contains a `plan.json` with inputs, sizes, expected statuses, toolchain and hashes. The deterministic inputs have no random draws. Project plans include the request bytes and expected stdout. The main target is `CLUST_PURO=optimize --release --overflow-checks=on`. The runner strips inherited `CLUST_*` variables and selects one prebuilt runtime. No timing or explanation variables are present while timing.

- Each series warms every driver once, then rotates a balanced order for 12 paired rounds. Short commands use two independent invocations per driver per round. Each batch contributes the mean of per-process observations, including the mean of their separate RSS peaks. There is no sum of peaks.
- Wall time starts immediately before process launch and ends at `wait4`. Source access and output to a temporary file are included. Hashing and checking the output are outside the timed interval. Raw vectors store wall nanoseconds, peak RSS bytes, user nanoseconds and system nanoseconds. Darwin reports bytes. The harness converts Linux KiB to bytes.
- `commands.csv` and `builds.csv` report medians, inclusive quartiles, median paired ratios and distribution-free intervals. For 12 pairs the third and tenth ordered ratios cover at least 95% under independent sampling of the median (96.14% nominal). The CI columns use `_lo` and `_hi`. A `slower` label in an RSS column denotes higher memory. Tests on small programs include process startup and filesystem noise.
- For frozen LLVM outputs the reference is the [C7 matrix](../../../puro-compiler/checkpoints/c7/inventory.json). For other commands the expected status is fixed in advance and the first R output supplies the stream hashes. Program execution checks use separately derived answers. The timed commands compare complete CLI operations. There are no new in-process phase speed claims.
- The [project samples](projects/) use six balanced positions and retain raw application measurements separately. The executable size fields summarize the timed artifacts. `host_ceiling` in `builds.csv` compares compiler implementations on the same Clust source. Only the separate application series uses a Rust-language build as the budget reference.

Recompute the CSVs and check the recorded run from the repository root with Python 3.9 or later and assertions enabled.

```sh
lab=performance/puro-compiler
python3 -B "$lab/c9_summary.py" &&
python3 -B "$lab/c9_verify.py"
```

For new measurements, follow [C7 and C8 reproduction](../../../puro-compiler/README.md#c7-and-c8-reproduction) first and keep its `work` directory. The host, runtime, sources and bootstrap artifacts must pass the C8 checks. Use an empty results directory to keep the archived series intact. The timed runners share one local lock. The checked build uses cached Cargo dependencies and four jobs.

```sh
lab=performance/puro-compiler
export PURO_BOOTSTRAP_DIR="$work"
export PURO_RESULTS_DIR="$(mktemp -d "$PWD/target/puro-compiler/results.XXXXXXXX")"
python3 -B "$lab/c9_measure.py" checked focus sweep inventory &&
python3 -B "$lab/c9_cases.py" &&
python3 -B "$lab/c9_projects.py" &&
python3 -B "$lab/c9_self.py" emit-llvm --rounds 0 &&
python3 -B "$lab/c9_diagnostics.py" &&
python3 -B "$lab/c9_allocations.py" &&
python3 -B "$lab/c9_execute.py" &&
python3 -B "$lab/c9_ceiling.py" &&
python3 -B "$lab/c9_ownership.py" &&
python3 -B "$lab/c9_nested.py" &&
python3 -B "$lab/c9_summary.py" &&
python3 -B "$lab/c9_verify.py"
```

The longer `c9_self.py emit-llvm` and `c9_self.py check` runs each schedule 12 paired rounds. They store a receipt after each driver and reject changes to the declared plan on resume. The first series used `--rounds 0` for emission only. No timing here establishes performance on a different architecture.
