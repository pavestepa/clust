# PURO across helper calls, nested data and concurrent requests

16 December 2026 · macOS 26.6.2 arm64 · Apple Clang 21.0.0 · rustc 1.100.0 · baseline `054240b`

[Research and safety arguments](../../../../docs/puro-generalization.md) · [Reproduction and methodology](../../../puro-study/README.md) · [Isolated patch](../../../puro-study/prototype.patch)

**Result.** An isolated prototype eliminates an intermediate array through two simple calls, stores two of eight integer fields for indexed access and releases a packet after the second of two copies. All three reduce peak process memory on the targeted inputs. The strongest application result is resilience to a LogQuery refactoring. The unchanged programs in the existing corpus produce the same IR or diagnostic. General Rust parity remains open.

The seven raw reports contain 636 timed application builds, 1,816 timed executions and 144 additional timed LLVM emission commands. Warm-ups, correctness and instrumentation runs are separate. Times are wall-clock medians in milliseconds. RSS is the median of process high-water marks in MiB. Vector counters measure requested capacity in a separate run. This single-host experiment does not cover edited builds, live TCP, PostgreSQL, parallel workers or sustained production load.

## What changed automatically

In each row, stock PURO and the prototype compile the same Clust source with overflow checking. The last column gives the median of per-round stock time divided by prototype time and a nominal 95% sign interval. Ratios above one favor the prototype. The ratio of separate medians can differ.

| Case | Stock ms | Prototype ms | Stock RSS | Prototype RSS | Peak vector bytes, stock → prototype | Paired factor |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Sum through two helpers | 5.902 | 3.598 | 35.45 | 1.34 | 33,554,432 → 0 | 1.636 [1.604, 1.674] |
| Two fields, indexed together | 12.303 | 5.622 | 35.45 | 11.45 | 33,554,432 → 8,388,608 | 2.198 [2.176, 2.224] |
| Two fields, nested records | 13.016 | 5.788 | 35.45 | 11.45 | 33,554,432 → 8,388,608 | 2.237 [2.219, 2.330] |
| Two fields, separate passes | 16.165 | 7.717 | 35.45 | 11.44 | 33,554,432 → 8,388,608 | 2.111 [2.058, 2.136] |
| 16 suspended requests | 3.650 | 3.021 | 17.86 | 2.80 | 16,778,752 → 1,050,112 | 1.228 [1.174, 1.254] |

The sum produces 1,048,576 four-word rows. Every lookup variant produces 524,288 eight-word rows and uses 2,097,152 pseudorandom indices per pass. The nested form reads paths `[1, 0]` and `[2, 1, 1]`. The prototype stores selected leaves together, reducing the stride from 64 to 16 bytes. Two explicitly separate Clust arrays took 5.930 ms for joint reads and 8.019 ms for separate reads, both at 16.94 MiB RSS with the same 8 MiB peak vector capacity. The traces revisit both fields in the same order. This does not settle the choice for scans with unequal field frequencies.

### What stayed live across a suspension

Each child builds a 1 MiB source, copies 32 and 64 bytes, publishes readiness and waits for the parent. The following counters are bytes held by Clust vectors. Every test ended at zero, including cancellation after all children reached the gate.

| Children | Stock at gate | Prototype at gate | Prototype peak | Both at gate with a later source read |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 1,048,672 | 96 | 1,048,672 | 1,048,672 |
| 8 | 8,389,376 | 768 | 1,049,344 | 8,389,376 |
| 32 | 33,557,504 | 3,072 | 1,051,648 | 33,557,504 |

Only the lifetime of the source changes. The 16-task case still makes 160 vector storage requests in each mode. Releasing a source reduces the overlap of live allocations. The single-task peak is unchanged. The late-read control preserves all original sources. A single execution owner drives these overlapping tasks. This does not test concurrent mutation from multiple threads.

## Comparison with Rust

| Case | Implementation | Run ms | RSS MiB | Build ms |
| --- | --- | ---: | ---: | ---: |
| Sum | Rust, complete rows | 6.761 | 35.66 | 84.01 |
| Sum | Rust, manual single pass | 3.191 | 1.53 | 75.92 |
| Sum | Clust, prototype | 3.598 | 1.34 | 65.76 |
| Lookup | Rust, complete rows | 17.171 | 35.66 | 85.81 |
| Lookup | Rust, compact pairs | 11.061 | 11.66 | 83.50 |
| Lookup | Rust, pairs with exact capacity and mask | 5.928 | 9.56 | 85.54 |
| Lookup | Clust, prototype | 5.622 | 11.45 | 67.22 |

The prototype takes **12.8% longer** than the manually fused Rust sum. In lookup it takes **5.2% less time** and uses **19.8% more RSS** than tuned Rust. Both comparisons fail the goal of matching or beating hand-tuned Rust on both dimensions. The paired Rust-to-prototype time intervals are [0.825, 0.902] for the manual sum and [1.035, 1.075] for tuned lookup. No matched Rust programs were timed for the nested, separate-pass or concurrent cases.

### Repeat with a different execution order

