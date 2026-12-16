# PURO field paths, graphs and storage

16 December 2026. macOS arm64, Darwin 25.6.0, Apple Clang 21.0.0, rustc 1.100.0. The comparison uses the [same source](../../../puro-graph/README.md) for both Clust versions, the preceding release at `94fe487` and the working compiler with the field analysis and storage changes. SHA-256 hashes identify the binaries, workload sources and shared runtime in [timings.json](timings.json).

The biggest change was the eight-field lookup. It took 6.378 ms instead of 15.405 ms and its peak RSS fell from 35.45 to 9.34 MiB. The graph walk used 24 bytes per vertex instead of 64, kept checked indexing and completed in 7.520 ms. Handwritten three-field Rust took 8.026 ms. The streaming sum stayed allocation-free in both Clust versions.

## Strongest tested controls

The gather row uses the separate 48-round series with explicit masking and exact capacity. All other rows use the primary series. The contract is identical within each row. Comparisons across different rows have different workloads.

| Workload | Previous ms | PURO ms | Rust ms | Previous MiB | PURO MiB | Rust MiB | Rust / PURO time, paired 95% interval |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Graph | 8.976 | 7.520 | 8.026 | 19.47 | 7.38 | 7.56 | 1.075 [1.051, 1.089] |
| Lookup | 15.405 | 6.378 | 7.166 | 35.45 | 9.34 | 9.55 | 1.124 [1.098, 1.143] |
| Growth | 2.805 | 2.650 | 2.984 | 5.75 | 3.66 | 3.86 | 1.134 [1.107, 1.165] |
| Gather | 12.870 | 12.498 | 12.811 | 11.44 | 9.34 | 9.53 | 1.040 [1.025, 1.060] |
| Fold | 4.032 | 4.073 | 4.198 | 1.33 | 1.33 | 1.53 | 1.048 [1.019, 1.082] |

On these five tests, the PURO medians for elapsed time and RSS were lower than those of the selected Rust controls. The memory difference against similarly packed Rust is about 0.2 MiB per process. Most of the memory gain against the previous Clust compiler comes from changing what is stored.

## Build cost and storage

| Workload | Previous build ms | PURO build ms | Rust build ms | PURO / Rust build | Vector requests before / after | Peak vector bytes before / after | Previous / PURO time, paired 95% interval |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Graph | 81.58 | 83.16 | 90.00 | 0.924 | 18 / 1 | 33,554,432 / 6,291,528 | 1.118 [1.090, 1.207] |
| Lookup | 70.90 | 68.14 | 91.78 | 0.742 | 18 / 1 | 33,554,432 / 8,388,608 | 2.433 [2.334, 2.529] |
| Growth | 64.71 | 65.22 | 86.91 | 0.750 | 18 / 1 | 4,194,304 / 2,400,008 | 1.062 [1.047, 1.079] |
| Gather | 66.49 | 68.72 | 81.50 | 0.843 | 19 / 1 | 8,388,608 / 8,388,608 | 1.016 [0.987, 1.032] |
| Fold | 64.69 | 64.34 | 76.19 | 0.844 | 0 / 0 | 0 / 0 | 0.982 [0.948, 1.016] |

All five median build ratios stayed below 1.50. Graph, growth and gather took a little longer to build than in the previous compiler. The previous/current time intervals for the sum and the second gather series include one. The new planner has no demonstrated runtime gain for the sum. Neither sum allocated a vector.

The [probe](../../../logquery/probe.c) runs separately. It counts calls to vector storage allocation and the maximum live requested payload after each successful call. It excludes allocator metadata, temporary internal copies during reallocation, process startup, continuation frames and Rust storage. A partially touched allocation can exceed resident memory. Peak RSS is measured without instrumentation.

## Why the layout matters

- The [graph](../../../puro-graph/graph.cl) stores two outgoing edges and one cost. COLI records a returned loan from `lookup`, a cost read through `score` and two possible field reads in `follow`. PURO keeps leaves 1, 2 and 5, mask `0x26`. The current compiler emits a separate entry for the conditional reader. On this arm64 target, the generated loop selects an offset before loading the successor. This avoids reading both candidate successors before the choice. The program prints `965989967119` and `138436` for input byte 81.
- The [lookup](../../../puro-study/lookup.cl) has a 16-byte stride, mask `0x42`. It keeps two nonadjacent fields without a row temporary. The growth case keeps every integer and makes the first allocation for 300,001 elements. Gather already had a scalar column. Its peak requested payload is unchanged even though the number of growth requests fell.
- The [sum](../../../puro-study/fold.cl) is a control for the existing streaming reduction and checked prefix proof. The field planner leaves that decision in place.

