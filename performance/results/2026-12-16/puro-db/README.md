# PURO across object graphs, function calls and storage lifetimes

16 December 2026 · Darwin 25.6.0 on arm64 · Apple Clang 21.0.0 · rustc 1.100.0

The two-table database took **7.609 ms** with the new compiler, **16.416 ms** with the previous Git revision and **9.021 ms** with handwritten dense Rust. Current PURO reduced elapsed time by 53.6% and peak RSS by 51.6% relative to the old compiler. Compared with Rust, it used 15.7% less time and 1.9% less peak RSS. The separate input sweep also favored PURO on all five inputs.

## Native execution

The baseline is Clust at `94fe487` with PURO enabled. The current column uses the working tree with the same frontend syntax and checked release mode. Rust is a separate handwritten implementation with explicit storage choices. All values are medians. Wall time includes process startup. Peak RSS is measured for each process, then summarized across executions.

| Workload | Old ms | Current ms | Rust ms | Old MiB | Current MiB | Rust MiB | Rust / current time, paired 95% interval |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Database | 16.416 | 7.609 | 9.021 | 23.81 | 11.52 | 11.73 | 1.183 [1.152, 1.215] |
| Two windows | 7.331 | 6.384 | 8.032 | 19.53 | 9.36 | 9.58 | 1.262 [1.236, 1.270] |
| Weak edge | 8.131 | 2.203 | 2.396 | 1.34 | 1.34 | 1.52 | 1.085 [1.070, 1.098] |
| Graph walk | 11.705 | 6.759 | 7.339 | 19.47 | 7.36 | 7.56 | 1.066 [1.046, 1.083] |
| Row lookup | 15.524 | 6.306 | 7.128 | 35.45 | 9.36 | 9.55 | 1.129 [1.088, 1.178] |
| Vector growth | 2.994 | 2.816 | 3.135 | 5.75 | 3.64 | 3.86 | 1.121 [1.102, 1.160] |
| Gather | 11.307 | 11.081 | 11.655 | 11.44 | 9.33 | 9.53 | 1.039 [1.025, 1.050] |
| Manual sum | 2.827 | 2.807 | 3.073 | 1.34 | 1.34 | 1.53 | 1.087 [1.058, 1.115] |

The Rust controls use a dense schema for the database, one explicitly reused buffer for the two windows, a scoped borrow for the weak edge, a dense three-field vertex, a two-field lookup with exact capacity, an exactly sized integer vector, a preallocated scalar gather with a bit mask and a streaming sum. The [gather controls](kernels/tuned.json) include ordinary growth and remainder-based indexing. The allocation table below also shows results for the full Rust schema and actual `Rc`/`Weak` references.

## Application builds

The compiler and runtime are already built. Each sample builds the program into a fresh output executable with optimizations and overflow checks enabled. The build budget under test is 1.50 times Rust. The last column compares **execution**, using paired rounds from the table above.

| Workload | Old build ms | Current build ms | Rust build ms | Current / Rust build | Old / current run time, paired 95% interval |
| --- | ---: | ---: | ---: | ---: | ---: |
| Database | 181.53 | 159.88 | 120.88 | 1.323 | 2.141 [1.969, 2.295] |
| Two windows | 71.72 | 71.70 | 91.93 | 0.780 | 1.154 [1.145, 1.161] |
| Weak edge | 55.64 | 56.21 | 76.50 | 0.735 | 3.697 [3.616, 3.768] |
| Graph walk | 78.72 | 75.27 | 87.86 | 0.857 | 1.723 [1.145, 1.840] |
| Row lookup | 71.63 | 68.43 | 85.89 | 0.797 | 2.486 [2.410, 2.552] |
| Vector growth | 63.74 | 64.17 | 86.56 | 0.741 | 1.051 [1.008, 1.088] |
| Gather | 67.71 | 66.89 | 80.77 | 0.828 | 1.021 [1.016, 1.026] |
| Manual sum | 63.98 | 64.14 | 76.20 | 0.842 | 0.990 [0.967, 1.013] |

All eight median build ratios stayed below 1.50. The database took 159.88 ms to build, 11.9% less than old Clust and 32.3% more than Rust. On the other seven workloads current Clust built faster than Rust. Some small builds still took slightly longer than old Clust. The old and current manual sums have a paired time interval spanning 1.0, so that comparison does not establish a speedup.

