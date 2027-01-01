# Concurrent linked children in COLI

2 January 2027 · macOS 26.6.2 on ARM64 · Apple Clang 21.0.0 · release builds with `-O3`

**The clearest gain came from overlapping waits.** On the current compiler, grouping the timers cut elapsed time by 72.15% with PURO and 71.48% with COLI-only. In the longer PURO run, grouping 32 readers cut elapsed time by 9.51%. Full build time changed by less than 0.5% for the PURO batch on unchanged source.

The two-field case was sensitive to the length of the run. Grouping took 2.14% longer in the short PURO trial and 2.82% less time in the longer repeat. The two serial controls produced identical code yet differed by 3.55% in the longer repeat. These runs do not establish a consistent speed change for two field writers.

## Comparison method

The [benchmark](../../../var-rebinding/sibling_tasks.py) compares the native Clust driver from `96272f8` with the implementation of step 13. Both ran with identical runtime archives on the same host after regression tests finished. The build of each compiler skipped the same unreviewed bootstrap transforms for rounded P8, P10 and P11. PURO is the default application mode. The second run used `--coli-only`.

The serial programs wait immediately after each spawn. The grouped programs publish every child before the first wait and consume handles in the same order. For all six workloads and both modes, the previous compiler rejected the grouped form with `E0950`. The two compilers emitted byte-identical LLVM IR and ARM64 objects for the same serial source. Small variations in program time on that input reflect measurement variation.

- **Serial change** compares the current serial program with the previous serial program.
- **Grouping effect** compares grouped and serial programs on the current compiler.
- **Total change** compares the current grouped program with the previous serial program. It includes the source change.

