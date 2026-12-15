# Interim native benchmarks, 15 December 2026

Apple Silicon, macOS 26.6.2, Apple Clang 21 and rustc 1.100.0. Local
compiler/deep-optimizations working tree on 546f8dd, including uncommitted changes.
The compiler and runtime archive were already built. Application builds use
release optimization, overflow checks off, no Cargo or Rust fallback for Clust,
direct rustc from the toolchain directory and a fresh output including linking.
Time includes process startup. A warmup pair precedes eight build pairs and
twelve execution pairs per case, alternating order. All exit codes and stdout
matched. runtime_dot reads A9Z. vec_large fills and rereads a 64 MiB vector twice,
reusing its capacity. It was measured separately after the other ten cases.

Each cell reports Clust / Rust medians. RSS is the high-water mark reported
by Darwin wait4, not allocated heap bytes or simultaneous process-tree totals.

| Case | Build ms | Build RSS MiB | Run ms | Run RSS MiB |
| --- | ---: | ---: | ---: | ---: |
| collatz | 40.82 / 62.22 | 36.47 / 88.55 | 217.39 / 217.65 | 1.31 / 1.42 |
| vec_reuse | 75.27 / 73.86 | 39.76 / 96.94 | 11.16 / 14.99 | 1.91 / 2.11 |
| vec_axpy | 83.78 / 78.29 | 40.86 / 96.10 | 51.20 / 60.99 | 1.45 / 1.62 |
| array_sum | 40.69 / 63.95 | 36.70 / 88.62 | 17.48 / 63.79 | 1.31 / 1.42 |
| point_step | 40.26 / 61.86 | 36.12 / 89.07 | 103.60 / 102.38 | 1.31 / 1.44 |
| fib | 38.72 / 61.06 | 35.94 / 85.33 | 242.17 / 260.18 | 1.31 / 1.42 |
| lcg | 39.34 / 63.72 | 35.38 / 86.96 | 754.30 / 765.55 | 1.30 / 1.42 |
| class_alloc | 39.28 / 62.42 | 33.81 / 88.77 | 1.65 / 2.06 | 1.31 / 1.42 |
| array_axpy | 85.00 / 78.11 | 41.24 / 97.45 | 51.40 / 57.95 | 1.47 / 1.67 |
| runtime_dot | 89.61 / 96.23 | 41.66 / 103.63 | 70.48 / 73.88 | 2.52 / 2.72 |
| vec_large | 77.98 / 79.07 | 39.91 / 96.86 | 51.42 / 63.29 | 67.44 / 67.64 |

Summing one median per input gives 651 vs 781 ms to build and 1572 vs
1683 ms to execute. The geometric mean of per-case Clust/Rust ratios is
0.788 for build time, 0.410 for build RSS, 0.801 for execution time and
0.919 for execution RSS. The latter is dominated by small programs.
The class_alloc loop can be optimized away. Its time mostly measures startup.
These microbenchmarks do not cover server workloads or parallel compilation.
Small timing differences may be noise.

Raw samples include warmups (round 0). See samples.csv and large/samples.csv,
with environment.txt in each directory. summary.csv excludes warmups.
Reproduce from the repository root with a new output directory.

```sh
cargo build --release --locked -p clust -p clust-runtime
export PATH="$(dirname "$(rustup which rustc)"):$PATH"
python3 performance/bench/compare.py /tmp/clust-interim
python3 performance/bench/compare.py /tmp/clust-interim/large vec_large
```
