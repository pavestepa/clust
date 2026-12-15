# Loop and panic optimizations on macOS ARM64

Median elapsed milliseconds for 12 runs after one warm-up per binary. Lower is faster.

| Workload | Main | Optimized | Rust | Main / optimized |
| --- | ---: | ---: | ---: | ---: |
| array_sum | 145.47 | 18.91 | 66.91 | 7.69× |
| array_axpy | 132.61 | 51.95 | 58.59 | 2.55× |
| vec_axpy | 133.76 | 51.41 | 62.08 | 2.60× |
| fib | 336.89 | 255.06 | 267.10 | 1.32× |

The [baseline](baseline.csv) used a fresh build of 546f8dd in a separate batch with Python subprocess.run and captured output. The [paired runs](samples.csv) used the working tree on compiler/deep-optimizations and rustc with alternating launch order via compare.py. The Git hash in [environment.txt](environment.txt) is the parent of the uncommitted changes. Process launch overhead differs between batches. All programs used release optimization and unchecked overflow. Exit codes and stdout matched. Only array_axpy prints a checksum over the entire output.

The constant array in array_sum has a short, repeating access pattern. The unroll hint lets Apple Clang fold eight terms into a single addition of 31. This measures constant folding and loop throughput, not streaming memory bandwidth. Both AXPY updates use paired NEON loads and stores and packed additions. Fib timing ranges overlap between optimized Clust and Rust.

Reproduce the paired run from the repository root with a fresh output directory.

```sh
cargo build --offline --locked --release -p clust -p clust-runtime
python3 performance/bench/compare.py /tmp/clust-loop-comparison array_sum array_axpy vec_axpy fib
```

## Runtime inputs and read-only arrays

The runtime_dot workload reads three bytes for the first length offset, generator seed and second length offset. Each length starts at 65,536. It fills two arrays and feeds the checksum back into one element before each of 4,096 dot products. The sums use wrapping u64 arithmetic. The optimized compiler hoists stable read-only descriptors and requests eight independent scalar accumulators on AArch64. LLVM retains control over the final interleaving.

[Input comparison](runtime-dot/input-comparison.csv) in milliseconds, rotating first position, 12 timed launches per input after warm-up. The old-dot executable includes checkpoints 0–3. The new-dot executable adds the read-only array changes. The third binary uses rustc -O. All checksums matched within each row.

| Input (hex) | Before | After | Rust |
| --- | ---: | ---: | ---: |
| 000100 | 75.43 | 75.11 | 75.86 |
| 41395a | 75.64 | 75.79 | 75.97 |
| fffaff | 76.19 | 74.99 | 75.87 |

The differences are small and do not demonstrate a consistent runtime speedup. A separate [paired benchmark](runtime-dot/samples.csv) uses the input A9Z. Run it with the existing compare.py runner and the runtime_dot case.

## Compiler latency

[Build measurements](compile.csv) compare release compiler binaries immediately before and after the return analysis and verified MIR reuse changes. Both include the read-only array optimization. Each row is the median of eight alternating pairs after warm-up. Timings include process startup and linking into fresh files, with fallback disabled. LLVM IR matched byte for byte for all 11 benchmark sources in both overflow modes.

| Workload | Before (ms) | After (ms) | Time saved |
| --- | ---: | ---: | ---: |
| array_axpy | 244.35 | 179.25 | 26.6% |
| runtime_dot | 261.74 | 188.73 | 27.9% |
| vec_reuse | 212.64 | 155.14 | 27.0% |
| fib | 43.58 | 43.46 | 0.3% |
| array_sum | 47.03 | 45.53 | 3.2% |

## Checkpoint 5 follow-up — checker and MIR analysis

The baseline is the local compiler after the preceding optimization series, before
the checker and MIR changes in this round. It differs from main. Both binaries
use the same runtime archive. Shared syntax, fewer dataflow joins, direct owned
return inference and reuse of COLI validation reduce work before LLVM.

Median elapsed milliseconds across eight alternating pairs after one warmup pair.
Each column measures a separate process from startup. Build includes linking to
a fresh output. Times are cumulative and should not be added together.

| Input | Check before → after | Emit LLVM before → after | Release build before → after |
| --- | ---: | ---: | ---: |
| array_axpy | 100.29 → 30.40 | 119.64 → 37.49 | 167.69 → 87.77 |
| runtime_dot | 104.45 → 30.75 | 124.01 → 36.88 | 180.55 → 93.31 |
| vec_reuse | 87.84 → 27.40 | 102.27 → 32.74 | 146.52 → 76.62 |
| fib | 3.29 → 3.06 | 3.56 → 3.18 | 41.69 → 41.55 |
| array_sum | 4.54 → 3.21 | 5.06 → 3.68 | 42.32 → 41.53 |

[Raw samples](latency.csv) include round zero. The timed commands use release
mode with overflow checks off. Before timing, the script requires byte-identical
LLVM IR on all 11 benchmark inputs with overflow checks both on and off.
These results measure compiler latency only. The small differences on fib and
array_sum may be noise. The runtime_dot median still exceeds 90 ms.

Run from the repository root with two release binaries and matching runtime
archives next to them. Choose a new CSV path for each run.

```sh
python3 performance/bench/compare_compilers.py /path/to/before target/release/clust /tmp/clust-latency.csv
```
