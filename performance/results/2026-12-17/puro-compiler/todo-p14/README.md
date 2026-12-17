# Todo PostgreSQL with and without P14

18 December 2026 · Apple Silicon · PostgreSQL 16.15 · [Compiler experiment](../../../../../docs/native-compiler-checkpoints.md)

**For this workload keep P9 + P10 + P11 enabled directly.** P14 emitted identical code and added about 5 ms to LLVM generation. The full async build showed no reliable speed change. The direct triple also used less compiler RSS than the P14 launcher. With a strict two-rule budget, P14 saved compiler RSS relative to the fixed P9 + P10 pair.

**At 1,024 connections the native PURO server without P14 used 42% less peak RSS than Rust Hyper.** It served 5.4% more requests per second in paired rounds. Native COLI only achieved similar throughput and memory use. The measurements support the native server architecture. They do not establish an independent end-to-end speedup from enabling PURO on this workload.

The three PostgreSQL series covered **21,393,648 measured requests** in 442 samples, excluding warm-up and smoke tests. Every response passed validation. A further 400 measurements cover LLVM emission and application builds.

## Longer run with separate executables

Each of ten rounds rotated five single-server builds. Each sample used 1,024 persistent HTTP connections, 16 PostgreSQL sessions and 32,768 measured CRUD cycles, or 229,376 requests. This gives eight times the work per sample of the standard sweep. Timing includes database operations. RSS and CPU are for the server process only.

| Server | Requests/s | p50 ms | p99 ms | Peak RSS MiB | Server CPU ms per sample |
| --- | ---: | ---: | ---: | ---: | ---: |
| Rust Hyper + Serde | 83,371 | 11.89 | 19.26 | 50.16 | 2,699 |
| Rust Hyper + ARM64 JSON | 83,608 | 11.71 | 22.39 | 53.83 | 2,663 |
| Native COLI only | 86,741 | 11.34 | 18.88 | 29.02 | 2,598 |
| Native PURO without P14 | 88,387 | 11.17 | 19.09 | 28.98 | 2,568 |
| Native PURO with P14 | 88,510 | 11.15 | 17.19 | 28.98 | 2,587 |

