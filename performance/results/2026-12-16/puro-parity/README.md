# PURO and Rust on five checked workloads

16 December 2026 · macOS 26.6.2 arm64 · Apple Clang 21.0.0 · rustc 1.100.0 · Python 3.9.6

**Four lower runtime medians, one inconclusive comparison.** Checked LogQuery processed 400,000 records in 19.06 ms, down from 24.35 ms with the preceding PURO compiler. The original Rust implementation took 21.88 ms. Forcing Rust's decimal parser inline reduced that to 20.14 ms. Median peak RSS was lower for Clust in all five pairs. Levenshtein took 28.373 ms versus 28.352 ms for Rust. Its paired interval includes 1.00. The data cannot establish a universal lower bound on speed or an upper bound on memory.

The end-to-end LogQuery build fell from 231.31 to 167.90 ms. All five programs passed the project's [clean and edited build limits](../../../../docs/native-compiler-checkpoints.md). LogQuery compilation still cost 41.4% more than the ordinary Rust build. There is no general compilation parity result.

[Workloads and reproduction](../../../parity/README.md) · [Raw samples](samples.json) · [Compiler scaling](scaling.json) · [Stress checks](checks.json) · [IR validation](hashes.json) · [Implementation invariants](../../../../docs/architecture.md#ownership-and-compile-time)

## Which comparison answers which question?

| Label | Meaning |
| --- | --- |
| Off | The measured Clust compiler with planning disabled. This includes the COLI and front-end changes. |
| Base | The original Clust tree at `7307abd87e08857638e10fc6d1241793ffbb3c10` with its optimizer enabled. |
| Before | The working-tree compiler preserved immediately before this experiment, including the [first sequence planner](../puro-regions/README.md). |
| PURO | The same compiler as Off with PURO enabled. |
| Rust | The checked Rust implementation for the same algorithm and inputs. |
| Rust inline | A second checked Rust control for two applications, with forced inlining of the digit pass or decimal parser. |

All modes process the same input for a given application. Base, Before, Off and PURO compile the same Clust source. Compare **PURO to Before** to assess this change and **PURO to Off** to isolate planning from improvements shared by both modes. The Rust controls measure complete implementations including their standard libraries and startup. The four algorithm kernels exercise different data access patterns. LogQuery is the application test.

## Elapsed time in milliseconds

Each value is the median ± median absolute deviation over 30 timed executions, after warm-up. Every program reads a file on stdin, computes the result and writes stdout. The warm input file is shared across modes. The runner compared all 810 timed outputs with independent answers and checked exit status for 648 timed builds including edits. It also executed each edited binary during warm-up.

| Program | Off | Base | Before | PURO | Rust | Rust inline |
| --- | --- | --- | --- | --- | --- | --- |
| Prime sieve | 20.62 ± 0.36 | 16.23 ± 0.26 | 16.29 ± 0.26 | 9.58 ± 0.17 | 11.16 ± 0.25 | — |
| Levenshtein | 27.82 ± 0.74 | 28.36 ± 0.76 | 28.38 ± 0.75 | 28.37 ± 1.10 | 28.35 ± 0.68 | — |
| Histogram | 20.33 ± 0.57 | 20.20 ± 0.40 | 20.17 ± 0.38 | 20.14 ± 0.37 | 21.20 ± 0.77 | — |
| Radix sort | 18.68 ± 0.40 | 18.83 ± 0.55 | 18.73 ± 0.27 | 17.09 ± 0.34 | 17.64 ± 0.40 | 17.67 ± 0.39 |
| LogQuery | 134.21 ± 1.75 | 103.19 ± 1.64 | 24.35 ± 0.47 | 19.06 ± 0.31 | 21.88 ± 0.50 | 20.14 ± 0.47 |

### Paired results and uncertainty

The time ratio divides the two medians. A ratio below one favors PURO. For the paired statistic, divide PURO time by the indicated Rust time in each rotation, then sort the 30 ratios. The interval spans the 10th through 21st order statistics. Under independent continuous draws, the sign-test coverage for the population median is `1 − 2 × sum(binomial(30, i), i=0..9) / 2^30`, about 95.7%. Timing samples can be correlated by thermal state and scheduling. These are descriptive per-workload intervals without a multiple-testing adjustment. The last two columns report median process peak RSS.

| Program | Rust control | Time ratio | Paired median | 95.7% interval | Faster pairs | Peak RSS, MiB | Rust RSS, MiB |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Prime sieve | rust | 0.8587 | 0.8645 | 0.8486–0.8735 | 30 | 9.000 | 9.188 |
| Levenshtein | rust | 1.0007 | 0.9993 | 0.9908–1.0200 | 15 | 1.375 | 1.547 |
| Histogram | rust | 0.9496 | 0.9678 | 0.9589–0.9751 | 29 | 1.359 | 1.500 |
| Radix sort | rust | 0.9689 | 0.9803 | 0.9649–0.9900 | 26 | 9.375 | 9.547 |
| Radix sort | rust_inline | 0.9674 | 0.9860 | 0.9657–0.9950 | 21 | 9.375 | 9.547 |
| LogQuery | rust | 0.8708 | 0.8734 | 0.8640–0.8815 | 30 | 1.609 | 1.797 |
| LogQuery | rust_inline | 0.9463 | 0.9608 | 0.9441–0.9754 | 28 | 1.609 | 1.797 |

The five ordinary Rust comparisons had 130 of 150 rounds in favor of Clust. No paired process RSS exceeded its Rust control, including the extra controls. A lower median cannot guarantee a better worst case. For example, 15 of 30 Levenshtein pairs and four radix pairs were slower. The largest observed Levenshtein pair ratio was 1.40. Raw samples are retained, including the outlier.

### What changed in each workload?

- **Sieve.** The count helper tests a byte against a needle, increments once on a match and advances once on both paths. These induction facts eliminate the checked accumulator branch. Clang emitted vector reduction instructions. Median elapsed time fell 41.2% from Before. All compiler comparisons used this same helper, which expresses the final zero count in the same form as Rust's filtered slice count.
- **Distance.** The loop-carried diagonal value and in-place row updates require sequential dependencies. Off, Before and PURO emitted byte-identical LLVM IR. The 0.07% gap between medians does not identify a compiler regression or demonstrate an improvement. The different times for identical Clust IR are a useful check on timing noise.
- **Histogram.** The length guard permits a 1,024-byte stack table. The allocation probe went from one request to zero. The change from Before was only 0.15% in runtime. Most of the advantage over Rust was already present with planning disabled.
- **Radix.** Inlining four calls exposed the power-of-two divisors. The optimized Clust module went from two variable 32-bit unsigned divisions to zero. A 2,048-byte stack table removed four scratch allocations. The input and destination vectors remain live. Runtime fell 8.7% from Before. Forcing the corresponding Rust helper inline gave similar results to ordinary Rust.
- **LogQuery.** The earlier borrowed row and streaming alert reductions remain active. New plans expose literal decimal limits, inspect an eight-byte prefix before a longer byte search and inline one call that forwards the readonly buffer. The mutable carry path can share the original function. The optimized time corresponds to 1,704 MB/s of warm-file input, compared with 1,484 MB/s for ordinary Rust and 1,612 MB/s for Rust inline. The source and corpus match the earlier checked application. The original Rust implementation uses libc search, borrowed slices and fixed-size counters.

## Program memory

Process RSS is in MiB. Vector peak bytes are the maximum live requested bytes in a separate instrumented Clust executable. No probe observed live vector storage at shutdown. Each binary size includes linked library and platform metadata.

| Program | Before requests / peak B | PURO requests / peak B | Before RSS | PURO RSS | Rust RSS | KiB PURO / Rust |
| --- | --- | --- | --- | --- | --- | --- |
| Prime sieve | 1 / 8,000,000 | 1 / 8,000,000 | 9.000 | 9.000 | 9.188 | 49.2 / 461.2 |
| Levenshtein | 2 / 24,089 | 2 / 24,089 | 1.375 | 1.375 | 1.547 | 49.2 / 461.2 |
| Histogram | 1 / 1,024 | 0 / 0 | 1.344 | 1.359 | 1.500 | 49.2 / 461.0 |
| Radix sort | 6 / 8,390,656 | 2 / 8,388,608 | 9.375 | 9.375 | 9.547 | 49.3 / 461.0 |
| LogQuery | 11 / 262,528 | 11 / 262,528 | 1.609 | 1.609 | 1.797 | 49.8 / 481.7 |

A saved allocation can leave RSS unchanged or move it by one page. For example, histogram RSS moved from 1.344 to 1.359 MiB while its vector heap traffic went to zero. The test did not attribute Rust allocator calls. A difference of roughly 0.15–0.20 MiB in total RSS may include executable pages and library startup. It does not show that PURO shrank the algorithm's working set by that amount.

## End-to-end compilation

The runner measured 12 rotated pairs of full builds and edited rebuilds after a warm-up pair per mode. Each cell reports median ± median absolute deviation in milliseconds. The first command deletes the previous output and the second builds against the freshly created output after changing the input size or the accepted maximum HTTP status. Compiler construction, input generation and test verification are outside the timer. Both commands include native optimization and linking. There is no persistent incremental cache in either command.

### Clean builds

| Program | Off | Base | Before | PURO | Rust | Rust inline |
| --- | --- | --- | --- | --- | --- | --- |
| Prime sieve | 75.47 ± 2.20 | 100.63 ± 1.71 | 97.97 ± 0.92 | 81.28 ± 2.20 | 89.53 ± 2.53 | — |
| Levenshtein | 84.16 ± 1.74 | 110.96 ± 2.70 | 106.27 ± 1.46 | 82.71 ± 1.49 | 103.97 ± 1.39 | — |
| Histogram | 67.47 ± 1.42 | 82.04 ± 1.78 | 80.22 ± 1.75 | 67.38 ± 1.81 | 78.11 ± 0.90 | — |
| Radix sort | 94.99 ± 1.46 | 121.95 ± 4.31 | 116.96 ± 1.19 | 103.47 ± 1.56 | 103.30 ± 2.00 | 102.98 ± 3.19 |
| LogQuery | 151.89 ± 2.02 | 251.49 ± 1.54 | 231.31 ± 2.56 | 167.90 ± 1.13 | 118.72 ± 2.15 | 125.47 ± 1.01 |

### Behavior-changing edits

| Program | Off | Base | Before | PURO | Rust | Rust inline |
| --- | --- | --- | --- | --- | --- | --- |
| Prime sieve | 76.79 ± 1.77 | 100.59 ± 2.59 | 98.88 ± 4.54 | 80.97 ± 3.19 | 90.35 ± 1.45 | — |
| Levenshtein | 85.98 ± 2.00 | 110.12 ± 0.93 | 106.50 ± 1.22 | 82.12 ± 0.57 | 103.66 ± 1.39 | — |
| Histogram | 69.05 ± 0.97 | 82.41 ± 0.71 | 79.24 ± 1.98 | 67.90 ± 3.00 | 77.95 ± 3.28 | — |
| Radix sort | 95.66 ± 3.45 | 119.88 ± 2.73 | 115.34 ± 0.96 | 103.10 ± 1.81 | 102.15 ± 1.67 | 106.65 ± 1.52 |
| LogQuery | 149.46 ± 2.44 | 257.40 ± 6.75 | 230.30 ± 1.69 | 169.15 ± 2.24 | 121.51 ± 4.02 | 124.19 ± 1.10 |

### The 1.50× limit

Apply the limit separately to Off and ordinary Rust for each build type. All four ratios must pass. Using the faster of the two Rust variants in each cell would preserve all verdicts.

| Program | Build / off | Build / Rust | Edit / off | Edit / Rust | Both gates | Build change vs before | Edit change vs before |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Prime sieve | 1.077 | 0.908 | 1.054 | 0.896 | pass | -17.0% | -18.1% |
| Levenshtein | 0.983 | 0.795 | 0.955 | 0.792 | pass | -22.2% | -22.9% |
| Histogram | 0.999 | 0.863 | 0.983 | 0.871 | pass | -16.0% | -14.3% |
| Radix sort | 1.089 | 1.002 | 1.078 | 1.009 | pass | -11.5% | -10.6% |
| LogQuery | 1.105 | 1.414 | 1.132 | 1.392 | pass | -27.4% | -26.6% |

### Build process RSS in MiB

| Program | Before | PURO | Rust | Before edit | PURO edit | Rust edit |
| --- | --- | --- | --- | --- | --- | --- |
| Prime sieve | 41.51 | 42.33 | 99.80 | 41.45 | 42.34 | 99.86 |
| Levenshtein | 41.54 | 41.55 | 102.44 | 41.53 | 41.54 | 102.51 |
| Histogram | 40.00 | 39.85 | 90.64 | 40.02 | 39.81 | 90.65 |
| Radix sort | 41.86 | 42.87 | 104.05 | 41.91 | 42.84 | 104.05 |
| LogQuery | 46.75 | 48.05 | 107.98 | 46.76 | 48.13 | 107.98 |

These are OS-reported process peaks. Driver and linker processes can have different lifetimes and accounting. Treat this as a process diagnostic. It does not measure concurrent memory consumption across an entire build tree.

## Why compilation took so long

The checked LogQuery build had two distinct costs. First the front end and optimizer repeatedly computed ownership facts. Then Clang optimized and linked the resulting module. The following independent experiment used 12 measurements per compiler with internal timers enabled. Columns are medians in milliseconds. Bodies and audits aggregate all contract passes. Init measures definite initialization. The PURO timer contains physical MIR verification. ABI planning is LLVM parameter planning. LLVM checks count the additional full verification immediately before emission. Internal timers overlap their parents. They cannot be added to reconstruct the build.

| Stage | IR emission | Clang | Bodies | Audits | Loans | Init | PURO | ABI planning | LLVM checks |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| profile-before | 135.07 | 91.42 | 16.50 | 11.41 | 7.00 | 10.45 | 25.22 | 5.11 | 24.75 |
| evidence | 103.19 | 90.72 | 16.62 | 11.45 | 7.01 | 10.33 | 24.93 | 5.18 | reused |
| dense | 71.75 | 92.47 | 16.55 | 11.40 | 7.03 | 0.62 | 10.30 | 0.06 | reused |
| flow | 63.97 | 90.21 | 16.67 | 11.46 | 5.48 | 0.61 | 8.55 | 0.05 | reused |
| fixed | 63.37 | 93.35 | 16.56 | 11.50 | 5.44 | 0.61 | 8.60 | 0.06 | reused |
| puro | 56.89 | 112.23 | 13.04 | 8.61 | 5.44 | 0.61 | 8.57 | 0.05 | reused |

1. **profile-before** adds diagnostic timers to Before. Physical planning already checked the rewritten graph. Backend verification repeated ownership and exit checks after the identity ABI path. The two ownership and exit checks together took 46.11 ms. LLVM exclusivity handling alone took another 6.51 ms.
2. **evidence** carries immutable verified MIR, the suspension summary and pending guard information. When no guards or ABI rewrite are required, the backend reuses the result and avoids graph copies. Rewritten or raw MIR must pass verification. IR emission fell by about 32 ms.
3. **dense** uses bit sets for definitively initialized whole locals and skips parameter-alias analysis without a candidate. Whole-local initialization fell from 10.45 to 0.62 ms. Partial moves and projected writes still use move paths.
4. **flow** uses predecessor worklists, shares reachability and narrows lifecycle effect analysis to the closure of destructor calls. The first four stages emitted identical LogQuery IR. Emission dropped from 135.07 to 63.97 ms without changing that output.
5. **fixed** includes literal arithmetic specialization, byte counting and bounded stack growth. It changes code generation. It is also the intermediate compiler for the declaration scaling test.
6. **puro** includes copy-on-write snapshots of generic tables and the final search and forwarding plans. Emission took 56.89 ms. The more specialized IR increased isolated Clang time from 91.42 to 112.23 ms. Clang now accounts for about two thirds of the measured path. Reducing PURO's 8.57 ms timer to zero would still leave most of the build time.

### What grows with the number of declarations?

The [generator](../../../bench/puro/scaling.py) constructs a family of checked scalar programs with a caller that invokes every generated function. Nine timed standalone emissions followed a warm-up. The three compilers produced identical IR at each size and the linked answers matched the number of calls. Values are milliseconds. Intermediate is the fixed stage above.

| Functions | Before | Intermediate | PURO | Bodies before | Bodies PURO |
| --- | --- | --- | --- | --- | --- |
| 16 | 5.18 ± 0.21 | 4.54 ± 0.17 | 4.52 ± 0.09 | 0.51 | 0.48 |
| 128 | 32.55 ± 0.47 | 23.82 ± 0.53 | 22.31 ± 0.52 | 4.88 | 3.31 |
| 512 | 321.72 ± 5.10 | 213.54 ± 1.35 | 189.38 ± 2.36 | 38.79 | 13.57 |

Copying most specialization state before every body had a cost even when the body needed no rollback. Independent copy-on-write tables reduced total body checking from 37.84 to 13.57 ms at 512 functions compared with Intermediate. The remaining scaling is still superlinear for this family. This experiment measures the Clust compiler in isolation. It says nothing about Rust compile speed on an equivalent 512-function project.

## Architecture decision and evidence limits

Keep COLI as the semantic authority. A graph change must invalidate the affected evidence. The compiler currently reruns full validation on transformed MIR. A future per-function cache would need versioned call contracts, dependencies on alias and cleanup facts, and invalidation through recursive groups. Start with a read-only cache experiment and require identical diagnostics, unwind traces and output before eliminating a check. Three whole-program contract passes remain visible. The final compiler spent 8.02, 9.99 and 18.65 ms on them. A separate experiment should compare fine-grained invalidation with the current full-pass baseline after edits to one function, a generic constraint and a destructor.

The [Rust MIR dataflow guide](https://rustc-dev-guide.rust-lang.org/mir/dataflow.html) supplies the comparison model for joins and transfer functions. LLVM's [analysis invalidation model](https://llvm.org/docs/NewPassManager.html) motivated explicit evidence lifetime. LLVM's [language reference](https://llvm.org/docs/LangRef.html) describes intrinsic contracts. The [memchr contract](https://www.man7.org/linux/man-pages/man3/memchr.3.html) justifies the hit interval only after a non-null result on the initialized range. The proofs and timing measurements here are specific to Clust.

[Additional stress testing](../../../bench/puro/check_regions.py) compared Python output with both modes under checked and wrapping arithmetic. All 8,192 cases passed in each of four variants, both normally and with AddressSanitizer. Each variant exercised the same 8,192 cases, including empty arrays, short tails, positions in each byte lane, repeated matches and offsets beyond the end. The checker verifies actual sanitizer instrumentation. The stress run is separate from the timed benchmark.

This is a single macOS arm64 host. CPU model and affinity were unavailable. The workload set mixes one application and four numerical kernels. It does not establish parity for arbitrary Rust algorithms, larger projects, network traffic, alternate processors, sustained concurrent load, allocator failure or the latency tail. The optimization rules were developed using these workloads. An independent holdout suite is still needed to estimate generalization.

## Regression coverage

The [corpus checker](../../../bench/puro/corpus.py) compiled 59 Clust entries from the examples and benchmarks with Rust fallback disabled. It included the new stress program. [Results by source](corpus.json) show identical outcomes with and without planning. Of the 59 programs, 51 produced native IR. Off matched Before with planning disabled byte for byte for those 51. The debug and release builds of the current compiler also agreed. PURO changed the IR of five entries versus Off. This is coverage of emission, not a speedup count. Each of the remaining eight programs returned the same final diagnostic under every tested mode.

| Direct LLVM limitation | Example directories |
| --- | --- |
| Vector elements require cleanup | `clust_animals`, `clust_continuations_resources`, `clust_iteration`, `owned_buffer` |
| Managed class storage inside an aggregate | `clust_weak_identity` |
| Unsupported native aggregate element | `file_read`, `file_write` |
| Child suspension needs a nested continuation frame | `tcp_echo` |

The release workspace checks passed 488 tests across the CLI, core, runtime, semantic layer, frontend and language server. A normally ignored arithmetic probe was run explicitly after correcting its fixture to use the same local mutation as handwritten Rust. It passed and uses the bootstrap Rust emitter. It is excluded from all native measurements. Four loopback tests were rerun separately and failed. Both runtime tests reported `PermissionDenied` while binding the listener. The CLI echo process produced no port and the cancellation program returned its listen-failure code. This environment cannot validate live TCP. The debug compiler's whole-local initialization cross-check also ran over the four new workloads and four LogQuery sources. Its optimized IR matched the release compiler on each.

## Reproduction and version identity

The base revision, tool versions, per-source hashes, compiler binary hashes, IR hashes and samples are in [samples.json](samples.json). The development snapshots are identified by their hashes. Rebuilding only the current source reproduces Off, PURO and both Rust controls, without the archived stages. After timing, a lint cleanup removed an explicit unit expression from the arithmetic heuristic and a separate bootstrap test fixture was corrected. The rebuilt compiler emitted byte-identical IR for the ten measured Clust mode and workload combinations and the three scaling cases, recorded in [hashes.json](hashes.json). Program timings and compiler timings are from the measured executable.

```sh
cargo build --offline --locked --release -p clust --bin clust
python3 -B performance/parity/run.py --builds 12 --runs 30
python3 -B performance/bench/puro/scaling.py
python3 -B performance/bench/puro/check_regions.py --asan
cargo build --offline --locked -p clust --bin clust
python3 -B performance/bench/puro/corpus.py --debug
```

With the archived executables present, the historical run used the additional options below.

```sh
python3 -B performance/parity/run.py --builds 12 --runs 30 \
  --base target/logquery/previous/target/release/clust \
  --before target/parity/before --stages target/parity
python3 -B performance/bench/puro/corpus.py --debug --before target/parity/before
python3 -B performance/bench/puro/scaling.py --before target/parity/before \
  --intermediate target/parity/fixed
```