## Gather sensitivity

In the primary series a scalar Rust column with normal vector growth and `% values.len()` took 33.242 ms versus 11.313 ms for PURO. The [follow-up](tuned.json) crossed the two choices in [Rust source](../../../puro-graph/gather.rs) and remeasured both Clust versions in the same rounds. It used eight builds and 48 executions per variant, an additional 48 builds and 288 runs.

| Variant | Run ms | RSS MiB | Build ms | Variant / PURO time, paired 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Previous PURO | 12.870 | 11.44 | 66.49 | 1.016 [0.987, 1.032] |
| Current PURO | 12.498 | 9.34 | 68.72 | 1.000 [1.000, 1.000] |
| Rust, exact capacity and mask | 12.811 | 9.53 | 81.50 | 1.040 [1.025, 1.060] |
| Rust, growth and mask | 12.854 | 11.64 | 87.21 | 1.067 [1.041, 1.096] |
| Rust, exact capacity and remainder | 33.564 | 9.53 | 86.37 | 2.696 [2.623, 2.761] |
| Rust, growth and remainder | 33.957 | 11.64 | 80.40 | 2.730 [2.672, 2.786] |

On arm64 the remainder version contains `udiv` and `msub` in the loop. The explicit mask version and **both** Clust compilers use `and` with `0xfffff`. The large primary Rust gap reflects index arithmetic. Once Rust uses the same mask, the difference between medians falls to about 2.4%. Preallocation mostly affects RSS in this case.

## Checks and boundaries

- The [graph inputs](graphs.json) exercise 36 sets of edges read at runtime. Each contains 127 vertices. After a replacement, a 4,096-step walk must match an independent Python result for the previous compiler with PURO disabled, the previous compiler with PURO enabled and the current compiler with AddressSanitizer. All passed. A separate weak parent link preserved exit code 7, expiration inside child destruction and output order 1 then 2.
- The [validation run](validation.json) checked all 15 nonempty subsets of two four-field nested types. All 28 compact layouts ran with address checks in the current compiler. The full graph and gather also passed with checked and wrapping arithmetic under AddressSanitizer. No output, status or diagnostic differences were observed.
- At the suspension barrier with 32 requests, two independent copies kept 3,072 vector bytes live versus 33,557,504 previously. Peak requested payload during construction fell to 1,051,648 bytes. A late read retained the original packets. All 27 cases at one, eight and 32 requests, including cancellation, returned to zero live vector bytes. This is a storage measurement, separate from process RSS.
- In both arithmetic modes, 60 of 68 historical programs emitted native LLVM. The same eight kept their previous unsupported diagnostics. Only `performance/logquery/gather.cl` changed IR among the 60. The Todo source kept identical IR. Live HTTP and PostgreSQL performance were outside this run.
- The focused suite passed 118 core tests, 41 native PURO command tests and Clippy with warnings denied. Tests cover returned subobjects, direct recursion, mutation, observable identity, the same reader at two offsets and an ordinary call, effects in unused fields, capacity observations, bounds errors, unwinding and retained sources. See the [regression cases](../../../../cli/tests/commands/puro_regions.rs).

The planner currently optimizes graphs backed by indexed arrays of plain values with integer fields. Graphs with arbitrary managed links, ownership transfer across tasks and per-element cleanup remain open. The [checkpoint](../../../../docs/native-compiler-checkpoints.md#further-puro-work) lists the implementation boundaries.

## Method

The five programs run with checked integer arithmetic. The driver disables the Rust fallback for Clust. Rust uses `-Copt-level=3 -Coverflow-checks=yes -Ccodegen-units=1`. Every execution compares its output with an independent Python calculation. The harness rotates the variants and discards a warm-up round per phase. It records eight application builds and 32 process executions per variant, 152 builds and 608 executions across 19 variants. Build time includes linking with the compiler and dependencies already available. Runtime includes process startup. Peak RSS is the high-water mark of one program process from `wait4`. Figures in the tables are medians. Reproduce the tables with [report.py](../../../puro-graph/report.py).

## Interpretation

The Rust column compares against a three-field graph with exact capacity, an explicitly masked and preallocated two-field lookup, an exactly sized integer vector, a single-column gather with normal growth and a handwritten streaming sum. The [source definitions](../../../puro-graph/bench.py) include the extra Rust controls. A smaller time or RSS is better. The paired interval uses order statistics for the median of within-round time ratios, with nominal coverage of at least 95% for independent rounds. An interval spanning one leaves the order unresolved. Ratios above one favor current PURO. These are short processes on one host. The results cannot guarantee a performance or memory bound for other programs or targets.
