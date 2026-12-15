# Clust and Rust on macOS ARM64 · 15 December 2026

Clust baseline `bacb6fa`, Apple Clang 21.0.0, Rust 1.100.0 with LLVM 23.1.5. See [environment and source hashes](environment.txt), [all samples](samples.csv) and [inner loops](loops.txt).

## Process elapsed time

Each cell gives the median and the observed minimum–maximum in milliseconds. The ratio divides Clust time by Rust time. Below 1 favors Clust. No samples were trimmed.

| Workload | Clust ms | Rust ms | Ratio | Matched exit / stdout |
| --- | ---: | ---: | ---: | --- |
| collatz | 217.06 (215.38–238.45) | 217.33 (216.22–246.47) | 0.999 | 54 |
| point_step | 102.33 (101.39–118.73) | 102.39 (101.33–113.32) | 0.999 | 57 |
| vec_reuse | 10.59 (10.07–11.17) | 14.38 (13.76–15.56) | 0.736 | 0 / 332701564844113920 |
| vec_axpy | 133.92 (132.52–146.70) | 58.26 (57.52–62.27) | 2.298 | 7 |
| array_axpy | 134.54 (132.99–143.86) | 58.07 (57.42–61.65) | 2.317 | 0 / 1237186560 |
| array_sum | 145.41 (144.27–147.54) | 63.18 (62.60–63.50) | 2.301 | 127 |
| fib | 335.63 (324.65–364.78) | 273.31 (251.34–283.64) | 1.228 | 200 |
| lcg | 763.23 (749.27–806.09) | 771.43 (749.22–829.25) | 0.989 | 158 |
| class_alloc | 1.71 (1.58–5.63) | 1.92 (1.76–4.86) | 0.893 | 87 |


## Build and footprint

Medians across four standalone builds and twelve executions per language. RSS is each process's maximum resident set from Darwin wait4, including runtime and startup. It does not isolate heap allocation. File sizes include different startup libraries, symbol tables and linking defaults.

| Workload | Build ms C / R | Peak RSS MiB C / R | Executable KiB C / R |
| --- | ---: | ---: | ---: |
| collatz | 55.38 / 79.13 | 1.30 / 1.42 | 16.45 / 456.80 |
| point_step | 45.96 / 70.13 | 1.30 / 1.44 | 16.45 / 456.81 |
| vec_reuse | 196.48 / 81.18 | 1.91 / 2.11 | 49.17 / 461.09 |
| vec_axpy | 216.17 / 88.35 | 1.45 / 1.62 | 49.12 / 457.20 |
| array_axpy | 230.39 / 88.03 | 1.47 / 1.67 | 49.20 / 461.53 |
| array_sum | 43.33 / 71.26 | 1.30 / 1.42 | 16.45 / 456.81 |
| fib | 41.14 / 69.40 | 1.34 / 1.42 | 49.02 / 456.82 |
| lcg | 50.11 / 80.09 | 1.30 / 1.42 | 16.45 / 456.77 |
| class_alloc | 44.97 / 70.99 | 1.31 / 1.42 | 16.45 / 456.81 |

## Reading the results

- The largest gaps appear in array loops. In array_sum, Clust consumes one integer per iteration and Rust unrolls the loop four times. In array_axpy, the Clust update uses scalar loads and stores while the Rust update uses two-lane SIMD. Both programs print the sum of all 4,096 elements after 100,000 updates. The Rust function takes slices. The Clust implementation reads the next value into a local before writing to avoid overlapping borrows.
- The older vec_axpy uses Vec methods, a Rust inline-never directive and a single-element exit check. Treat it as a separate experiment. In vec_reuse both programs grow and clear a vector for 128 rounds and print a full checksum. Clust finishes sooner on this workload.
- The class_alloc loop folds to the constant 87 on both sides. This row measures mostly startup and exit. It provides no evidence about allocation throughput. The class_alloc_elidable source duplicates this workload and is excluded.
- Collatz and point_step are close on this host. Small differences are sensitive to background load, scheduling and clock changes. The processes were not pinned. These single-threaded microbenchmarks do not estimate general application or async performance. Exit codes and stdout match, but short exit codes are weak correctness checks.

## Reproduction

Run from the repository root on macOS with a fresh output directory.

```sh
cargo build --offline --locked --release -p clust -p clust-runtime
python3 performance/bench/compare.py /tmp/clust-comparison
```

The runner disables Clust's Rust fallback and uses release LLVM code generation with overflow checks off. Rust uses rustc with opt-level 3 and overflow checks off. Both use the default host target. Toolchain builds are excluded. Build measurements include linking and fresh output files with warm caches. Execution includes spawning, output and exit. Round zero warms each phase and is retained only in the raw data. Each subsequent pair alternates the first language. The array_axpy batch ran last, separately with the same settings. The assembly excerpts come from a repeat build using the same flags.