After the other experiments, a second full series rebuilt both compilers and all five cases. It used the same sample counts and a different order seed. The compiler hashes, source hashes, expected output and storage counters matched in all 22 variants. The table shows the second series separately. Each pair lists the reference first and the prototype second. The first series supplies the remaining sections unless specified.

| Case and reference | Run ms | RSS MiB | Paired factor | Build ms |
| --- | ---: | ---: | --- | ---: |
| Sum, stock | 6.027 / 3.879 | 35.45 / 1.33 | 1.640 [1.616, 1.673] | 68.18 / 67.32 |
| Lookup, stock | 14.005 / 6.092 | 35.45 / 11.45 | 2.268 [2.236, 2.346] | 70.87 / 69.46 |
| Nested, stock | 13.793 / 6.167 | 35.45 / 11.45 | 2.259 [2.205, 2.305] | 72.29 / 69.55 |
| Separate passes, stock | 17.623 / 8.301 | 35.45 / 11.45 | 2.127 [2.083, 2.212] | 76.79 / 75.63 |
| Tasks, stock | 4.045 / 3.339 | 17.86 / 2.80 | 1.239 [1.158, 1.289] | 388.29 / 391.99 |
| Sum, manually fused Rust | 3.527 / 3.879 | 1.53 / 1.33 | 0.916 [0.881, 0.935] | 77.86 / 67.32 |
| Lookup, tuned Rust | 6.554 / 6.092 | 9.56 / 11.45 | 1.073 [1.041, 1.112] | 86.95 / 69.46 |
| Separate passes, split arrays | 8.736 / 8.301 | 16.94 / 11.45 | 1.046 [1.027, 1.072] | 76.23 / 75.63 |

All five paired intervals still favor the prototype over stock. By separate medians the prototype took 10.0% longer than the manually fused Rust sum. Tuned lookup again used less RSS in Rust while the prototype took 7.0% less time. These two Rust comparisons hold in both full series. An intervening two-execution smoke check briefly reversed the sum ranking, which prompted this repeat. Smoke measurements are excluded from the tables and counts.

## Application test with LogQuery

The [existing application](../../../logquery/README.md) parses 400,000 generated records. The only source edit extracts a forwarding function around each of the two batch reductions. All five programs produced the 28 expected counters on this corpus and matched the independent reference on 14 extra inputs. Each variant has 10 timed builds and 30 executions.

| Version | Build ms | Run ms | RSS MiB | Vector requests | Cumulative bytes requested | Peak vector bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Direct, stock | 168.36 | 18.944 | 1.59 | 11 | 262,876 | 262,528 |
| Direct, prototype | 169.46 | 19.058 | 1.61 | 11 | 262,876 | 262,528 |
| Extracted helpers, stock | 175.23 | 19.209 | 1.78 | 1,251 | 4,322,140 | 278,912 |
| Extracted helpers, prototype | 174.12 | 18.938 | 1.59 | 11 | 262,876 | 262,528 |
| Rust, handwritten single pass | 118.60 | 21.825 | 1.80 | — | — | — |

The prototype recovers the original storage behavior. The paired stock-to-prototype execution factor for the extracted helpers is 1.009 [1.000, 1.027]. Avoid projecting a large speedup from the change in request count. A storage request includes growth via `realloc`, which can succeed in place. The direct application already has both reductions.

## Forced storage and indexing experiments

### Fixed output count

These variants explicitly construct compact pairs. The compiler did not select reservation or masking. Each cell reports median execution ms and RSS MiB over 32 runs per variant. Masking is equivalent here because the length is exactly a nonzero power of two.

| Language | Grow, modulo | Grow, mask | Reserve, modulo | Reserve, mask |
| --- | ---: | ---: | ---: | ---: |
| Clust | 5.910 / 11.45 | 6.007 / 11.44 | 5.724 / 9.34 | 5.748 / 9.36 |
| Rust | 11.913 / 11.66 | 6.492 / 11.66 | 11.721 / 9.56 | 6.299 / 9.55 |

Explicit reservation reduced Clust vector storage requests from 18 to 1. All four Clust variants reached 8 MiB of peak requested capacity. In this experiment masking made the largest time difference in Rust. Exact reservation reduced RSS in both languages. These are separate runs with their own ordering, so compare policies within this table.

### Unknown output count

The same Clust executable for each policy receives four thresholds over 524,288 input elements. Each cell gives **peak vector capacity in MiB / elapsed ms / RSS MiB** over 24 timed runs per variant. Recounting executes a pure local predicate twice to learn the exact output length. The other policies evaluate it once.

| Selected rows | Geometric growth | Reserve upper bound | Recount, reserve exactly |
| ---: | ---: | ---: | ---: |
| 0 | 0 / 2.975 / 1.34 | 8 / 2.959 / 1.34 | 0 / 3.387 / 1.33 |
| 4,096 | 0.0625 / 2.503 / 1.48 | 8 / 2.524 / 1.41 | 0.0625 / 2.984 / 1.39 |
| 327,680 | 8 / 3.003 / 8.45 | 8 / 2.880 / 6.34 | 5 / 3.287 / 6.34 |
| 524,288 | 8 / 4.157 / 11.45 | 8 / 4.162 / 9.34 | 8 / 4.509 / 9.34 |

