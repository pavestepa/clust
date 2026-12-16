# Checked loops and interprocedural COLI

16 December 2026 · macOS 26.6.2 arm64 · Apple Clang 21.0.0 · rustc 1.100.0

[Reproduce](../../../puro-study/README.md#test-the-current-compiler) · [Raw timings](timings.json) · [Validation and additional cases](validation.json) · [Architecture](../../../../docs/architecture.md#checked-loop-planning)

**The manual sum gap closed on this machine.** For 1,048,576 generated records, the original compiler took 5.983 ms, the earlier isolated prototype took 3.630 ms, the working compiler took 3.181 ms and handwritten Rust took 3.341 ms. With 16 times the work, the current and Rust loops are close enough to treat as parity. Both compile to the same five hot instructions. These results cover checked arithmetic and the workloads below.

## Why the original comparison favored Rust

[Clust](../../../puro-study/fold.cl) calls `getchar` and converts the signed result to `u64`. A negative return such as EOF can produce a large unsigned value. The [manual Rust control](../../../puro-study/reference.rs) reads one byte with `read_exact` and starts in 0 through 255. Both receive the same valid input in the timings. The compiler sees different ranges. The first Clust multiply or add can genuinely overflow. A successful iteration masks the next state to 32 bits.

The earlier prototype eliminated the four-field vector through two helpers. Its loop still computed the high half of a 64-bit product with `umulh`, tested it, multiplied again and checked the addition. It also kept the pending term of a potentially overflowing reduction. The controls separate these effects.

| One-million-step diagnostic | Median ms | Interpretation |
| --- | ---: | --- |
| Earlier prototype, original source | 3.630 | Array already eliminated |
| Earlier prototype, manually accumulated in Clust | 3.792 | Removing both wrappers and the pending term alone leaves the expensive input range |
| Earlier prototype, initial cast through a byte | 3.281 | Narrows the entry range but changes EOF behavior. Valid-input diagnostic only |
| Manual Rust with the same signed input conversion | 3.552 | Its loop also retains the high multiply |
| Current compiler, manually accumulated in Clust | 3.077 | The transformation also applies to scalar source |
| Current compiler, original source | 3.181 | Preserves first-iteration overflow and cleanup |

The [range analysis](../../../../compiler/core/src/puro/ranges.rs) traces the first iteration with unconstrained inputs. It compares that trace with one started from successful backedge bounds. When checked operations become provably safe, it can peel the original guard and body. LLVM can infer the narrower steady state with ordinary checked operations. The first iteration retains the original fault path. The hot instruction sequence is `madd w`, `adds x`, `b.hs`, `subs`, `b.ne` in both the current sum and byte-input Rust. The accumulator still has a machine overflow check.

Separately, [streaming](../../../../compiler/core/src/puro/regions/stream.rs) can use one checked scalar when every prefix fits. Here the bound is `19 + 1048576 × (2^32 − 1) = 4503599626321939`, within `u64`. An inconclusive bound retains the pending term so the helper reports an overflow only at the original observation. The planner uses loop structure and value ranges. It has no rule for these function names, input API, generator or constants.

## Runtime and memory

Medians across two series of 36 executions per variant. Each series rotates the order with its own seed. Time includes startup, input, output and exit. Peak RSS is for the process. Rust byte uses the original Rust input API. Rust C uses the same signed input conversion as Clust. Both Rust versions accumulate manually. The previous column uses the [isolated patch](../../../puro-study/prototype.patch) on `054240b`. The current column uses default PURO.

| Workload | Previous ms | Current ms | Rust byte ms | Rust C ms | Current / Rust byte peak RSS, MiB | Paired current / Rust byte time, median [interval] |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Projected sum, 1,048,576 steps | 3.630 | 3.181 | 3.341 | 3.552 | 1.34 / 1.53 | 0.929 [0.911, 0.953] |
| Projected sum, 16,777,216 steps | 26.238 | 16.837 | 17.071 | 22.200 | 1.33 / 1.52 | 0.988 [0.983, 0.997] |
| Sum of residues, 4,194,304 steps | 4.788 | 3.889 | 4.019 | 5.121 | 1.33 / 1.53 | 0.969 [0.960, 0.978] |
| Scalar XOR digest, 8,388,608 steps | 14.983 | 5.167 | 5.581 | 15.082 | 1.33 / 1.53 | 0.918 [0.903, 0.936] |

Time ratios use the [median of within-round ratios](../../../puro-study/summarize.py) and a nominal 95% sign interval over the pooled 72 pairs. Ratios of column medians differ. Samples on one system can be correlated. In the first long series the medians were 17.104 and 17.154 ms. In the second they were 16.664 and 17.017 ms. The small gap is sensitive to scheduling. For the original short program, `054240b` had a peak RSS of 35.45 MiB. The prototype was already down to 1.34 MiB.

### What transferred to other loops

The [harness](../../../puro-study/ranges.py) includes an unsigned sum of residues and a running XOR digest without collections or reader functions. An AArch64 cost estimate suggests bounded unrolling to LLVM. An execution-only control removes the loop metadata attachment while retaining all LLVM instructions and overflow branches. Without this hint the residue case took 4.202 ms and the digest took 11.664 ms. With the four-way and eight-way hints, respectively, both beat their byte-input Rust control here. Peeling alone left the digest substantially slower.

The only changed checked module in the pre-existing corpus was [lcg.cl](../../../bench/lcg.cl). Its LLVM diff consists of a four-way unroll attachment and the two metadata definitions. Clang combined four affine steps into one multiply-add and subtracted four per branch. Over one billion steps the baseline took 771.901 ms, the current compiler 191.654 ms and [Rust](../../../bench/lcg.rs) 770.885 ms. The [validation script](../../../puro-study/verify_ranges.py) checked the observed high byte against independent modular exponentiation for every run. Only the high byte is observable in this existing benchmark. All runs returned 158. Median peak RSS was 1.31 MiB for Clust and 1.44 MiB for Rust. Nine timed runs per variant follow one warm-up.

## Compilation cost

The [benchmark](../../../puro-study/ranges.py) measured ten standalone builds per source and variant with existing dependencies, deleting the output before each invocation. Clust uses `--release --overflow-checks=on` and Clang -O3. Rust uses opt-level 3, checked overflow and one code generation unit. The build figures include linking. Compiler RSS is the peak reported by `wait4` for the invocation. It does not sum concurrent child processes.

| Case | Previous ms | Current ms | Rust byte ms | Current / Rust byte build RSS, MiB |
| --- | ---: | ---: | ---: | ---: |
| Projected sum | 70.04 | 69.31 | 82.36 | 39.17 / 94.78 |
| Long sum | 70.82 | 70.66 | 82.19 | 39.22 / 94.59 |
| Residues | 69.06 | 69.19 | 82.82 | 39.11 / 94.39 |
| Digest | 45.82 | 51.67 | 83.10 | 38.98 / 94.56 |

The digest costs 5.85 ms more to build than with the prototype. All four standalone build medians meet the 1.5× Rust target here. Larger builds require separate measurement.

With PURO disabled on both compilers, the [COLI control](../../../puro-study/verify_ranges.py) timed twelve emissions per variant. The LLVM output was byte-identical across old and new builds. The `result loans` column sums the same named subphase across checker passes. Wall time includes CLI startup and LLVM output capture.

| Input | Result loans before / after, ms | Full emit before / after, ms |
| --- | ---: | ---: |
| 256 chained wrappers | 1.438 / 0.773 | 45.468 / 44.791 |
| 512 independent scalar functions | 1.963 / 1.618 | 198.326 / 198.311 |

## Correctness and limits

- The [call graph tests](../../../../compiler/core/src/mir/calls.rs) compare component solving and boolean reachability with transitive closure on all 65,536 directed four-node graphs. A 16,384-node chain uses one transfer per function with zero recursive rounds. Recursive return origins still have a 512-round budget within each component.
- The previous compiler rejected the [512-helper control](../puro-study/scale.json) with E0395. The current compiler ran both 512 and 1,024 wrappers with PURO enabled and disabled. All returned 523776. Only the optimized versions streamed the reduction. A separate [native test](../../../../cli/tests/commands/puro_regions.rs) follows a borrowed object across 600 calls and rejects the version that escapes a local owner.
- All 256 one-byte inputs agree for the short sum across the prototype, current compiler and both Rust controls. EOF gives the same Clust exit 101, output and diagnostic as the original and prototype. Python oracles verify each timed program. The main harness recorded 200 builds and 1,584 executions, excluding warm-ups and the separate validation run.
- Prefix arithmetic matches iterative checked addition on all 16,777,216 byte seed, term and count triples. Wider checks include u128 overflow. Native tests cover zero trips, first and subsequent failures, odd tails, cleanup and invalid forwarding. Fifteen additional forwarding cases compare outputs and failures with optimization disabled and with the baseline.
- Of 68 historical programs, 60 produced LLVM and eight retained the same unsupported diagnostics in each overflow mode. All 60 wrapping modules and 59 checked modules were byte-identical, including Todo. The live HTTP service was not rebenchmarked.
- LogQuery matched the reference on a 400,000-record file and 14 edge inputs in both source shapes. Extracting a helper for each batch reduction increased baseline vector allocation requests from 11 to 1,251. Under current PURO both shapes used 11 requests. Instrumentation counts vector storage only.
- The analysis currently requires restricted readonly forwarding and simple counted cycles. It conservatively retains fallbacks for unproved bounds or effects. The measurements do not establish parity for arbitrary programs, targets, object graphs or concurrent storage policies.

## Focused regression suite

The release run passed 118 core tests and 33 native PURO command tests. This is a focused suite. Run it from the repository root with the following commands.

```sh
cargo clippy --locked -p clust-core --lib -- -D warnings
cargo test --locked --release -p clust-core --lib \
  --test borrowed_returns --test borrowed_storage --test mir_verify --test loans \
  --test ownership --test effects --test suspension --test views --test drop_plan \
  --test drop_state --test optimizations --test borrowed_destructors --test cleanup \
  --test function_values --test initialization --test var_parameters
cargo test --locked --release -p clust --test commands puro_ -- --test-threads=4
```