Each timed workload has two warm-up rounds and 18 measured rounds. The three variants rotate position and direction. Every program run, including warm-ups, must produce the independently computed checksum. See the [PURO samples](puro.json), [COLI-only samples](coli.json) and [reproduction instructions](../../../var-rebinding/README.md#concurrent-linked-children).

The 4-reader and 32-reader workloads each publish 200,000 children. The two writer workloads each run 100,000 pairs on separate objects or fields of one object. Batch runs 48,000 groups of four across 32 parent functions with 128 distinct spawn sites. Each child yields once except in the timer workload, which runs 16 groups of four 4 ms sleeps. The timers measure overlapping waits on the owner-local scheduler. These data do not establish parallel CPU speedup or server throughput.

## Program time

Values show the median and the interquartile range in milliseconds. Negative changes indicate a reduction.

| Mode | Workload | Previous serial | Current serial | Current grouped | Serial change | Grouping effect | Total change |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| PURO | 4 readers | 68.79 [67.45, 69.13] | 68.49 [66.87, 69.52] | 67.45 [66.15, 68.19] | -0.44% | -1.51% | -1.94% |
| PURO | 32 readers | 77.26 [76.01, 77.55] | 75.27 [74.48, 75.91] | 70.37 [69.58, 70.56] | -2.58% | -6.51% | -8.92% |
| PURO | 2 writers | 71.38 [69.24, 73.07] | 70.39 [68.96, 71.75] | 68.78 [68.03, 69.43] | -1.39% | -2.29% | -3.65% |
| PURO | 2 fields | 71.41 [70.38, 74.34] | 70.65 [69.71, 73.52] | 72.16 [71.29, 73.25] | -1.07% | +2.14% | +1.05% |
| PURO | 4 timers | 325.95 [323.13, 330.38] | 324.04 [323.12, 326.88] | 90.25 [84.86, 95.80] | -0.59% | -72.15% | -72.31% |
| PURO | Batch | 69.74 [68.54, 70.55] | 68.72 [68.06, 69.20] | 66.93 [66.54, 67.88] | -1.46% | -2.61% | -4.03% |
| COLI only | 4 readers | 70.60 [69.79, 72.54] | 68.70 [67.93, 69.62] | 66.11 [65.77, 67.43] | -2.70% | -3.76% | -6.36% |
| COLI only | 32 readers | 77.62 [76.54, 78.24] | 76.13 [75.17, 78.17] | 71.88 [71.29, 72.54] | -1.93% | -5.57% | -7.39% |
| COLI only | 2 writers | 70.51 [69.23, 71.09] | 72.60 [69.45, 73.40] | 70.12 [69.25, 72.05] | +2.96% | -3.42% | -0.56% |
| COLI only | 2 fields | 72.27 [71.13, 74.68] | 69.42 [67.98, 70.83] | 70.95 [70.01, 72.26] | -3.94% | +2.19% | -1.83% |
| COLI only | 4 timers | 327.75 [323.61, 331.94] | 325.58 [322.22, 328.57] | 92.85 [84.91, 94.06] | -0.66% | -71.48% | -71.67% |
| COLI only | Batch | 70.28 [69.91, 70.80] | 71.45 [70.42, 71.80] | 68.38 [68.19, 68.87] | +1.66% | -4.29% | -2.70% |

## Longer PURO repeat

The interquartile ranges for the two-field case overlap in the shorter runs. To check the size and direction of small timing differences, the four workloads below were repeated with ten times the iterations, two warm-ups and 12 measured rounds. Each program launches two million children. The [repeat samples](repeat.json) use the same release compilers and checksum procedure. Times show the median and the interquartile range in milliseconds.

| Workload | Previous serial | Current serial | Current grouped | Serial change | Grouping effect | Total change |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 4 readers | 700.78 [685.63, 708.88] | 677.54 [671.12, 699.63] | 655.29 [650.83, 660.71] | -3.32% | -3.28% | -6.49% |
| 32 readers | 770.69 [745.72, 785.30] | 768.17 [733.95, 780.24] | 695.10 [688.65, 704.42] | -0.33% | -9.51% | -9.81% |
| 2 writers | 673.14 [662.39, 676.33] | 674.20 [665.95, 684.03] | 658.71 [649.16, 669.56] | +0.16% | -2.30% | -2.14% |
| 2 fields | 697.09 [687.19, 701.70] | 721.87 [716.24, 729.21] | 701.52 [691.48, 706.18] | +3.55% | -2.82% | +0.63% |

## Full batch build

Each cell shows median wall time in milliseconds for six fresh `clust build --release` invocations, including LLVM emission, Clang optimization and linking. One untimed build per variant precedes all six orders of the variants. Each binary is executed and checked outside the build timer.

| Mode | Previous serial | Current serial | Current grouped | Serial change | Grouping effect | Total change |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| PURO | 1135.44 | 1130.88 | 1130.74 | -0.40% | -0.01% | -0.41% |
| COLI only | 1186.15 | 1170.50 | 1156.20 | -1.32% | -1.22% | -2.52% |

The following compiler metrics measure a fresh `emit-llvm --release` process. They include startup, parsing, analysis, planning and IR emission and exclude assembly and linking. They do not isolate the cost of the COLI pass. Peak resident memory is measured per process using `wait4`.

## Compiler time through LLVM emission

Values show the median and the interquartile range in milliseconds. Negative changes indicate a reduction.

| Mode | Workload | Previous serial | Current serial | Current grouped | Serial change | Grouping effect | Total change |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| PURO | 4 readers | 5.68 [5.60, 5.86] | 5.64 [5.53, 5.77] | 5.61 [5.56, 5.69] | -0.77% | -0.53% | -1.29% |
| PURO | 32 readers | 25.49 [25.11, 25.96] | 25.70 [25.59, 25.84] | 25.06 [24.83, 25.34] | +0.84% | -2.49% | -1.67% |
| PURO | 2 writers | 4.55 [4.52, 4.67] | 4.59 [4.50, 4.68] | 4.55 [4.42, 4.69] | +0.89% | -0.83% | +0.05% |
| PURO | 2 fields | 4.94 [4.87, 5.55] | 5.02 [4.79, 5.33] | 4.99 [4.82, 5.16] | +1.60% | -0.70% | +0.89% |
| PURO | 4 timers | 11.69 [9.09, 21.01] | 10.57 [8.68, 15.72] | 9.46 [9.07, 12.07] | -9.61% | -10.48% | -19.08% |
| PURO | Batch | 47.12 [46.80, 47.29] | 47.20 [46.98, 47.60] | 47.07 [46.49, 47.41] | +0.17% | -0.28% | -0.10% |
| COLI only | 4 readers | 5.41 [5.38, 5.49] | 5.33 [5.28, 5.40] | 5.32 [5.25, 5.37] | -1.45% | -0.31% | -1.76% |
| COLI only | 32 readers | 24.96 [24.93, 25.13] | 25.45 [25.11, 25.67] | 24.57 [24.39, 24.91] | +1.96% | -3.48% | -1.59% |
| COLI only | 2 writers | 4.99 [4.40, 5.21] | 4.87 [4.43, 5.11] | 4.95 [4.33, 5.28] | -2.43% | +1.74% | -0.73% |
| COLI only | 2 fields | 4.62 [4.56, 4.70] | 4.63 [4.48, 4.80] | 4.65 [4.47, 4.78] | +0.18% | +0.35% | +0.53% |
| COLI only | 4 timers | 12.08 [9.49, 20.38] | 11.92 [9.86, 17.43] | 11.12 [9.14, 14.89] | -1.29% | -6.78% | -7.98% |
| COLI only | Batch | 47.25 [47.10, 47.60] | 47.53 [47.37, 47.83] | 47.52 [47.35, 47.82] | +0.58% | -0.01% | +0.58% |

## Compiler peak RSS

Values show the median and the interquartile range in MiB. Negative changes indicate a reduction.

| Mode | Workload | Previous serial | Current serial | Current grouped | Serial change | Grouping effect | Total change |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| PURO | 4 readers | 8.49 [8.46, 8.54] | 8.41 [8.32, 8.51] | 8.48 [8.36, 8.53] | -1.01% | +0.93% | -0.09% |
| PURO | 32 readers | 16.43 [16.42, 16.50] | 16.39 [16.39, 16.56] | 16.40 [16.38, 16.54] | -0.24% | +0.05% | -0.19% |
| PURO | 2 writers | 7.83 [7.75, 7.86] | 7.80 [7.75, 7.86] | 7.75 [7.70, 7.84] | -0.40% | -0.60% | -1.00% |
| PURO | 2 fields | 8.04 [7.99, 8.05] | 8.00 [7.91, 8.06] | 7.92 [7.89, 8.06] | -0.49% | -0.98% | -1.46% |
| PURO | 4 timers | 8.55 [8.53, 8.58] | 8.38 [8.34, 8.50] | 8.48 [8.34, 8.54] | -1.92% | +1.21% | -0.73% |
| PURO | Batch | 30.80 [30.58, 31.14] | 30.99 [30.91, 31.07] | 31.03 [30.98, 31.09] | +0.63% | +0.13% | +0.76% |
| COLI only | 4 readers | 8.08 [8.03, 8.11] | 8.02 [8.00, 8.14] | 8.01 [7.99, 8.12] | -0.77% | -0.10% | -0.87% |
| COLI only | 32 readers | 16.02 [16.00, 16.06] | 16.08 [16.04, 16.19] | 16.09 [16.05, 16.18] | +0.34% | +0.10% | +0.44% |
| COLI only | 2 writers | 7.36 [7.30, 7.38] | 7.42 [7.35, 7.52] | 7.42 [7.38, 7.50] | +0.85% | +0.00% | +0.85% |
| COLI only | 2 fields | 7.59 [7.52, 7.63] | 7.69 [7.58, 7.74] | 7.59 [7.56, 7.73] | +1.23% | -1.32% | -0.10% |
| COLI only | 4 timers | 8.11 [8.03, 8.14] | 8.14 [8.06, 8.23] | 8.09 [7.99, 8.15] | +0.39% | -0.58% | -0.19% |
| COLI only | Batch | 30.53 [30.27, 30.60] | 30.47 [30.41, 30.56] | 30.55 [30.52, 30.66] | -0.20% | +0.26% | +0.05% |

## Program peak RSS

Values show the median and the interquartile range in MiB. Negative changes indicate a reduction.

| Mode | Workload | Previous serial | Current serial | Current grouped | Serial change | Grouping effect | Total change |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| PURO | 4 readers | 1.75 [1.75, 1.75] | 1.75 [1.75, 1.77] | 1.77 [1.75, 1.77] | +0.00% | +0.89% | +0.89% |
| PURO | 32 readers | 1.81 [1.81, 1.82] | 1.80 [1.80, 1.81] | 1.78 [1.78, 1.80] | -0.86% | -0.87% | -1.72% |
| PURO | 2 writers | 1.73 [1.73, 1.75] | 1.73 [1.73, 1.73] | 1.73 [1.72, 1.73] | +0.00% | +0.00% | +0.00% |
| PURO | 2 fields | 1.72 [1.70, 1.72] | 1.72 [1.72, 1.73] | 1.73 [1.73, 1.73] | +0.00% | +0.91% | +0.91% |
| PURO | 4 timers | 1.78 [1.77, 1.81] | 1.80 [1.78, 1.81] | 1.78 [1.77, 1.78] | +0.88% | -0.87% | +0.00% |
| PURO | Batch | 1.98 [1.98, 1.98] | 1.98 [1.97, 1.98] | 2.00 [2.00, 2.00] | +0.00% | +0.79% | +0.79% |
| COLI only | 4 readers | 1.78 [1.77, 1.78] | 1.77 [1.77, 1.77] | 1.75 [1.73, 1.75] | -0.88% | -0.88% | -1.75% |
| COLI only | 32 readers | 1.81 [1.81, 1.81] | 1.81 [1.80, 1.81] | 1.81 [1.80, 1.81] | +0.00% | +0.00% | +0.00% |
| COLI only | 2 writers | 1.73 [1.72, 1.73] | 1.73 [1.73, 1.75] | 1.73 [1.72, 1.73] | +0.45% | +0.00% | +0.45% |
| COLI only | 2 fields | 1.73 [1.73, 1.73] | 1.72 [1.70, 1.72] | 1.72 [1.72, 1.73] | -0.90% | +0.00% | -0.90% |
| COLI only | 4 timers | 1.80 [1.78, 1.80] | 1.78 [1.77, 1.78] | 1.77 [1.75, 1.78] | -0.87% | -0.88% | -1.74% |
| COLI only | Batch | 1.98 [1.98, 1.98] | 2.00 [1.98, 2.00] | 2.02 [2.00, 2.02] | +0.79% | +0.78% | +1.57% |