With 4,096 outputs the upper bound requests 128 times the capacity of geometric growth, yet little of that reservation becomes resident. With 327,680 outputs the recount saves 3 MiB of capacity relative to growth and takes 9.5% more time by separate medians. Recounting is slower than growth at every tested threshold. Prefer a cheaply proven exact count, keep growth when only a loose upper bound is available and require additional evidence for replaying a predicate.

## Cost to compile

Each row measures a fresh executable with prebuilt dependencies. Counts are per variant. The last column compares the prototype against stock using separate medians. Build RSS in the raw data is for the measured process. External tool processes can contribute additional memory.

| Case | Builds / runs | PURO off ms | Stock ms | Prototype ms | Change |
| --- | ---: | ---: | ---: | ---: | ---: |
| Sum | 15 / 25 | 66.62 | 66.94 | 65.76 | −1.76% |
| Lookup | 14 / 28 | 68.89 | 70.19 | 67.22 | −4.23% |
| Nested | 12 / 24 | 70.73 | 71.10 | 70.71 | −0.54% |
| Separate passes | 12 / 24 | 70.29 | 69.29 | 68.17 | −1.62% |
| Tasks | 12 / 24 | 382.57 | 379.12 | 385.98 | +1.81% |

The prototype stays within 1.50× the off build median for these five cases and within 1.50× ordinary Rust for sum and lookup. Executable sizes were unchanged except a 128-byte reduction for sum. The helper version of LogQuery took 1.468× the Rust build time, with a paired build ratio of 1.485 [1.421, 1.509]. Its disabled build was not timed. These are partial checks of the [project budget](../../../../docs/native-compiler-checkpoints.md#build-time-and-code-size-budget). The full gate includes equivalent edits, both baselines where available and repeated measurements on pinned machines.

### Call graph size and the pre-optimization limit

Each cell gives median wall time for `emit-llvm` and median internal PURO time in ms over 12 invocations. These runs exclude Clang and linking. Scalar functions each add one to a running value. A forwarding chain calls an existing array sum through the indicated number of wrappers. The programs were compiled from IR and their outputs verified separately.

| Program | Stock total / PURO | Prototype total / PURO |
| --- | ---: | ---: |
| 16 independent scalar functions | 4.640 / 0.020 | 4.634 / 0.024 |
| 128 independent scalar functions | 21.395 / 0.104 | 21.526 / 0.106 |
| 512 independent scalar functions | 188.960 / 0.396 | 187.410 / 0.419 |
| 16 forwarders | 21.611 / 0.075 | 23.512 / 2.051 |
| 128 forwarders | 30.940 / 0.137 | 33.628 / 3.787 |
| 256 forwarders | 41.825 / 0.208 | 46.130 / 5.837 |

The 256-helper case costs 10.3% more time to emit IR. The phase includes planning and applying a successful transformation. It does not isolate the cost of the new worklist. Scalar cases emitted identical IR. The large scalar case spends less than 0.5 ms in PURO in both builds.

At 512 **nonrecursive** wrappers the off, stock and prototype compilers all report `E0395` before producing IR. In a separate disposable build, changing only the [result-origin propagation limit](../../../../compiler/core/src/mir/returns/view_inference.rs) from 512 to 1,024 made off and prototype executions return 523,776. Only the optimized control streamed the reduction. That limit change is outside the archived patch. The evidence supports dependency ordering before trying larger limits or increasing optimization budgets.

## Correctness evidence and gaps

- Fifteen reduction cases cover zero through 128 wrappers, checked and wrapping arithmetic, different results, effects, branches, cleanup and producer faults. Twenty-four projection cases include all nonempty subsets of four fields, repeated reads, writes, mixed widths and failed operations. Nine intentional runtime failures match exit status, output and diagnostics across all three modes.
- Six additional structure cases cover nested writes, repeated field numbers in different branches, depths three through five, a plain class and an unchanged backend rejection for a class with a destructor. Eighteen executions included verified AddressSanitizer instrumentation. Depth five and the plain class use the original layout.
- Twenty-seven task checks combine three counts, three control flows and three compiler modes. The checks include a required late read and cancellation at the gate. There is no proof here for outstanding I/O, arbitrary task interleavings or shared mutable graphs.
- Among 68 existing entry points with each overflow policy, 60 generated byte-identical LLVM modules and eight retained the same diagnostics. This includes the Todo source in the corpus. No new Todo throughput result is claimed.
- The patched snapshot passed 15 PURO core tests and 27 matching CLI tests. Core library Clippy passed with warnings denied. The full workspace test suite and cross-platform validation remain outside this study.

## Raw data

[measurements.json](measurements.json) · [repeat.json](repeat.json) · [application.json](application.json) · [strategy.json](strategy.json) · [capacity.json](capacity.json) · [scale.json](scale.json) · [checks.json](checks.json)