Current PURO had lower median elapsed time and peak process RSS than the selected Rust control in all eight rows on this host. The median time differences range from 4.9% on gather to 20.5% on the two windows. Several RSS differences are close to 0.2 MiB. Process baseline costs can account for such small differences. The allocation probe isolates changes within Clust.

## What changed in the database

The [Clust application](../../../puro-db/database.cl) and its [Rust counterpart](../../../puro-db/database.rs) load 32,768 accounts and 300,001 invoices. A chain per account implements a secondary index. The workload revises every 97th invoice, marks a subset deleted, performs a filtered join, groups by 256 regions and sorts the results. It then executes 4,096 indexed lookups and one missing-key lookup. This is a fixed-schema, single-process in-memory database workload. It does not exercise SQL parsing, persistence, transactions, HTTP or concurrent sessions.

1. The [ownership worklist](../../../../compiler/core/src/check/consume.rs) propagates a consuming mode back through callers without rechecking all bodies for each hop. The database took seven contract passes in the old compiler and four in the new one. The new frontend also runs with PURO disabled.
2. The [interprocedural storage pass](../../../../compiler/core/src/puro/regions/network.rs) joins field demand across all owners reaching each helper. The account stride falls from 48 to 24 bytes and the invoice stride from 64 to 32. The source still constructs every logical field. Observed effects and faults must stay in order.
3. The four physical buffers simultaneously require 10,650,656 bytes. The [arena](../../../../compiler/core/src/puro/regions/arena.rs) reserves 10,650,688 bytes including 32 bytes of padding. Packing and exact counts reduce the payload. Pooling alone saves allocation requests here. In the separate windows workload, the two 8 MiB payloads have disjoint lifetimes and share one address range.
4. A [conditional scalar update](../../../../compiler/core/src/puro/conditional.rs) keeps the checked arithmetic and supplies its neutral operand when a filter rejects a row. In the original arm64 loop the price and status test branched around the addition. In the final arm64 assembly LLVM used conditional selects (`csel`) before checked addition. The proof excludes projected reads, aliases and terms with effects.

The [pre-conversion run](before-guards.json) measured 8.422 ms for PURO and 8.364 ms for dense Rust, with a paired Rust / PURO interval of 0.953 to 1.044. At input 255 the follow-up medians were 8.837 ms and 8.344 ms. These observations motivated the conditional-update pass. The earlier series used a separate executable and time window. Treat its difference from the final run as descriptive. CPU frequency, scheduling and caching can change between runs.

## Input sensitivity

The [follow-up](sweep.json) shuffles five inputs and rotates three executables for each input over 24 measured rounds per input, after warm-up. Input changes the invoice chains, filtering threshold and point queries. The input-81 series here is a separate measurement from the primary table.

| Input byte | Old ms | Current ms | Dense Rust ms | Rust / current time, paired 95% interval |
| ---: | ---: | ---: | ---: | ---: |
| 0 | 14.006 | 7.200 | 8.210 | 1.143 [1.100, 1.189] |
| 1 | 14.231 | 7.032 | 8.278 | 1.152 [1.122, 1.190] |
| 81 | 14.932 | 7.173 | 8.569 | 1.172 [1.132, 1.307] |
| 127 | 15.677 | 7.112 | 8.556 | 1.200 [1.175, 1.258] |
| 255 | 15.656 | 7.733 | 8.833 | 1.172 [1.081, 1.218] |

All five paired intervals favor current PURO in this sweep. For input 255 the final medians were 7.733 ms and 8.833 ms. The two programs produce the same four output values on every tested input. The Python oracle computes direct sums and uses a separate sorting algorithm.

## Controls and allocation traces

`off` runs the new frontend without PURO. `before` is the Git baseline. `previous` is the saved intermediate compiler from [the earlier field-path experiment](../puro-graph/timings.json). `current` is the final release build. `rust-full` keeps the full schema with exact capacity. `rust-weak` uses actual reference-counted weak edges. Application RSS includes code and runtime overhead. Requests and live bytes cover only the instrumented Clust allocation sites. Empty Rust cells mean the probe did not run on Rust.

