# Clust and Rust native runtimes

29 December 2026 · Darwin arm64 · [Primary samples](isolated.json) · [Runner](../../../runtime/compare.py) · [Runtime guide](../../../../runtime/README.md#native-clust-runtime)

The Clust archive implements all eleven native v1/v2 entry points. With the same application objects, spawn/yield/join ran at 4.24× the Rust rate and a single yield at 1.26×. The Todo batch rate went from 2,353,385 to 2,558,823 requests/s (+8.7%). This is a local HTTP/JSON processing measurement. Live TCP, PostgreSQL and Linux execution remain open [adoption gates](../../../../docs/native-compiler-checkpoints.md#system-subset-and-runtime-port).

## Throughput

The primary run used 24 paired rounds per workload after one unmeasured warm-up per provider. All validation jobs had stopped before this run. The first provider alternated. Rates divide the workload count by the median duration. Change compares those two rates. The paired range spans the 25th to 75th percentiles of the per-round rate changes. Wins count faster Clust samples. A range crossing zero indicates mixed results. No rows were discarded.

| Workload | Rust/s | Clust/s | Change | Paired range | Clust wins |
| --- | ---: | ---: | ---: | ---: | ---: |
| Yield | 167,933,899 | 211,855,991 | +26.2% | +25.4 to +28.3% | 24/24 |
| Spawn, yield, join | 3,288,270 | 13,956,246 | +324.4% | +313.1 to +335.5% | 24/24 |
| Borrowed child | 73,741,707 | 82,586,424 | +12.0% | +10.9 to +12.6% | 24/24 |
| 1 ms timer | 797 | 884 | +11.0% | +10.9 to +11.1% | 24/24 |
| Worker round trip | 291,215 | 277,554 | -4.7% | +0.8 to +10.7% | 18/24 |
| ClustKV | 915,492 | 916,541 | +0.1% | -0.9 to +1.3% | 14/24 |
| ClustMQ | 1,747,416 | 1,755,730 | +0.5% | -0.9 to +1.1% | 14/24 |
| ClustLog | 5,112 | 5,135 | +0.4% | -1.1 to +0.5% | 14/24 |
| ClustWorld | 168,445 | 173,092 | +2.8% | +0.8 to +3.6% | 21/24 |
| Compiler graph | 57,753 | 59,308 | +2.7% | +0.7 to +6.3% | 18/24 |
| Dense table | 466,690,602 | 519,182,703 | +11.2% | +10.7 to +11.7% | 23/24 |
| Sparse table | 111,449,859 | 305,173,458 | +173.8% | +166.9 to +176.3% | 24/24 |
| Todo batch | 2,353,385 | 2,558,823 | +8.7% | +6.7 to +15.5% | 23/24 |
| Socket pair × 1 | 543,661 | 543,286 | -0.1% | -0.7 to +0.4% | 10/24 |
| Socket pair × 16 | 627,099 | 614,928 | -1.9% | -3.0 to -1.9% | 1/24 |
| Socket pair × 64 | 554,670 | 587,841 | +6.0% | +5.2 to +6.6% | 24/24 |
| Read 4 KiB | 136,058 | 136,127 | +0.1% | -3.1 to +5.4% | 11/24 |

The Todo executable produced byte-identical responses and won 23 of 24 pairs. Its median peak RSS fell from 2.52 to 2.02 MiB. At 16 local socket pairs Clust lost 23 of 24 comparisons. At 64 it won all 24. A larger run on real TCP is needed to interpret this crossover.

Worker results depend on the summary statistic. The ratio of separate median rates was down 4.7%, but Clust won 18 pairs and the median change within pairs was +6.9%. This run does not establish a stable speed advantage for either worker implementation. The cached file rate differed by only 0.1%.

### Repeatability

Two preliminary series of 12 pairs each used the same compiler, archive pair and fixture inputs. The [first run](samples.json) overlapped CLI tests and sanitizers. The [repeat](repeat.json) ran after those suites completed. Both overlapped separate LLVM validation builds. The [primary run](isolated.json) started after stopping those background builds. All three used a fresh temporary build directory. Each pair shares its application object within the run. The emitted Clust objects have different digests between builds. The output digest for all Todo requests is identical across the three runs.

The preliminary file-read changes had opposite signs. The primary table reports the isolated run, with no pooling of different load conditions. A positive change indicates greater throughput with Clust.

| Workload | First 12 pairs | Second 12 pairs | Primary 24 pairs |
| --- | ---: | ---: | ---: |
| Yield | +28.6% | +25.7% | +26.2% |
| Spawn, yield, join | +349.8% | +326.8% | +324.4% |
| Borrowed child | +13.1% | +12.7% | +12.0% |
| 1 ms timer | +11.1% | +11.1% | +11.0% |
| Worker round trip | -0.2% | +1.1% | -4.7% |
| ClustKV | -1.1% | -0.3% | +0.1% |
| ClustMQ | -0.6% | +0.3% | +0.5% |
| ClustLog | -5.1% | +1.1% | +0.4% |
| ClustWorld | +2.7% | +0.7% | +2.8% |
| Compiler graph | +3.5% | +2.5% | +2.7% |
| Dense table | +11.9% | +11.1% | +11.2% |
| Sparse table | +165.8% | +163.7% | +173.8% |
| Todo batch | +8.2% | +9.6% | +8.7% |
| Socket pair × 1 | -0.7% | -0.7% | -0.1% |
| Socket pair × 16 | -2.3% | -2.2% | -1.9% |
| Socket pair × 64 | +19.6% | +6.6% | +6.0% |
| Read 4 KiB | +7.3% | -10.1% | +0.1% |

### Scope and correctness

- [Scheduler](../../../../runtime/clust/tests/drive.c) workloads use the same C object and v2 root. Each run performs four million yields, 100,000 spawn/join cycles with one child yield each, 1.5 million nested borrowed calls with one yield, 64 sequential one-millisecond sleeps or 8,192 one-at-a-time worker requests on four threads. Timer throughput measures wake delay. Worker throughput includes handoff, allocation and result checks.
- [Kernels](../../../universality/kernels.cl) execute once per scheduler turn. Each invocation checks the result against the frozen corpus oracle. Units are complete kernel calls, including a yield. The graph is a compiler workload on a frozen input. These five rows do not measure complete applications or compiler builds.
- [Point storage](../../../runtime/table.c) links one object with the Clust table or a [thin Rust binding](../../../runtime/table.rs) to the reference PointTable. Both use non-null value pointers. Each sample has 128 passes of insertion, permuted lookup and deletion over 8,192 keys, or 3,145,728 checked operations. Dense keys fill promoted pages. Negative keys with stride 127 stay hashed. Clust reuses vacant nodes up to the high-water capacity and releases the backing storage at table destruction.
- [Todo](../../../todo/clust/main.cl) uses the in-memory router and batch transport. A temporary copy changes main to async and adds one yield at the beginning of each request loop, including the final EOF check. Both binaries receive the same object and 20,992 HTTP requests over standard streams. Warm-ups check status and JSON against the oracle. Every run must match the same response hash. Timing includes process launch, reading input and writing output.
- [Socket pairs](../../../../runtime/clust/tests/readiness.c) and [file reads](../../../runtime/file.c) use matched workloads with separate host APIs. Rust uses its [readiness example](../../../../runtime/examples/readiness_cost.rs) and [file driver](../../../runtime/file.rs). Clust uses status 9 on a v3 root. Each socket run does 32,768 one-byte wait/receive/send cycles split over the listed Unix socket pairs with an extra parked reader. Both use kqueue. Clust includes root setup in this interval and Rust creates its driver before timing. Each file run reads and checks a cached 4 KiB block 4,096 times with one worker. These rows include host and driver differences.
- The other durations use the inner workload clock. No timed loop includes a latency sample array. Use the paired spread when interpreting small differences.

## Scheduler latency

Nanoseconds per operation in the primary run, in a separate instrumented pass of up to 100,000 operations. A zero means both timestamps fell on the same clock tick. The 64-sample timer p99 is its maximum. These are scheduler observations. No end-to-end network latency was measured. The two preliminary latency passes are available in the linked raw data.

| Operation | Rust p50 | Rust p99 | Clust p50 | Clust p99 |
| --- | ---: | ---: | ---: | ---: |
| Yield | 0 | 42 | 0 | 42 |
| Spawn, yield, join | 292 | 416 | 83 | 125 |
| Borrowed child | 0 | 42 | 0 | 42 |
| 1 ms timer | 1,257,584 | 1,264,459 | 1,131,667 | 1,138,791 |
| Worker round trip | 2,875 | 7,667 | 2,458 | 7,167 |

## CPU and memory

Medians from Darwin wait4 for each complete child process, including setup and teardown. CPU is user plus system time. Peak resident memory includes code, the loader and file-backed pages. The [Clust scheduler probe](../../../../runtime/clust/tests/allocations.c) and [Rust yield test](../../../../runtime/tests/yield_allocations.rs) each check that 65,536 yields allocate no more often than one. The Clust probe also checks that no tracked owner allocations remain. They instrument different layers. Whole-process allocation counts and retained heap sizes are unmeasured.

| Workload | Rust CPU ms | Clust CPU ms | Rust peak MiB | Clust peak MiB |
| --- | ---: | ---: | ---: | ---: |
| Yield | 26.17 | 20.52 | 1.62 | 1.36 |
| Spawn, yield, join | 32.78 | 8.82 | 1.77 | 1.38 |
| Borrowed child | 22.60 | 19.86 | 1.66 | 1.36 |
| 1 ms timer | 2.67 | 2.04 | 1.64 | 1.36 |
| Worker round trip | 32.14 | 32.90 | 2.19 | 1.51 |
| ClustKV | 19.84 | 19.19 | 1.67 | 1.38 |
| ClustMQ | 11.54 | 10.96 | 1.67 | 1.39 |
| ClustLog | 7.58 | 6.77 | 5.67 | 5.39 |
| ClustWorld | 2.63 | 2.01 | 2.05 | 1.77 |
| Compiler graph | 30.28 | 28.86 | 1.78 | 1.50 |
| Dense table | 8.94 | 7.73 | 1.52 | 1.42 |
| Sparse table | 30.34 | 12.10 | 2.06 | 1.88 |
| Todo batch | 7.81 | 7.08 | 2.52 | 2.02 |
| Socket pair × 1 | 62.22 | 62.16 | 1.81 | 1.39 |
| Socket pair × 16 | 54.17 | 55.08 | 1.80 | 1.41 |
| Socket pair × 64 | 55.64 | 57.68 | 1.92 | 1.42 |
| Read 4 KiB | 33.12 | 33.12 | 1.88 | 1.41 |

## Build and size

Both links reuse the same Todo object in each round. The runtime archives are prebuilt. The compiler, Clang and linker costs are those reported for the command by wait4. The table excludes producing the archives and bootstrapping the compiler.

| Stage | Wall ms | CPU ms | Peak MiB |
| --- | ---: | ---: | ---: |
| Common Todo object | 451.39 | 446.90 | 73.55 |
| Final link with Rust | 45.28 | 100.35 | 55.32 |
| Final link with Clust | 34.39 | 75.79 | 41.62 |

| Unstripped file | Rust bytes | Clust bytes | Change |
| --- | ---: | ---: | ---: |
| Scheduler | 2,158,760 | 75,544 | -96.5% |
| Kernels | 2,159,704 | 93,008 | -95.7% |
| Point table | 1,478,600 | 73,944 | -95.0% |
| Todo | 2,192,952 | 108,440 | -95.1% |
| Socket host | 819,296 | 74,072 | -91.0% |
| File host | 875,192 | 74,040 | -91.5% |

The native archives contain 20,151,608 bytes for Rust and 61,296 bytes for Clust. Rust static libraries package standard-library objects, and these links use no explicit dead stripping. The archive size difference does not predict the memory delta. The compiler and archive digests, object hashes, fixture metadata, raw times and memory samples are in [isolated.json](isolated.json).

This comparison isolates runtime selection for the common object. It excludes the separate v3 application build cost for large fixed arrays. Release optimization of the TCP echo and range fixtures took several minutes each on this host. Both linked successfully. The regular check script limits the cost for those fixtures by compiling the release IR with Clang at `-O0`. The two runtime archives in this measurement use release optimizations. The existing bootstrap hash guard left rounded P8, P10 and P11 disabled. Application planning used A8.4 with PURO.

## Reproduction

Base commit `6a2b424` with this runtime change. Host `macOS-26.6.2-arm64-arm-64bit`, `Apple clang version 21.0.0 (clang-2100.1.1.101)`, `rustc 1.100.0 (0ef1bc386 2026-11-09)`. Run from the repository root on macOS with the Rust dependencies cached.

```sh
cargo build --locked --release -p clust -p clust-runtime
python3 -B runtime/clust/build_runtime.py
python3 -B runtime/clust/check_runtime.py --sanitizers
python3 -B performance/runtime/compare.py --rounds 24 -o target/runtime-comparison.json
```

Use `--postgres` with `TODO_DATABASE_URL` for a disposable database session with libpq and pg_config installed. The harness uses a temporary table. Both PostgreSQL variants compiled and linked with libpq. This host denied local listener creation and PostgreSQL shared memory initialization. The socket-pair echo test substitutes connection setup only. No localhost TCP or database rates were inferred.
