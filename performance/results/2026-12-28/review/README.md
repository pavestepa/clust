# A7 release review

28 December 2026 · [Current plan](../../../../docs/native-compiler-checkpoints.md#lira-seal-and-arco) · [A4–A6](../../2026-12-27/advance/README.md) · [Verifier](verify.py)

A7 is an opt-in review candidate. The existing native PURO release remains the default. The paired comparisons use controls in the same rotation on one Darwin ARM64 machine. See the [reproduction procedure](../../../universality/README.md#a7-release-review). A displayed ratio is the median of paired ratios. Intervals are 95% bootstrap intervals on these observations.

## Release decision

**Keep the current PURO default.** Use `CLUST_SEMANTIC=a7` for the reviewed combination. The five primary kernels in A7 have the same object code as F3. Against PURO their paired throughput ratios are 1.235× for KV, 1.105× for MQ, 3.047× for logs, 31.771× for the world and 0.961× for the compiler graph. These are cumulative results for the measured operations. They do not predict whole-server or whole-compiler speedups.

The strongest counterexample is the graph. Retaining wide indices costs 2.10% throughput against A6 on the small compiler traversal, with a 95% interval from -4.18% to -1.49%. On equivalent source the estimate is -1.60% [-3.79%, +0.96%]. The A6 representation lost 11.11–21.72% against the wide implementation on [five additional shapes](../../2026-12-27/advance/README.md#ordered-traversal). A smaller payload still reserves eight bytes per element. A7 prioritizes the broader comparison. In a new set of 24 rounds per shape, A7 gained 14.29–23.73% over A6. The [isolated comparisons](#isolated-rules) include A5 as an identical-IR control.

| Rule | A7 choice | Release rationale |
| --- | --- | --- |
| A0 · LIRA proposals | Retain conditional discovery | Rebind after COLI and discard invalidated evidence. The phase boundary alone claims no speedup. |
| A1 · Index arithmetic | Retain checked path proofs | Keep original overflow and exceptional edges. No incremental gain appeared on the five kernels. |
| A2 · Private writes | Retain when isolated | Four KV reads benefit on the primary input. The [large-input repeat](../../2026-12-27/architecture/README.md) was inconclusive for A2 alone. |
| A3 · Narrow sum | Keep the ARM64 choice within 16–65,537 words | The upper bound follows from accumulator range. Long sums benefit, while short dynamic inputs still pay dispatch. |
| A4 · Paired lengths | Retain the three local proofs | The 4,096-byte example improved by 5.05% [+4.80%, +5.18%] against F3 on repeat, following +6.55% in the [earlier study](../../2026-12-27/advance/README.md). |
| A5 · Helper effects | Retain the closed cases | Three additional reads survive direct calls. The 31-byte effect changed sign on repeat, from +7.33% to -4.13%. Even the identical-IR control differed by -3.23%. Treat this as proof coverage with uncertain speed benefit. |
| A6 · Static callers | Suppress the alternate loop only below 16 words | The A6 cutoff of 32 also removed reachable fast paths. Reduced IR alone did not establish smaller native objects. |
| A6 · Runtime guard | Reuse A3's two bounds | The single-comparison version had no convincing advantage on mixed short inputs. |
| A6 · Private indices | Keep eight-byte indices | Preserve the compact experiment under `a6` for a future cost model that can distinguish profitable inputs. |
| F0–F3 · Service offers | Keep F3 under its existing owner contract | A7 and A6 have identical executables. Against PURO, A7 gained 57.07% [54.58%, 59.17%] on concurrent CRUD with local in-memory storage. |
| Bootstrap | Keep P8 and P9 | The current compiler module does not match the reviewed input for rounded P8, P10 or P11. Review layout, ownership and failure continuations before applying them to a new module. |

See the [compiler contract](../../../../docs/semantic-planning.md#a7-release-review) for the rejection paths. Cross-target behavior, database waits and a reliable cost model for compact queues remain open. No default was promoted from this run.

**Validation.** All 236 release command tests, seven CLI and compiler-mode checks and eight framed runtime tests passed. The native proof invalidation probe and the native compiler entry point passed under A7. The archive verifier reproduced the six CSV tables from 11,250 CPU observations, 1,890 concurrent samples, 864 standalone application runs, 768 emission measurements and 738 builds. It also checked the isolated rules, the 120-round process repeat, the application inventory and the compiler fixed point. The optional release check reproduced the decisions for the exact module edits with identical IR whether explanations were enabled or disabled.

## Five workloads

All 1,040 result checks passed on each of the two source forms. There are 45 measured rounds per primary workload and 30 per variation, across 15 implementations. The 11,250 timed observations include 5 additional inputs. The compiler row measures ordered graph traversal of 2,130 vertices and 15,312 edges. The bootstrap section covers the whole compiler. Median times are microseconds per call, lower is better.

### Primary source

Full [comparison and process memory](a7.csv) and [raw timings](a7.json).

| Workload | A7 | A6 | F3 | PURO | Rust | C++ | ARM64 | A7 vs A6 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.052 | 1.071 | 1.053 | 1.305 | 0.983 | 0.867 | 0.878 | +1.42% [+0.93%, +1.90%] |
| ClustMQ | 0.513 | 0.514 | 0.513 | 0.572 | 1.643 | 0.550 | 0.432 | +0.21% [-0.03%, +0.33%] |
| ClustLog | 177.020 | 176.802 | 177.255 | 543.115 | 173.751 | 165.888 | 145.397 | -0.02% [-0.29%, +0.23%] |
| ClustWorld | 5.125 | 5.130 | 5.127 | 163.178 | 144.309 | 127.743 | 128.895 | +0.02% [-0.14%, +0.48%] |
| Compiler graph | 16.422 | 16.017 | 16.428 | 15.870 | 12.201 | 9.820 | 8.635 | -2.10% [-4.18%, -1.49%] |

### Equivalent source

Full [comparison and process memory](alt-a7.csv) and [raw timings](alt-a7.json).

| Workload | A7 | A6 | F3 | PURO | Rust | C++ | ARM64 | A7 vs A6 [95%] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.053 | 1.053 | 1.055 | 1.305 | 0.982 | 0.869 | 0.893 | -0.05% [-0.64%, +0.19%] |
| ClustMQ | 0.512 | 0.522 | 0.515 | 1.703 | 1.651 | 0.550 | 0.432 | +0.10% [-0.16%, +0.69%] |
| ClustLog | 176.527 | 176.682 | 176.382 | 544.701 | 174.710 | 165.724 | 145.220 | +0.10% [-0.03%, +0.28%] |
| ClustWorld | 5.131 | 5.132 | 5.136 | 162.441 | 144.574 | 128.071 | 129.040 | +0.04% [-0.22%, +0.28%] |
| Compiler graph | 16.436 | 16.211 | 16.432 | 16.315 | 12.221 | 10.013 | 8.637 | -1.60% [-3.79%, +0.96%] |

### Paired throughput vs PURO

Positive values mean more work per second. Most of the gains predate A7. The two A7 objects match F3 and A5 on the corresponding sources. Only A6 uses a different graph layout. Shorter time on another kernel in the same object cannot be attributed to an A7 transformation of that kernel.

| Workload | Primary [95%] | Equivalent [95%] |
| --- | ---: | ---: |
| ClustKV | +23.47% [+23.22%, +24.11%] | +23.69% [+23.33%, +23.93%] |
| ClustMQ | +10.54% [+10.45%, +11.46%] | +232.90% [+231.87%, +236.97%] |
| ClustLog | +204.66% [+201.41%, +206.61%] | +205.99% [+203.10%, +209.86%] |
| ClustWorld | +3077.10% [+3070.67%, +3088.86%] | +3055.30% [+3037.66%, +3063.74%] |
| Compiler graph | -3.94% [-4.72%, -2.89%] | -3.18% [-3.95%, +1.31%] |

### Runtime peak RSS, MiB

The peak covers the whole process with the common fixture and harness. Each row is a separate workload. Allocation and compiler memory are different measurements.

| Workload | A7 | A6 | F3 | PURO | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.609 | 1.594 | 1.609 | 1.594 | 1.578 | 1.594 | 1.578 |
| ClustMQ | 1.609 | 1.609 | 1.609 | 1.609 | 1.625 | 1.625 | 1.609 |
| ClustLog | 5.594 | 5.594 | 5.609 | 5.609 | 5.609 | 5.625 | 5.609 |
| ClustWorld | 1.969 | 1.969 | 1.984 | 1.984 | 1.984 | 2.0 | 1.984 |
| Compiler graph | 1.719 | 1.703 | 1.719 | 1.719 | 1.734 | 1.734 | 1.703 |

## Concurrent Todo Backend

Local in-memory service over private socket pairs without PostgreSQL. At 1,024 concurrent connections a long CRUD sample has 917,504 requests. A long GET or record sample has 229,376 requests. The [rotation](a7-http.csv) covers 22 measured HTTP rounds and 28 record rounds. There are 1890 observations and 331,175,936 verified replies. A3 and PURO use the same binary. Standalone ARM64 handles a narrower HTTP grammar. The ARM64 codec running inside Hyper is a separate control.

| Server | CRUD/s | p99 ms | MiB | GET/s | p99 ms | MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| A7 | 992,298 | 1.072 | 13.80 | 986,916 | 1.058 | 13.73 |
| A6 | 987,788 | 1.079 | 13.80 | 984,924 | 1.064 | 13.73 |
| F3 | 989,788 | 1.070 | 13.80 | 986,623 | 1.064 | 13.73 |
| F2 | 960,342 | 1.188 | 13.83 | 984,792 | 1.060 | 13.75 |
| F1 | 899,608 | 1.341 | 14.07 | 977,034 | 1.065 | 13.98 |
| A3 / PURO | 621,756 | 1.899 | 15.20 | 626,900 | 1.692 | 15.14 |
| COLI only | 415,297 | 2.781 | 15.20 | 422,206 | 2.649 | 15.11 |
| Rust Hyper | 445,113 | 2.624 | 28.53 | 488,203 | 2.175 | 28.45 |
| Handwritten ARM64 | 861,998 | 1.298 | 7.83 | 871,448 | 1.197 | 7.83 |
| Hyper + ARM64 codec | 453,886 | 2.560 | 28.48 | 495,338 | 2.115 | 28.45 |
| Manual R12 | 966,772 | 1.151 | 13.81 | 972,820 | 1.071 | 13.77 |


| Binary service | Records/s | p99 ms | MiB |
| --- | ---: | ---: | ---: |
| records-a7 | 1,107,981 | 0.950 | 8.44 |
| records-a6 | 1,105,786 | 0.955 | 8.44 |
| records-f3 | 1,108,922 | 0.956 | 8.44 |
| records-f2 | 1,091,704 | 0.984 | 8.39 |
| records-f1 | 1,106,918 | 0.952 | 8.52 |
| queued | 797,204 | 1.591 | 9.52 |
| manual-r12 | 1,086,138 | 0.986 | 8.42 |

Both A7 server executables match A6 byte for byte. Timing variation here cannot demonstrate a new service optimization.

Paired A7 throughput changes at 1,024 concurrent connections. The [raw observations](a7-http.json) include short tests from 1 through 1,024 connections and server CPU times. The archive uses a complete, uninterrupted rotation. Seven rounds from an interrupted attempt were excluded before restarting the series.

| A7 relative to | CRUD [95%] | GET [95%] |
| --- | ---: | ---: |
| A6 | +0.58% [-0.15%, +2.06%] | -0.07% [-0.20%, +0.32%] |
| A3 / PURO | +57.07% [+54.58%, +59.17%] | +57.16% [+54.09%, +58.25%] |
| COLI only | +138.86% [+132.25%, +139.58%] | +133.23% [+131.67%, +134.39%] |
| Rust Hyper | +121.66% [+121.14%, +124.11%] | +102.22% [+100.30%, +102.96%] |
| Standalone ARM64 | +12.81% [+11.56%, +14.91%] | +13.40% [+12.05%, +13.71%] |
| Manual R12 | +2.12% [+1.63%, +3.10%] | +1.58% [+1.10%, +2.17%] |


### Standalone Todo application

The [application replay](replay.csv) includes service routing, storage, transport and cleanup without concurrent sockets. Every mode processes the same requests. The warm-up validates all responses and each measured output must reproduce the corresponding digest after normalizing Hyper dates.

| Mode | CRUD/s | Steady/s | Peak MiB CRUD |
| --- | ---: | ---: | ---: |
| a7 | 1,972,994 | 3,925,982 | 1.72 |
| a6 | 2,027,787 | 3,954,227 | 1.73 |
| a5 | 2,014,549 | 3,954,379 | 1.73 |
| a4 | 2,012,389 | 3,950,526 | 1.73 |
| f3 | 2,005,887 | 3,944,390 | 1.73 |
| f2 | 2,030,764 | 3,951,889 | 1.73 |
| f1 | 2,002,558 | 3,947,904 | 1.73 |
| a3 | 2,024,125 | 3,953,517 | 1.72 |
| puro | 2,009,391 | 3,938,475 | 1.73 |
| coli | 1,650,886 | 2,775,798 | 1.73 |
| hyper | 48,461 | 53,220 | 4.36 |
| arm64 | 1,703,026 | 3,232,297 | 1.61 |

The initial short CRUD rotation put A7 1.69% below F3 [-3.95%, -0.46%]. All three measured instruction sections for A7, A6 and F3 match byte for byte. A separate 120-round repeat balances all three positions and verifies all replies. A7 relative to F3 measured +0.64% [+0.08%, +1.06%] and relative to A6 +0.13% [-0.34%, +0.90%]. The direction changed between runs. These process timings include startup and teardown. They provide no evidence of a change to the instructions.

## Build time and compiler memory

macOS-26.6.2-arm64-arm-64bit · Apple clang version 21.0.0 (clang-2100.1.1.101) · rustc 1.100.0 (0ef1bc386 2026-11-09). See [raw build observations](builds.json).

The [build study](builds.csv) measures new temporary workspaces and a second build in each workspace after a real source edit. Five cases compile to a single native object. The standalone Todo case includes linking. Prebuilt Rust libraries and the Clust C transport are outside the timer. File system caches stay warm. Rows show median wall time in ms / median peak RSS in MiB, measured with wait4. For a multi-step build peak is the maximum reported RSS of either step. RSS is separate from application memory.

The edit adds one to the final result of a CPU case, or reduces Todo storage from 4,096 to 4,095 entries. Each untimed pair is checked for its original and edited result. The Rust control enables its incremental cache. Clust re-emits the module. C++ and the assembler also rerun their compilation. There are eight measured pairs per implementation on each CPU workload and seven on Todo. There is no C++ Todo control in this suite.

### Clean build

| Workload | A7 | A6 | F3 | PURO | COLI | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 44.44 / 39.11 | 44.25 / 39.09 | 44.30 / 39.15 | 45.24 / 39.37 | 44.80 / 39.40 | 40.48 / 93.93 | 252.41 / 105.05 | 20.53 / 21.48 |
| ClustMQ | 53.56 / 42.14 | 54.27 / 42.12 | 53.79 / 42.15 | 52.54 / 42.12 | 49.90 / 39.90 | 41.51 / 95.11 | 257.38 / 106.72 | 20.85 / 21.46 |
| ClustLog | 51.84 / 40.95 | 52.00 / 40.91 | 52.10 / 40.96 | 49.71 / 40.80 | 52.01 / 39.91 | 40.34 / 94.32 | 252.21 / 104.17 | 20.42 / 21.45 |
| ClustWorld | 55.97 / 42.90 | 56.19 / 42.89 | 56.21 / 42.87 | 50.13 / 41.26 | 48.46 / 41.15 | 106.24 / 101.99 | 302.65 / 115.94 | 19.71 / 21.44 |
| Compiler graph | 64.97 / 42.06 | 64.42 / 42.00 | 65.69 / 42.09 | 63.96 / 42.10 | 70.66 / 43.46 | 56.16 / 102.34 | 262.89 / 110.09 | 20.29 / 21.45 |
| Todo Backend | 336.43 / 60.95 | 337.65 / 61.06 | 335.38 / 61.00 | 336.85 / 61.12 | 313.59 / 59.36 | 474.74 / 239.23 | – | 38.38 / 33.91 |


### Edited build

| Workload | A7 | A6 | F3 | PURO | COLI | Rust | C++ | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 44.79 / 39.16 | 44.16 / 39.17 | 44.83 / 39.20 | 45.32 / 39.33 | 45.05 / 39.45 | 41.51 / 96.21 | 250.86 / 105.02 | 19.50 / 21.46 |
| ClustMQ | 54.16 / 42.17 | 53.76 / 42.21 | 53.39 / 42.20 | 53.06 / 42.12 | 50.24 / 39.88 | 42.85 / 97.73 | 256.41 / 106.75 | 19.49 / 21.41 |
| ClustLog | 50.23 / 40.77 | 50.16 / 40.80 | 50.45 / 40.83 | 50.15 / 40.80 | 52.29 / 39.95 | 40.32 / 93.52 | 250.10 / 104.14 | 19.31 / 21.48 |
| ClustWorld | 50.77 / 41.33 | 50.76 / 41.34 | 50.57 / 41.35 | 50.10 / 41.38 | 48.70 / 41.20 | 106.40 / 103.66 | 302.90 / 116.00 | 18.45 / 21.45 |
| Compiler graph | 64.56 / 42.10 | 64.09 / 41.96 | 65.33 / 42.12 | 64.10 / 42.06 | 70.81 / 43.58 | 55.37 / 102.75 | 268.54 / 110.12 | 18.93 / 21.44 |
| Todo Backend | 334.18 / 61.14 | 336.98 / 61.14 | 336.17 / 61.03 | 334.76 / 61.09 | 315.17 / 59.34 | 196.96 / 141.72 | – | 37.51 / 34.00 |

### Paired change in build time vs PURO

Positive values here mean a longer build. The intervals refer to wall time. RSS changes below are differences of median peaks, in MiB.

| Build | Clean [95%] | RSS | Edited [95%] | RSS |
| --- | ---: | ---: | ---: | ---: |
| ClustKV | -1.37% [-3.69%, +1.57%] | -0.26 | -0.99% [-3.73%, +2.51%] | -0.17 |
| ClustMQ | +3.02% [+1.18%, +17.58%] | +0.02 | +1.87% [-1.49%, +3.46%] | +0.05 |
| ClustLog | +4.05% [+2.24%, +4.40%] | +0.14 | +0.01% [-1.20%, +1.18%] | -0.03 |
| ClustWorld | +12.06% [+11.04%, +12.56%] | +1.64 | +1.18% [+0.58%, +1.79%] | -0.05 |
| Compiler graph | +0.65% [-0.60%, +7.77%] | -0.04 | +0.99% [-0.91%, +8.42%] | +0.04 |
| Todo Backend | -0.46% [-2.96%, +0.99%] | -0.17 | -0.21% [-0.77%, +1.02%] | +0.05 |

The largest clean build overhead is ClustWorld at +12.06% over PURO. Median checked emission increases from 17.99 to 18.09 ms, while the subsequent Clang step increases from 32.19 to 37.94 ms. These are medians of separate steps. The Todo build intervals include zero change for both initial and edited workspaces. Rust Hyper spends less time on the second build with its incremental cache. Its new workspace includes the cost of writing that cache. The comparison excludes dependency installation and building framework crates.

**Sensitivity to the edit.** Returning the final result plus one changes which plans match. The [replayed explanations](edits.json) show that the world loses its ARM64 weighted fold and the log scanner loses its record count specialization. Both original and edited programs return the expected value. Their build-time differences include a change in generated code. They cannot establish an incremental compilation speedup. A future study should keep the checked final addition separate from the recognized loop and verify the resulting fault order.

### Checked LLVM emission

The [single-compiler series](cost.csv) uses 24 fresh processes per selector. Times exclude LLVM optimization and linking. Each cell gives ms / peak MiB.

| Mode | HTTP handlers | Todo application | Five kernels | Equivalent source |
| --- | ---: | ---: | ---: | ---: |
| a7 | 55.92 / 26.76 | 82.67 / 31.45 | 33.21 / 20.45 | 34.01 / 20.52 |
| a6 | 55.93 / 26.77 | 82.61 / 31.49 | 33.35 / 20.43 | 34.04 / 20.52 |
| a5 | 55.98 / 26.80 | 82.78 / 31.48 | 33.15 / 20.45 | 34.01 / 20.43 |
| a4 | 55.74 / 26.75 | 82.69 / 31.47 | 32.93 / 20.48 | 33.84 / 20.55 |
| f3 | 55.65 / 26.70 | 82.60 / 31.47 | 33.01 / 20.48 | 33.90 / 20.55 |
| a3 | 53.45 / 26.41 | 82.68 / 31.38 | 32.98 / 20.43 | 33.83 / 20.50 |
| default | 53.11 / 26.41 | 81.95 / 31.45 | 32.54 / 20.32 | 33.22 / 20.40 |
| coli | 51.24 / 25.91 | 79.53 / 30.99 | 30.70 / 19.76 | 31.33 / 19.94 |

## Isolated rules

The [focused comparison](variants.json) rotates three implementations over 24 rounds. The second control produces the same IR as A7 for the given source. It helps show the size of timing variation. The two array exercises include setup and cleanup. Graph cases use 4,096 (chain), 32,767 (tree), 262,144 (wide) or 1,048,576 (star and large tree) vertices. Graphs have known visit order and known checksums. Times are ns per invocation.

### Graph

| Input | a6 | a5 | a7 | A7 vs first [95%] | A7 vs second [95%] |
| --- | ---: | ---: | ---: | ---: | ---: |
| chain | 19,168.95 | 16,634.77 | 16,500.33 | +19.39% [+16.35%, +19.83%] | +0.10% [-0.20%, +1.02%] |
| tree | 119,346.38 | 96,002.62 | 97,138.06 | +23.73% [+18.31%, +25.22%] | -1.18% [-2.01%, +0.08%] |
| wide | 1,106,729.00 | 924,625.00 | 927,125.00 | +19.46% [+18.76%, +20.03%] | -0.12% [-0.22%, +0.12%] |
| star | 4,615,437.50 | 3,923,521.00 | 3,956,479.50 | +16.67% [+15.70%, +18.09%] | -0.69% [-1.77%, +1.63%] |
| large-tree | 3,983,729.00 | 3,469,291.50 | 3,464,396.00 | +14.29% [+13.89%, +15.18%] | +0.06% [-0.11%, +0.46%] |


### Relations

| Input | f3 | a4 | a7 | A7 vs first [95%] | A7 vs second [95%] |
| --- | ---: | ---: | ---: | ---: | ---: |
| 31 | 123.14 | 121.81 | 121.64 | +0.75% [+0.47%, +1.05%] | -0.45% [-1.44%, +0.29%] |
| 4096 | 4,117.19 | 3,936.85 | 3,918.30 | +5.05% [+4.80%, +5.18%] | +0.47% [+0.27%, +0.58%] |
| 65537 | 62,069.50 | 58,257.00 | 58,444.50 | +6.26% [+5.51%, +6.68%] | -0.32% [-0.58%, +0.33%] |


### Effects

| Input | a4 | a5 | a7 | A7 vs first [95%] | A7 vs second [95%] |
| --- | ---: | ---: | ---: | ---: | ---: |
| 31 | 292.39 | 294.35 | 304.39 | -4.13% [-5.30%, -3.24%] | -3.23% [-4.12%, -0.27%] |
| 4096 | 9,094.07 | 9,000.32 | 9,065.43 | +0.30% [+0.20%, +0.35%] | -0.72% [-0.83%, -0.60%] |
| 65537 | 128,972.17 | 128,840.17 | 128,652.83 | +0.29% [+0.21%, +0.33%] | +0.17% [+0.09%, +0.25%] |

### Static word sums

The review checks the returned sum for each build. At one and 15 words A7 removes 786 bytes of LLVM IR relative to A5. At 16 words it retains the fast path. Object sizes match at every tested length, so there is no measured machine-code size gain.

| Words | A5 IR bytes | A6 IR bytes | A7 IR bytes | Object bytes |
| --- | ---: | ---: | ---: | ---: |
| 1 | 47316 | 46530 | 46530 | 368 |
| 15 | 60563 | 59777 | 59777 | 1904 |
| 16 | 61515 | 60729 | 61515 | 1904 |
| 17 | 62463 | 61677 | 62463 | 2096 |
| 31 | 75893 | 75107 | 75893 | 2112 |
| 32 | 76861 | 76817 | 76861 | 2096 |
| 33 | 77829 | 77785 | 77829 | 2320 |

## Independent programs

The [release replay](validation.json) checked acceptance and diagnostics on 68 frozen programs and 18 additional cases, including mutable aliasing and asynchronous tasks. There were 4 expected rejections. Changes relative to F3 affected 0 programs. The four programs below check minimal, small, full and edited problem sizes against independent Python models. All four produced the same IR under the default and A7 on the original input. Timing differences here cannot identify a new transformation. Times include process startup. Cells show milliseconds / peak MiB for full inputs.

| Application | A7 | A6 | F3 | PURO |
| --- | ---: | ---: | ---: | ---: |
| sieve | 9.19 / 9.00 | 9.16 / 8.98 | 9.24 / 8.98 | 9.18 / 8.98 |
| distance | 26.79 / 1.38 | 25.61 / 1.38 | 26.69 / 1.38 | 26.87 / 1.38 |
| histogram | 22.27 / 1.34 | 22.22 / 1.36 | 22.31 / 1.34 | 22.17 / 1.36 |
| radix | 16.71 / 9.39 | 16.72 / 9.39 | 16.72 / 9.38 | 16.62 / 9.39 |

## Whole compiler

The [self-build check](bootstrap.json) stages 160 compiler sources, rotates three checked emissions per mode and rebuilds the executable from A7 IR. The rebuilt compiler reproduced all 218,505,173 bytes of that module and the application probes. The table covers emission, excluding the bootstrap link. The A6 and A7 outputs match exactly. Three observations give a preliminary cost estimate.

| Mode | Seconds | Peak MiB |
| --- | ---: | ---: |
| default | 21.2168 | 2675.922 |
| a6 | 21.0378 | 2674.516 |
| a7 | 21.0667 | 2662.25 |

The release compiler reports clust 0.1.0 (development, native Clust, bootstrap P8+P9). The bootstrap module differs from the reviewed specialization input. The rounded P8 and P10 sites each occur once, but the P11 site is missing. The old P10 cleanup target f3940 is absent. The old P11 call to f1088 would also have the wrong signature. The expected ownership-mask literal is absent. The existing layout-dependent patches remain disabled. Matching a single fragment would be insufficient to establish the validity of the owner, cleanup and retry edges.