| Workload | Mode | Run ms | Peak MiB | Build ms | Contract passes | Allocation requests | Peak live bytes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Database | off | 17.776 | 23.80 | 157.57 | 4 | 53 | 35391488 |
| Database | before | 16.416 | 23.81 | 181.53 | 7 | 53 | 35391488 |
| Database | previous | 16.113 | 23.81 | 179.76 | 7 | 53 | 35391488 |
| Database | current | 7.609 | 11.52 | 159.88 | 4 | 1 | 10650688 |
| Database | rust | 9.021 | 11.73 | 120.88 | — | — | — |
| Database | rust-full | 18.129 | 21.66 | 127.59 | — | — | — |
| Two windows | off | 7.363 | 19.53 | 72.94 | 3 | 38 | 16777216 |
| Two windows | before | 7.331 | 19.53 | 71.72 | 3 | 38 | 16777216 |
| Two windows | previous | 7.136 | 17.38 | 73.96 | 3 | 2 | 16777216 |
| Two windows | current | 6.384 | 9.36 | 71.70 | 3 | 1 | 8388608 |
| Two windows | rust | 8.032 | 9.58 | 91.93 | — | — | — |
| Weak edge | off | 7.722 | 1.34 | 59.74 | 4 | 300001 | 56 |
| Weak edge | before | 8.131 | 1.34 | 55.64 | 4 | 300001 | 56 |
| Weak edge | previous | 8.054 | 1.34 | 56.41 | 4 | 300001 | 56 |
| Weak edge | current | 2.203 | 1.34 | 56.21 | 4 | 0 | 0 |
| Weak edge | rust | 2.396 | 1.52 | 76.50 | — | — | — |
| Weak edge | rust-weak | 8.559 | 1.55 | 81.23 | — | — | — |

For the weak edge, the [identity analysis](../../../../compiler/core/src/mir/objects.rs) keeps a stable payload in the activation. The registry still validates generations and unlinks the target before running destructors. Removing 300,001 short-lived allocations reduces allocator traffic considerably. It changes peak process memory very little because the old implementation kept only one payload live at a time.

## Verification and limits

- All timed outputs matched independent reference calculations. Each of the three new programs also matched on five inputs under verified AddressSanitizer instrumentation. The probe returned to zero live bytes. Failure of the first arena request in both arena workloads produced exit 101 and retained zero bytes.
- The [guard checks](guards.json) covered every 8-bit signed and unsigned operand pair for six operations. All 786,432 combinations contributed to rolling checksums in each of four compiler and arithmetic configurations. The command suite separately covers active overflow, an unexecuted division by zero, observable effects and cleanup after a failed update.
- [Graph checks](kernels/graphs.json) exercised 36 runtime topologies. [Layout checks](kernels/validation.json) covered all 30 nonempty masks of two four-field shapes, checked and wrapping graph and gather cases, 27 suspension or cancellation configurations and 68 historical programs in both arithmetic modes. The historical corpus had the same acceptance and diagnostics on both compilers. Eight programs remained unsupported in each mode.
- The full core suite passed 273 tests during development, with one explicitly ignored legacy benchmark. After the final conditional change, 92 focused core tests and 51 command tests passed. Clippy passed for the core library with warnings denied.
- The model covers closed direct-call components, indexed graphs and local weak targets with eligible payloads. Escaping strong owners, arbitrary shared mutable storage, unsupported element cleanup and cross-task layout changes remain outside the proof. The cost model is bounded and heuristic. A single host and a finite suite cannot establish a universal Rust performance floor.

## Reproduction and uncertainty

The [database driver](../../../puro-db/README.md) records [raw timings](timings.json) for 12 application builds and 48 executions per variant. The [kernel driver](../../../puro-graph/README.md) records [eight builds and 32 executions](kernels/timings.json) per variant and 48 executions for the tuned gather series. All runs exclude a warm-up round per phase. The compiler hashes in the primary series, sweep, validation and kernel files agree. The baseline is rebuildable from Git history. The optional intermediate checkpoint requires its saved binary.

The interval uses order statistics of within-round time ratios from [the paired estimator](../../../puro-study/summarize.py). A value above one favors current PURO. A ratio of separate medians can differ from the median paired ratio. The intervals describe each individual comparison and do not correct for multiple comparisons, time correlation or differences across machines.

```sh
python3 -B performance/puro-db/measure_db.py --report performance/results/2026-12-16/puro-db/timings.json
python3 -B performance/puro-db/sweep.py --report performance/results/2026-12-16/puro-db/sweep.json
python3 -B performance/puro-graph/report.py performance/results/2026-12-16/puro-db/kernels
```
