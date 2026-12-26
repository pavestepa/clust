# Semantic planning on Apple Silicon

[Design](../../../../docs/semantic-planning.md) · [Checkpoints](../../../../docs/native-compiler-checkpoints.md#semantic-planning) · [Reproduction](../../../universality/README.md#semantic-planning)

## Decision

Keep S0–S6 opt-in. The largest gains come from composing independent simulation steps and recovering an existential record predicate. Mixed messages also benefit. The small-frame regression, absence of a consistent KV win, narrow coverage and higher compiler costs require further investigation before promotion. Source validation and the default application optimizer remain in place.

## Cumulative stages

The unit is relative throughput against checked default PURO at `8eb6aeb`. Above 1 favors the selected stage. Each cell is the median of 15 within-round ratios. The object contains all five exports. Links lead to the complete per-stage comparisons, including process RSS and paired intervals against each reference.

| Stage | ClustKV | ClustMQ | ClustLog | ClustWorld | Compiler graph | Object bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [S0](s0.csv) | 0.996× | 1.005× | 1.001× | 1.004× | 1.008× | 12,560 |
| [S1](s1.csv) | 0.999× | 0.995× | 1.002× | 14.852× | 1.004× | 13,400 |
| [S2](s2.csv) | 1.007× | 0.993× | 3.009× | 15.466× | 0.981× | 13,560 |
| [S3](s3.csv) | 0.998× | 1.107× | 3.005× | 15.207× | 0.990× | 13,688 |
| [S4](s4.csv) | 1.006× | 1.107× | 2.985× | 15.200× | 1.011× | 13,688 |
| [S5](s5.csv) | 1.014× | 1.096× | 2.971× | 15.135× | 0.976× | 13,688 |
| [S6](s6.csv) | 0.993× | 1.100× | 3.011× | 30.861× | 0.976× | 13,584 |

S0 generated the exact reference LLVM IR. S4 and S5 also generated identical IR to each other on this module. Timing changes between identical implementations show the scale of run-to-run variation. Avoid dividing medians from different series to attribute gains to individual rules.

## Final comparison

Median microseconds per invocation. Smaller times are better. The last two columns report paired throughput ratios and 95% bootstrap intervals relative to PURO. They can differ from the ratio of the two medians.

| Workload | S6 | PURO | Rust | C++ | ARM64 | Paired S6 / PURO | 95% interval |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| ClustKV | 1.335 | 1.318 | 0.973 | 0.844 | 0.891 | 0.993× | 0.979–0.999 |
| ClustMQ | 0.531 | 0.591 | 1.696 | 0.565 | 0.443 | 1.100× | 1.093–1.112 |
| ClustLog | 182.806 | 547.494 | 180.631 | 171.284 | 148.262 | 3.011× | 2.953–3.062 |
| ClustWorld | 5.230 | 165.747 | 145.259 | 127.999 | 129.903 | 30.861× | 29.194–31.932 |
| Compiler graph | 16.598 | 16.028 | 12.362 | 9.813 | 8.886 | 0.976× | 0.966–0.985 |

### Interpretation

- **ClustWorld** advances 131,072 independent entities for 32 ticks. The original controls execute the ticks. S1 composes them into one weighted pass after the copy. S6 emits two UDOT instructions in the inner loop. The original ARM64 row measures a different algorithm. The matched implementation below isolates the scheduling question.
- **ClustLog** scans 4 MiB for records with at least one match. S2 permits searching possible starts directly. The S6 ratio falls to 1.045× when false candidates are frequent. The optimized Clust time is close to Rust for the standard input. The original ARM64 implementation leads.
- **ClustMQ** selects one of four partitions in a batch of 256 frames. The S6 ratio is 1.212× for 255-byte payloads and 0.953× for seven-byte payloads. Directly branching to the scalar loop in S6 did not resolve the short-frame regression.
- **ClustKV** updates a 4,096-byte table. S4 proves the range and keeps the allocation. The large batch has a paired S6 interval of 0.893–1.023. The optimized KV body differs from the original in the ordering of two byte loads after normalizing local labels and stripping comments.
- **Compiler graph** is ordered breadth-first traversal over a frozen 2,130-node call graph. The exported ARM64 body is unchanged after the same normalization. The observed S6 slowdown has no demonstrated causal link to a change in its algorithm.

### All five implementations at each stage

Times are in microseconds per invocation. Stage links open raw observations with fixture hashes and compiler explanations.

| Stage | Workload | Clust | PURO | Rust | C++ | ARM64 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| [S0](s0.json) | ClustKV | 1.260 | 1.260 | 0.954 | 0.850 | 0.875 |
| [S0](s0.json) | ClustMQ | 0.579 | 0.582 | 1.681 | 0.562 | 0.441 |
| [S0](s0.json) | ClustLog | 537.198 | 538.173 | 180.494 | 167.361 | 148.604 |
| [S0](s0.json) | ClustWorld | 157.050 | 157.291 | 140.351 | 124.159 | 124.385 |
| [S0](s0.json) | Compiler graph | 15.855 | 15.917 | 11.713 | 9.587 | 8.824 |
| [S1](s1.json) | ClustKV | 1.268 | 1.271 | 0.956 | 0.851 | 0.879 |
| [S1](s1.json) | ClustMQ | 0.577 | 0.579 | 1.661 | 0.560 | 0.434 |
| [S1](s1.json) | ClustLog | 532.173 | 531.501 | 174.772 | 168.333 | 145.961 |
| [S1](s1.json) | ClustWorld | 10.609 | 157.086 | 138.125 | 122.059 | 127.299 |
| [S1](s1.json) | Compiler graph | 15.879 | 15.865 | 11.697 | 9.522 | 8.733 |
| [S2](s2.json) | ClustKV | 1.317 | 1.316 | 0.984 | 0.860 | 0.882 |
| [S2](s2.json) | ClustMQ | 0.599 | 0.592 | 1.703 | 0.569 | 0.447 |
| [S2](s2.json) | ClustLog | 184.589 | 553.869 | 181.543 | 169.431 | 151.634 |
| [S2](s2.json) | ClustWorld | 10.540 | 164.842 | 144.839 | 128.954 | 130.301 |
| [S2](s2.json) | Compiler graph | 16.151 | 16.252 | 12.341 | 9.901 | 8.937 |
| [S3](s3.json) | ClustKV | 1.294 | 1.284 | 0.965 | 0.840 | 0.873 |
| [S3](s3.json) | ClustMQ | 0.515 | 0.570 | 1.645 | 0.551 | 0.432 |
| [S3](s3.json) | ClustLog | 176.408 | 531.040 | 174.046 | 165.620 | 145.411 |
| [S3](s3.json) | ClustWorld | 10.364 | 159.086 | 140.452 | 122.931 | 127.333 |
| [S3](s3.json) | Compiler graph | 15.914 | 15.622 | 11.773 | 9.637 | 8.665 |
| [S4](s4.json) | ClustKV | 1.290 | 1.301 | 0.968 | 0.844 | 0.875 |
| [S4](s4.json) | ClustMQ | 0.519 | 0.571 | 1.650 | 0.560 | 0.433 |
| [S4](s4.json) | ClustLog | 176.753 | 534.483 | 174.378 | 165.781 | 145.268 |
| [S4](s4.json) | ClustWorld | 10.409 | 158.697 | 140.039 | 124.555 | 126.305 |
| [S4](s4.json) | Compiler graph | 15.587 | 15.836 | 11.938 | 9.578 | 8.751 |
| [S5](s5.json) | ClustKV | 1.270 | 1.280 | 0.963 | 0.832 | 0.899 |
| [S5](s5.json) | ClustMQ | 0.516 | 0.566 | 1.642 | 0.550 | 0.432 |
| [S5](s5.json) | ClustLog | 176.406 | 524.596 | 173.624 | 165.643 | 145.280 |
| [S5](s5.json) | ClustWorld | 10.306 | 156.610 | 138.803 | 122.136 | 123.021 |
| [S5](s5.json) | Compiler graph | 15.984 | 15.695 | 11.704 | 9.353 | 8.603 |
| [S6](s6.json) | ClustKV | 1.335 | 1.318 | 0.973 | 0.844 | 0.891 |
| [S6](s6.json) | ClustMQ | 0.531 | 0.591 | 1.696 | 0.565 | 0.443 |
| [S6](s6.json) | ClustLog | 182.806 | 547.494 | 180.631 | 171.284 | 148.262 |
| [S6](s6.json) | ClustWorld | 5.230 | 165.747 | 145.259 | 127.999 | 129.903 |
| [S6](s6.json) | Compiler graph | 16.598 | 16.028 | 12.362 | 9.813 | 8.886 |

## Repeated aggregate stress case

The ordinary five programs contain no repeated table sum. The [additional program](../../../universality/incremental.cl) updates a private 4,096-byte table 1,024 times, requesting its sum after every write. The S4 code scans the table each time. S5 replaces each scan with a maintained total. An independent Rust oracle recomputes every sum and checks overwritten keys, zero updates, incomplete frames and extreme bytes.

| Series | S4 µs | Candidate µs | Ratio of medians |
| --- | ---: | ---: | ---: |
| [S5](s5.json) | 78.45931 | 0.86569 | 90.63× |
| [S6](s6.json) | 80.58138 | 0.8958 | 89.95× |

This diagnostic uses 12 rounds with alternating order and different repetition counts. It is separate from the five-way study and is not an estimate of ClustKV speedup.

## Same algorithm in handwritten ARM64

This separate control replaces only the selected World loop with the [handwritten inner routine](../../../universality/semantic_world.s). It keeps the Clust wrapper, input copy, allocation, length guard, fallback, result and cleanup. The reference has an external call boundary. Inlining and code placement may affect the comparison. Each row uses 20 measured rotating rounds after warm-up. Both versions use two unsigned byte dot products per group of 16 lanes.

| Entities | S6 µs | ARM64 µs | Paired S6 / ARM64 | 95% interval |
| --- | ---: | ---: | ---: | ---: |
| 131,072 | 5.547 | 5.387 | 0.969× | 0.964–0.972 |
| 131,073 | 5.573 | 5.430 | 0.980× | 0.969–0.990 |

For 131,072 entities the paired throughput is 3.1% below the matched ARM64 routine. The 30.86× result against PURO primarily reflects the algorithm change. The matched comparison has its own timing series, so use its S6 time when comparing the two loop implementations.

[Raw paired observations, generated code comparison and fault probes](same-schedule.json)

## Compiler costs

The first pair of columns covers the five-function study module. The [release CLI check](semantic-compile.json) rotates nine configurations for 18 rounds, excluding the warm-up. Each run must reproduce the exact measured IR for the respective stage. Wall time includes startup through LLVM emission. It excludes hashing, Clang and linking.

The last pair covers a [full compiler self-emission](semantic-self.json) using the same staged input in every configuration. All nine IR digests matched. Each configuration ran once while other integration tests were active. The times and resident sizes in these two columns are diagnostic observations. They cannot establish a regression threshold or a ranking.

| Compiler | Module ms | Module RSS MiB | Self-emission s | Self RSS MiB |
| --- | ---: | ---: | ---: | ---: |
| Frozen PURO | 29.775 | 17.922 | 20.69 | 1984.3 |
| Branch default | 30.51 | 19.953 | 20.66 | 2335.2 |
| S0 | 30.35 | 19.945 | 21.57 | 2039.3 |
| S1 | 30.453 | 20.0 | 21.92 | 2302.3 |
| S2 | 30.694 | 19.945 | 21.25 | 2175.9 |
| S3 | 30.617 | 19.938 | 20.82 | 2326.3 |
| S4 | 30.656 | 20.047 | 20.89 | 2181.2 |
| S5 | 30.438 | 20.031 | 21.09 | 2320.3 |
| S6 | 30.44 | 19.969 | 20.28 | 2325.8 |

On the five-kernel module the relative throughput interval for S6 versus the branch default spans 0.991–1.001. S6 adds 1,024 bytes to the application object relative to S0, about 8.2%.

The frozen binary uses rounded P8, P9, P10 and P11. The branch bootstrap sees a changed compiler module and keeps P8 and P9. The pinned rewrites were not reauthorized. This affects the compiler executable independently of the experimental selector. Use the branch default as the control for the cost of enabling S0–S6. The [end-to-end build budget](../../../../docs/native-compiler-checkpoints.md#build-time-and-code-size-budget) still needs clean and incremental builds with matched Rust references.

## Correctness and scope

- The cross-language series uses the [existing contracts](../../../universality/README.md#contracts). Every stage reuses the same four control binaries, the same Rust process boundary and the same inputs. A separate program model checks 1,040 cases per binary before timing. Each measured result is checked. Five primary series of 15 rounds and five distribution tests of 10 rounds across five implementations give 625 observations per stage and 4,375 in total.
- The frozen compiler SHA-256 matches the archived T1–T4 binary. For the stage series the frozen CLI emitted compiler IR and Clang built a development driver at `-O0`. The applications used checked release IR with Apple Clang 21 at `-O3 -mcpu=native`. Rust 1.100 used native CPU, level 3 and checked arithmetic. The C++20 and ARM64 implementations use unsigned machine arithmetic on bounded inputs. The release compiler subsequently reproduced all seven stage IR hashes. The base revision in each stage JSON is the parent before committing the measured change and its data together.
- The [additional controls](../../../universality/semantic_controls.py) checked 700 variant observations. They include five different trip counts, all 65,536 position and velocity byte pairs in one aggregate input, a different literal and delimiter, and repeated table construction. The matched ARM64 routine, release S6 and a diagnostic threshold of 256 entities each passed the 1,040 model cases. The lowered threshold exercises both sides of the World guard without an enormous allocation.
- The fault probes compare normal allocation, first allocation failure, persistent failure and failure after partial growth where reachable. The World, KV and repeated sum cases produced identical requests, cleanup traces, exit status and diagnostic hashes with the selector off and with S6.
- [Ordinary-source replay](parity.json) checked 68 existing programs. The 64 accepted inputs emitted identical LLVM IR with the frozen CLI, branch default, S0 and S6. All four rejected inputs retained their diagnostics. This is compatibility evidence and also a coverage gap. No benefit was observed on these ordinary modules.
- The 194 verifier probes, ten model tests, six compiler-mode tests, CLI unit test and eight new semantic tests passed. The larger CLI command suite passed 198 of 200 including those eight. The two TCP tests also failed with the frozen compiler. The test environment denied binding a local IPv4 listener. No network performance is reported.

The five-way rankings cover synchronous kernels. They do not measure a complete service, interactive simulation or end-to-end compiler build. None of the observed speedups establish an optimum for arbitrary programs.
