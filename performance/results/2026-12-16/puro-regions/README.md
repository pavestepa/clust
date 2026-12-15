# PURO on service logs, signals, indexed data and HTTP

16 December 2026 · macOS-26.6.2-arm64-arm-64bit · rustc 1.100.0 (0ef1bc386 2026-11-09) · Apple clang version 21.0.0 (clang-2100.1.1.101) · ripgrep 16.0.0 (rev 669cb4c755)

Checked analytics completed in 23.35 ms with PURO, down from 131.83 ms with planning off and 102.55 ms with the earlier optimizer. Rust took 21.14 ms. Peak process RSS for the signal fell from 73.14 to 1.33 MiB. The project still misses its compilation limit on log workloads.

See [programs, controls and commands](../../../logquery/README.md), [raw samples](samples.json), [HTTP samples](todo.json) and [proof obligations](../../../../docs/architecture.md#verified-sequence-regions). This run uses the working tree based on `7307abd87e08`. The raw data identifies the measured compiler and workload files by SHA-256. The earlier optimizer was built from an unmodified archive of that base.

## Process time

The log corpus has 400,000 records and 32,468,063 bytes. Each cell gives median ± median absolute deviation in milliseconds from 20 rotated runs after warm-up. Off and PURO use the same Clust compiler. Earlier uses the pinned optimizer. Each Rust program implements its own direct algorithm. All executions matched the independent Python result.

| Workload | Off | Earlier | PURO | Rust | Off / PURO | PURO / Rust |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Analytics, checked | 131.83 ± 3.80 | 102.55 ± 1.04 | 23.35 ± 0.23 | 21.14 ± 0.25 | 5.65× | 1.10× |
| Analytics, wrapping | 133.05 ± 4.58 | 101.97 ± 1.94 | 21.16 ± 0.29 | 19.03 ± 0.32 | 6.29× | 1.11× |
| Literal search | 135.03 ± 3.74 | 99.95 ± 1.19 | 10.43 ± 0.29 | 10.24 ± 0.30 | 12.95× | 1.02× |
| Signal | 46.89 ± 0.46 | 47.15 ± 0.35 | 35.12 ± 0.18 | 39.26 ± 0.16 | 1.34× | 0.89× |
| Indexed pairs | 16.05 ± 1.86 | 15.68 ± 1.80 | 12.68 ± 0.32 | 13.08 ± 0.47 | 1.27× | 0.97× |

A larger Off / PURO ratio means a greater improvement. A PURO / Rust ratio above one means Rust finished sooner. A small gap within the dispersion is inconclusive. The elapsed time includes process startup, reads and writes. The input is reused from a warm local file. No conclusions about cold disks or tail latency follow from this sample.

| Workload | PURO wins vs off | Wins vs earlier | Wins vs Rust | PURO throughput | Rust throughput |
| --- | ---: | ---: | ---: | ---: | ---: |
| Analytics, checked | 20/20 | 20/20 | 0/20 | 1390.4 MB/s | 1535.9 MB/s |
| Analytics, wrapping | 20/20 | 20/20 | 1/20 | 1534.3 MB/s | 1706.2 MB/s |
| Literal search | 20/20 | 20/20 | 2/20 | 3113.2 MB/s | 3171.2 MB/s |
| Signal | 20/20 | 20/20 | 20/20 | 227.8 M samples/s | 203.8 M samples/s |
| Indexed pairs | 20/20 | 20/20 | 20/20 | 631.2 M lookups/s | 611.6 M lookups/s |

System ripgrep took 8.50 ± 0.16 ms, with 4.24 MiB median peak RSS. All Clust modes, Rust and ripgrep counted 48,399 matching lines. The test only covers one case-sensitive literal on standard input. The analytics run rejected 17,775 malformed records and aggregated 167,307 alerts. The signal selected 4,567,052 pairs. Each of the 420 timed executions matched its reference output. The log tests also checked 168 executions on edge corpora before timing.

## Memory and binary size

Median peak RSS in MiB for each process, followed by executable sizes in KiB. Binary size includes the respective linked runtime and platform metadata.

| Workload | Off | Earlier | PURO | Rust | KiB off / earlier / PURO / Rust |
| --- | ---: | ---: | ---: | ---: | ---: |
| Analytics, checked | 1.81 | 1.83 | 1.59 | 1.80 | 49.5 / 49.6 / 49.9 / 481.7 |
| Analytics, wrapping | 1.81 | 1.80 | 1.61 | 1.81 | 49.5 / 49.5 / 49.8 / 481.2 |
| Literal search | 1.81 | 1.80 | 1.59 | 1.81 | 49.4 / 49.5 / 49.5 / 481.2 |
| Signal | 73.14 | 73.14 | 1.33 | 1.50 | 49.2 / 49.2 / 49.1 / 460.7 |
| Indexed pairs | 19.42 | 19.44 | 11.44 | 11.62 | 49.2 / 49.2 / 49.2 / 461.3 |

Separate Clust vector probes count successful realloc requests and requested bytes. Peak is live requested capacity. The last column counts static calls to realloc in optimized IR. Every probe finished with zero live bytes. These probes exclude Rust and unrelated runtime allocations.

| Workload | Requests off → PURO | Cumulative bytes off → PURO | Peak bytes off → PURO | IR sites off → PURO |
| --- | ---: | ---: | ---: | ---: |
| Analytics, checked | 2,313,048 → 11 | 94,969,756 → 262,876 | 279,040 → 262,528 | 6 → 3 |
| Analytics, wrapping | 2,313,048 → 11 | 94,969,756 → 262,876 | 279,040 → 262,528 | 6 → 4 |
| Literal search | 2,312,800 → 11 | 91,922,332 → 262,876 | 266,752 → 262,528 | 7 → 4 |
| Signal | 22 → 0 | 268,435,392 → 0 | 134,217,728 → 0 | 1 → 0 |
| Indexed pairs | 19 → 19 | 33,554,368 → 16,777,184 | 16,777,216 → 8,388,608 | 1 → 1 |

Earlier and off requested the same vector storage. In LogQuery the input and split-record buffers remain. The borrowed record and reduction remove per-row copies and per-batch lists. The signal uses scalar state only. The indexed workload retains random access with a single column and the original growth schedule.

### Live capacity across suspension

The 48 checked runs crossed three source sizes, two copied fields, a second read or no further use, yield or sleep and both Clust modes. The two snapshots agreed for every configuration. The following capacities are bytes for a 1 MiB source.

| Field bytes | Source used again | Off during wait | PURO during wait | Peak in both |
| ---: | --- | ---: | ---: | ---: |
| 1024 | No | 1,049,600 | 1,024 | 1,049,600 |
| 20 | No | 1,048,608 | 32 | 1,048,608 |
| 1024 | Yes | 1,049,600 | 1,049,600 | 1,049,600 |
| 20 | Yes | 1,048,608 | 1,048,608 | 1,048,608 |

The 20-byte field fits a 32-byte capacity. The copy still creates a moment when both allocations are live. Releasing the backing owner reduces retention at suspension. Measuring a reduction in peak process memory under load requires a concurrent experiment.

## Build budget

Each row uses 12 timed builds after warm-up. Values are median ± MAD in milliseconds, including linking. Edit runs rebuild after one source change. Both compilers run as standalone tools. The repository ceiling requires both ratios to be at most 1.50 for each case independently.

| Workload and build | Off | Earlier | PURO | Rust | PURO / off | PURO / Rust | Gate |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| Analytics, checked, build | 208.15 ± 1.83 | 254.47 ± 5.23 | 231.78 ± 4.71 | 117.88 ± 1.89 | 1.11× | 1.97× | Miss |
| Analytics, checked, edit | 203.12 ± 1.73 | 253.04 ± 3.10 | 228.75 ± 3.96 | 119.32 ± 1.51 | 1.13× | 1.92× | Miss |
| Analytics, wrapping, build | 206.49 ± 1.56 | 254.67 ± 5.71 | 213.10 ± 2.38 | 118.23 ± 0.72 | 1.03× | 1.80× | Miss |
| Analytics, wrapping, edit | 200.69 ± 0.43 | 252.54 ± 2.81 | 214.46 ± 3.10 | 120.68 ± 1.17 | 1.07× | 1.78× | Miss |
| Literal search, build | 202.22 ± 1.10 | 247.50 ± 2.99 | 208.62 ± 2.76 | 108.48 ± 1.29 | 1.03× | 1.92× | Miss |
| Literal search, edit | 198.68 ± 0.83 | 245.87 ± 1.26 | 204.59 ± 0.76 | 111.75 ± 3.67 | 1.03× | 1.83× | Miss |
| Signal, build | 84.89 ± 1.25 | 86.35 ± 0.75 | 85.44 ± 0.39 | 76.57 ± 0.83 | 1.01× | 1.12× | Pass |
| Signal, edit | 85.31 ± 0.51 | 86.32 ± 0.70 | 84.95 ± 0.72 | 76.04 ± 0.83 | 1.00× | 1.12× | Pass |
| Indexed pairs, build | 76.42 ± 0.80 | 75.76 ± 1.28 | 73.91 ± 0.76 | 84.10 ± 0.75 | 0.97× | 0.88× | Pass |
| Indexed pairs, edit | 75.87 ± 1.21 | 74.71 ± 0.27 | 74.15 ± 0.99 | 85.12 ± 0.54 | 0.98× | 0.87× | Pass |

The raw samples include direct-child RSS for each compiler command. Build RSS can omit separate compiler or linker processes. Only complete builds of these standalone programs were compared. The Todo harness measures Clust builds only.

## HTTP and JSON replay

The [Todo application](../../../todo/README.md) processed 10,496 requests per run, 1,225,196 input bytes. Each response was validated against a state model. Both Clust variants and the assembly control produced identical HTTP bytes. For Rust the harness compared the status, JSON media type and parsed response body. The task used a persistent stream with batching selected for the custom transports. Hyper controlled its own writes.

| Implementation | Median ± MAD, ms | Requests/s | Peak RSS, MiB | Binary, KiB |
| --- | ---: | ---: | ---: | ---: |
| Clust off | 6.96 ± 0.42 | 1,508,588 | 1.73 | 67.3 |
| Clust PURO | 5.73 ± 0.44 | 1,832,242 | 1.73 | 67.2 |
| AArch64 canonical frames | 6.30 ± 0.33 | 1,665,371 | 1.61 | 32.7 |
| Rust specialized replay | 9.33 ± 0.38 | 1,124,732 | 2.34 | 804.8 |
| Rust Axum + Hyper | 230.45 ± 5.46 | 45,546 | 4.61 | 1776.6 |

The median clean build took 631.86 ms with PURO disabled and 638.26 ms with PURO enabled (1.01×, ten runs).
The median edit build took 632.69 ms with PURO disabled and 637.76 ms with PURO enabled (1.01×, ten runs).

PURO reduced the Clust replay time by 17.7%. Both Clust probes made 39 vector requests and reached 271,616 live requested bytes. The Clust implementation uses a restricted HTTP grammar and a C transport. The specialized Rust program accepts the replay grammar, while Axum uses a general router and Hyper framing. Assembly assumes trusted canonical input. These differences affect execution time. Only the two Clust modes isolate the planner. There is no live TCP, database or production throughput claim here.

## Why the build limit is still open

The checked LogQuery build exceeds the limit against Rust, even with PURO disabled. PURO stays within the ordinary Clust ceiling for every measured program. Both numerical programs pass both ratios. The log programs miss the Rust ceiling on both full builds and edits. The checked build took 231.78 ms with PURO against a 176.82 ms limit. Reaching that limit requires removing about 55 ms. The PURO timer accounts for about 26 ms including verification in the phase diagnostic.

The [phase diagnostic](phases.json) used 12 additional rotations of the checked input. Each emitted module matched the measured IR byte for byte. Times below are medians in milliseconds. Planner and loan analysis are included in emission. The loan column sums the result-loan timer across contract passes within each invocation. Clang includes linking. Analysis-only produced the same IR as off.

| Mode | Emit LLVM | PURO timer | Result loans | Clang |
| --- | ---: | ---: | ---: | ---: |
| off | 104.70 | — | 2.61 | 106.56 |
| analyze | 105.89 | 0.19 | 2.64 | — |
| optimize | 138.76 | 25.72 | 2.66 | 95.00 |
| previous | 159.09 | 0.20 | 31.19 | 102.42 |

Result inference can now reuse an empty callee origin set for the current fixed-point round. If that summary changes, the caller is reanalyzed. The next performance question is how much repeated verification and code generation can be reused without dropping ownership checks. A smaller search budget alone cannot close the gap for a build that already exceeds the ceiling with planning disabled.

## Scope and verification

| Research question | Evidence from this run | Remaining boundary |
| --- | --- | --- |
| Can multiple consumers avoid materialization? | A filtered tuple sequence becomes scalar prefix and final reductions. Checked unsigned sums preserve the location of a delayed fault. | General JSON object construction, arbitrary map/filter chains and signed checked folds |
| Can the physical layout change? | Stack capacity is bounded by the control-flow graph. One column halves the peak requested bytes in the indexed case. | Multiple columns, full structure-of-arrays vectorization and arenas |
| When should input be retained? | Synchronous reads can borrow. An owned field can outlive a retired source across a wait. A later source read prevents retirement. | General lifetime cost model, deferred copies and shared online buffers |
| Does it accelerate a service? | HTTP replay validates complete request and response streams. The existing HTTP application already uses explicit byte buffers. | Automatic fusion through the SQL driver, transport, JSON decoder and serializer |
| Can async storage be shared? | Nested direct scalar children can reuse bounded parent slots with unchanged scheduling. | Task fusion, general synchronization removal and application-specific I/O batching |
| Is the selected plan optimal? | Bounded dynamic programming matches exhaustive scoring on small test instances. | External validity of the cost model, interacting choices and learned ranking |

The final release checks passed 33 compiler library tests and 133 CLI integration tests, including 23 PURO cases. The CLI rerun excluded two tests that bind TCP listeners. A prior full workspace run reported 476 passes, one ignored test and four failures in the CLI and runtime listener tests. The host denied loopback binding with EPERM. The full run preceded the final column, checked-sum and ABI tests. It provides no live TCP result for this revision.

The ABI regression tests cover vectors of three-element tuples separately. The earlier compiler could pass large tuple arguments by pointer to a vector method expecting an aggregate. The cross-revision workloads use pairs accepted by all versions. The current native backend also uses typed layout for heterogeneous tuples. A separate fix embeds the buffered TCP module in the standalone Rust continuation emitter.

This is evidence for specific verified rewrites on one arm64 host. A scan, a sequence and a service exercise different costs. An independent optimizer, an unseen application, another processor or a different input distribution can change the ranking. PURO remains opt-in. The measurements establish benefits for these inputs and do not prove a universal optimum.