- Against Hyper, PURO without P14 gained 5.41% in paired throughput (interval +3.44% to +7.85%) and reduced server CPU time by 4.60%. The p99 interval included zero.
- Against COLI only, the paired throughput change was −0.96% (−2.97% to +3.78%). Comparing independent medians alone would suggest the opposite ordering.
- The P14 and direct PURO executable hashes both start with `ba1b505336ed`. Their paired throughput interval was −4.58% to +8.18%. The observed p99 difference also varied across rounds and cannot be attributed to P14.
- Assembly in this test implements the JSON codec under Hyper. The [sequential comparison](#sequential-http-control) also measures handwritten HTTP routing and framing.

## What P14 can change

The [P13 experiment](../p13/README.md) composes three compiler optimizations. P9 shortens selected lifetimes, P10 shares physical graphs and P11 reuses planning inputs. Here **PURO without P14** runs the prebuilt P9 + P10 + P11 compiler directly. COLI only uses the same compiler with `CLUST_PURO=off` for the application. This removes one source of confounding when comparing the application modes.

The [frozen P14 launcher](../p14/README.md) scans the source, chooses at most two rules and executes the selected compiler. It picked P10 + P11 on both Todo inputs. For an equal two-rule budget the fixed comparison is P9 + P10, labeled `pair`. The `direct` control invokes P10 + P11 without paying for selection. The sequential Todo source was a P14 calibration example. Treat this as a deployment cost check on a familiar workload.

All three PURO builds produced the same executable within each workload. The [standard Cargo artifacts](artifacts.json) also matched byte for byte except for timestamps inside the two static archives. The verifier parses each archive header and compares everything outside the timestamp fields. COLI and PURO had distinct binaries. Differences between runs of the identical PURO executable provide a control for measurement noise.

## Compiler cost

**Generating LLVM IR for the async HTTP and JSON code** took 52.10 ms with the direct triple. P14 took 57.39 ms. Calling its chosen compiler directly took 51.75 ms. The extra 5.64 ms includes shell startup, source scanning, selection and dispatch. The selector adds a separate invocation for each input.

| Clust compiler and target | Async ms | Async peak MiB | Sequential ms | Sequential peak MiB |
| --- | ---: | ---: | ---: | ---: |
| Original Rust implementation of Clust, PURO | 46.44 | 20.98 | 58.38 | 24.17 |
| Clust C8, PURO | 65.21 | 24.22 | 104.21 | 29.09 |
| Rounded P8, PURO | 53.00 | 24.09 | 79.85 | 28.98 |
| P9 + P10, PURO | 53.24 | 23.48 | 80.23 | 27.55 |
| P10 + P11, PURO | 51.75 | 22.28 | 78.49 | 26.08 |
| P9 + P10 + P11, COLI only | 50.96 | 21.43 | 76.68 | 25.20 |
| P9 + P10 + P11, PURO | 52.10 | 21.67 | 78.08 | 25.45 |
| P14 selecting P10 + P11, PURO | 57.39 | 22.34 | 83.88 | 26.14 |

Relative to the fixed **pair**, P14 reduced async compiler RSS by 4.92% and increased elapsed time by 8.71% in paired rounds. Relative to the **triple**, RSS rose 2.66% and time rose 10.12%. The separate allocation probe gives 10,531,857 live bytes for P10 + P11 and 10,512,098 for both P9 + P10 and the triple on the async source. Tracked live bytes and process RSS can rank plans differently. The ranking criterion in P14 was peak tracked payload.

**Building one server with dependencies ready** includes code generation, optimization and linking. On the async workload the Rust server adapter and link step dominate. The median paired time change from the triple to P14 was +0.17% with an interval of −2.52% to +1.76%. The difference between the two independent medians in the table has the opposite sign. Neither estimate supports a build speedup from P14.

| Server | Async ms | Async peak MiB | Async CPU ms | Sequential ms | Sequential peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Rust Hyper | 628.95 | 260.34 | 3,636 | 512.08 | 236.86 |
| ARM64 control | 666.68 | 260.62 | 3,713 | 43.31 | 34.29 |
| COLI only | 504.88 | 170.70 | 1,327 | 302.22 | 57.23 |
| PURO without P14 | 512.00 | 171.23 | 1,339 | 311.39 | 58.63 |
| PURO with P14 | 508.22 | 172.20 | 1,332 | 324.90 | 58.56 |
| PURO with fixed P9 + P10 | 516.38 | 172.09 | 1,345 | 311.52 | 58.64 |

The async ARM64 build compiles a handwritten JSON codec and its Hyper server. The sequential ARM64 build assembles and links a handwritten HTTP handler with the same C transport and PostgreSQL adapter as Clust. The Rust implementation of the Clust compiler in the first table and the Rust Hyper server in the second measure different tasks.

## Standard concurrent benchmark

The [existing benchmark](../../../../todo/README.md#concurrent-postgresql-benchmark) builds a host executable with Hyper, Axum and three codec controls, plus a native executable with both Clust modes. This sweep uses these original executables and the original load generator. Eight rounds cover 4,096 CRUD cycles per sample. Each client at the highest concurrency issues 28 measured requests. Values are median requests per second.

| Server | 1 | 16 | 64 | 256 | 1,024 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Rust Hyper | 17,371 | 90,445 | 93,189 | 85,416 | 89,643 |
| Hyper + ARM64 JSON | 17,247 | 92,687 | 93,876 | 92,780 | 91,412 |
| Native COLI only | 17,352 | 92,376 | 97,437 | 95,480 | 95,004 |
| Native PURO without P14 | 16,987 | 94,214 | 92,557 | 95,420 | 93,534 |
| Native PURO with P14 | 17,388 | 92,933 | 90,578 | 96,419 | 92,532 |

At 1,024 clients the native COLI and PURO processes peaked at 29.03 and 29.08 MiB respectively. Hyper used 53.38 MiB. Running just the Clust PURO codec under Hyper used 53.34 MiB. The large memory difference follows the server architecture. Switching on PURO alone did not reproduce it. [All controls](runtime.csv) include Axum, hosted COLI and hosted PURO.

## Sequential HTTP control

One persistent client, one blocking PostgreSQL connection, 82 warm-up and 10,414 measured requests per sample. The [shared C adapter](../../../../todo/postgres.c) uses a session-local table and PostgreSQL constructs JSON. Compare rows only within this table. The async test has different SQL, concurrency and JSON work.

| Server | Requests/s | p99 µs | Peak RSS MiB |
| --- | ---: | ---: | ---: |
| Rust Hyper | 16,102.5 | 85.48 | 22.40 |
| Handwritten ARM64 HTTP | 17,154.5 | 82.46 | 20.34 |
| COLI only | 17,310.0 | 79.17 | 21.34 |
| PURO without P14 | 17,012.5 | 85.23 | 21.35 |
| PURO with P14 | 17,072.0 | 85.10 | 21.34 |
| PURO with fixed P9 + P10 | 17,405.5 | 81.33 | 21.33 |

## Measurement and verification

- macOS 26.6.2 arm64, rustc 1.100.0, Apple Clang 21.0.0, PostgreSQL 16.15. The disposable cluster used loopback TCP with SCRAM authentication, 128 MB shared buffers, `fsync`, `synchronous_commit` and `full_page_writes` enabled. Earlier Unix socket results used a different transport and authentication configuration. No earlier measurements enter these tables.
- Each concurrent sample starts a new server and a separate load generator. The database pool has 16 connections. Each HTTP connection runs one warm-up cycle before a common start. Each cycle inserts a row, reads it, updates its flag and title, reads it again, deletes it and checks for a missing row. The client checks status, content type and response bytes. The table must end empty. The native server uses kqueue, the Clust runtime and a Rust adapter with Clust HTTP and JSON code. Hyper uses Tokio and Serde. Both use the same Rust libpq query code.
- The [single-server builder](../../../../puro-compiler/todo_pg_compile.py) copies the original sources into scratch space, removes the load generator and unused dispatch branches and keeps the selected server path. Each warm-up binary passed 896 measured requests against PostgreSQL before the longer test. The standard concurrent benchmark uses the original multi-mode programs. The long test runs the separately built single-server programs.
- All build timings use release optimization, overflow checks and prebuilt dependencies. Cargo builds dependencies offline. Rust uses 16 codegen units. Clang uses `-O3`. The timing excludes dependency builds, C adapter preparation, source assembly, harness file copies and checksums. Each measured application is rebuilt from source. Wall time sums measured tool invocations. CPU time sums user and system time and can exceed wall time. Peak RSS is the largest Darwin `wait4` reading among stages, without summing concurrently resident processes. Server RSS excludes PostgreSQL and the load generator.
- Compiler measurements include one discarded warm-up per arm and 16 emission rounds or 12 build rounds. The sweep has eight rounds, the single-client control twelve, and the longer test ten. Orders rotate to balance positions. Tables report separate medians including the median of sample p99 values. [Paired comparisons](paired.csv) use the median of within-round ratios and distribution-free order statistic intervals with nominal coverage of at least 95% under independent rounds. Shared machine load and serial correlation limit inference. Intervals are descriptive and have no multiple-comparison correction.
- [Compilation samples](compilation.json), [build summary](compilation.csv), [sweep](concurrent.json), [long run](stress.json) and [sequential samples](sequential.json) retain the per-round observations. Individual compressed latency traces stay in the local build directory with SHA-256 digests in the records.

## Reproduction

The summary check runs from the project root without a running database.

```sh
python3 -B performance/puro-compiler/todo_pg_verify.py
```

For a new measurement, use the [P14 prerequisites](../p14/README.md#reproduction), the Cargo cache for both Todo crates and local PostgreSQL tools. Leave the existing model and compiler drivers in place. The runner creates a private cluster for each database command unless the [session helper](../../../../puro-compiler/todo_pg_session.py) is active. The recorded run used one helper session across the series, with a new schema per command.

```sh
lab=performance/puro-compiler
export TODO_P14_WORK="$(mktemp -d "$PWD/target/puro-compiler/todo-run.XXXXXXXX")"
export TODO_P14_RESULTS="$TODO_P14_WORK/results"
python3 -B "$lab/todo_pg_bench.py" build &&
python3 -B "$lab/todo_pg_bench.py" concurrent &&
python3 -B "$lab/todo_pg_compile.py" both &&
python3 -B "$lab/todo_pg_compile.py" stress &&
python3 -B "$lab/todo_pg_verify.py" --raw --csv
```
