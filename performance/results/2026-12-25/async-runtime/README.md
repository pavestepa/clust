# PURO async runtime and scheduling measurements

25 December 2026 · Darwin arm64 · [Plan](../../../../docs/native-compiler-checkpoints.md#puro-async-runtime-and-scheduling) · [Reproduction](../../../todo/README.md#async-runtime-and-standalone-arm64)

**R2 was the default during this study.** The native PURO Todo harness now uses
[R345c](../async-combined/README.md). R1 reuses nonblocking setup on
a live stream lease. R2 finishes a synchronous map operation without holding its single
slot through a queued callback. The [runtime contracts](../../../../docs/runtime-optimizations.md#puro-service-plans)
describe the scope of each choice. These numbers include the Rust host as well as the
PURO-compiled Clust handlers. They do not measure an automatic transformation of arbitrary
Clust tasks or a PostgreSQL speedup.

## Final comparison

Twelve rotating rounds used 1,024 concurrent Unix stream pairs and 896 measured HTTP requests
per connection. This series rebuilt all six executables from the final implementation.
R0 disables both choices, R1 enables the first, R2 enables both, and R2b also tests
direct continuation after a terminal buffered write. Each row gives the median over rounds.
[Raw samples](r2b-long.json)

| Server | Requests/s | p50 ms | p99 ms | Server peak RSS MiB | Server CPU ms per sample |
| --- | ---: | ---: | ---: | ---: | ---: |
| Clust R0 | 406,282 | 2.484 | 3.070 | 15.18 | 2278.27 |
| Clust R1 | 483,042 | 2.113 | 2.738 | 15.27 | 1923.48 |
| Clust R2 | 549,528 | 1.852 | 2.398 | 15.23 | 1694.50 |
| Clust R2b | 557,758 | 1.822 | 2.277 | 15.25 | 1670.57 |
| Tokio + Hyper + Serde | 383,361 | 2.663 | 3.230 | 36.54 | 2422.46 |
| Standalone ARM64 | 770,786 | 1.303 | 1.650 | 7.83 | 1040.37 |

| Within-round comparison | Throughput change [95% interval] | p99 change [95% interval] |
| --- | ---: | ---: |
| Clust R1 vs Clust R0 | +18.05% [+16.19%, +20.35%] | -13.87% [-16.38%, +0.23%] |
| Clust R2 vs Clust R1 | +12.16% [+11.04%, +14.89%] | -7.31% [-21.57%, -5.00%] |
| Clust R2 vs Clust R0 | +32.80% [+29.00%, +36.53%] | -18.68% [-25.96%, -14.52%] |
| Clust R2 vs Tokio + Hyper + Serde | +43.79% [+39.65%, +47.76%] | -26.69% [-27.66%, -22.43%] |
| Clust R2 vs Standalone ARM64 | -28.36% [-30.96%, -27.49%] | +45.89% [+44.35%, +49.71%] |
| Clust R2b vs Clust R2 | +0.57% [-1.94%, +2.95%] | -1.73% [-4.28%, +5.12%] |

## Measurements after each change

The original R0 was frozen before editing the runtime at revision `8a123c8`.
Each optimization stage added one native executable and kept all preceding binaries in rotation
with the same Hyper and assembly controls. The following rows are the 1,024-stream
subset. Use comparisons within a series to limit the effect of machine drift.

| Series | Rounds | Requests per stream | R0 | R1 | R2 | R2b | Hyper | ARM64 | Incremental change in throughput |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| [r0](r0.json) | 12 | 112 | 411,577 | — | — | — | 389,754 | 768,220 | Baseline |
| [r1](r1.json) | 12 | 112 | 415,793 | 500,300 | — | — | 392,822 | 778,665 | +19.75% [+18.44%, +20.13%] |
| [r2](r2.json) | 15 | 112 | 410,484 | 482,168 | 541,291 | — | 377,915 | 754,329 | +12.09% [+10.05%, +12.49%] |
| [r2-long](r2-long.json) | 10 | 896 | 420,343 | 496,896 | 558,324 | — | 394,339 | 763,147 | +12.84% [+9.70%, +18.17%] |
| [r2b](r2b.json) | 12 | 112 | 402,846 | 472,180 | 499,915 | 511,389 | 358,815 | 734,725 | +3.47% [-1.27%, +7.74%] |
| [r2b-long](r2b-long.json) | 12 | 896 | 406,282 | 483,042 | 549,528 | 557,758 | 383,361 | 770,786 | +0.57% [-1.94%, +2.95%] |

## Concurrency and limits

The [R2 sweep](r2.json) used 15 rounds. p99 values are in microseconds here.

| Streams | R2 requests/s | Hyper requests/s | ARM64 requests/s | R2 p99 | Hyper p99 | ARM64 p99 |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 108,800 | 125,850 | 146,455 | 16.25 | 15.46 | 12.50 |
| 16 | 402,439 | 411,843 | 743,657 | 77.00 | 53.17 | 29.88 |
| 64 | 577,293 | 449,051 | 858,064 | 142.08 | 247.21 | 89.88 |
| 1024 | 541,291 | 377,915 | 754,329 | 2365.42 | 3219.46 | 1588.00 |

- R2 trailed Hyper at one and 16 streams. At 16 streams the first [R1 sweep](r1.json)
  lost 1.88% in paired throughput while improving p99. Its throughput interval included
  parity on the R2 sweep. The extra queue turn in R0 and R1 retains the only map slot.
  The R2 change therefore measures both scheduling and test-store contention.
- Keep R2b experimental. In its [12-round sweep](r2b.json), throughput at 16 streams
  fell 2.45% relative to R2 and p99 at 64 streams rose 7.93%. A terminal write still
  needs a driver callback. Removing its second queue turn changes when reads resume.
- [ARM64](../../../todo/async_pg/server.s) has its own kqueue loop, partial transfer
  handling, HTTP, JSON, direct-indexed row table and response writer. It uses bounded
  IDs, canonical headers and retained escaped title bytes. It reserves a sparse static
  address range for slots and rows. RSS counts resident pages. The [Hyper server](../../../todo/async_pg/src/main.rs)
  uses a general HTTP parser, Serde and a mutex-protected map. The [native host](../../../todo/async_pg/src/native.rs)
  uses a local map and callback-based Clust driver. These differences prevent attributing
  the gap to the scheduler, ISA or compiler alone.
- The [client](../../../todo/async_pg/src/load.rs) checked **150,019,072 timed responses**
  across all six series. Every connection first completes a warm-up CRUD cycle. Each
  series also has a discarded warm-up round. One request per connection is outstanding.
  The timed window excludes socket construction and ends at the last measured response.
  CPU and RSS include server startup and teardown. No database or TCP listener is involved.
- macOS 26.6.2 arm64, rustc 1.100.0, Tokio 1.54.2 and Hyper 1.13.1. Release mode,
  checked overflow, single owner and separate client process. Compiler and executable
  hashes are in each JSON file. The two build directories produced handler LLVM that
  differed only in the source path literal and its recorded length. Keep the two
  long series separate. They use different binaries and control counts.
- Paired changes use medians of ratios and 5,000 bootstrap resamples of rounds with seed
  14791. They can differ from ratios of separately rounded medians. p99 is a median
  of per-run percentiles. The [runner](../../../todo/async_runtime.py) checks sample
  counts, order, rates and percentile ordering in report mode. The shared development
  machine and short windows limit extrapolation to sustained production traffic.

## Verification

The standalone assembly server passed tests for split frames, pipelined CRUD, escaped
title limits, slow readers and rejected inputs. Its undefined symbols were limited to
Darwin/libSystem calls. The four final native builds each passed the reply boundary check,
the ordinary socket tests and a separate 1,024-stream pipeline test. The Hyper host passed
the in-process HTTP and codec tests. All 18 Python tests passed.

The macOS runtime suite passed 37 tests with diagnostics, readiness timing and legacy
Tokio enabled. Two additional tests could not bind a loopback TCP port under the execution
policy. The standalone TCP listener was also unverified. Formatting and targeted Clippy
checks passed. The optional all-features lint required an uncached mio 1.2.5 and registry
access was unavailable. The separate Todo workspace had its locked mio 1.2.6 available.

To verify the archived series and recalculate the paired intervals from the repository root, run

```sh
python3 -B performance/todo/async_runtime.py report --output-dir performance/results/2026-12-25/async-runtime
```
