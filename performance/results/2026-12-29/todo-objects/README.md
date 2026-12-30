# Todo with classes, services and interfaces

29 December 2026 · macOS arm64 · in-memory HTTP/1.1 · [Application and reproduction](../../../todo/objects/README.md)

At two server threads the object service delivered **1,565,130 replies/s with 0.836 ms p99**. That is 8.3% below the original Clust P0 server, 2.65 times the throughput of Hyper and 11.7% below handwritten ARM64 by the ratio of medians. At four threads the throughput differences from P0 and ARM64 were inconclusive. The two-thread configuration had lower p99 and used substantially less server CPU than four threads.

## Concurrent CRUD

[Raw socket samples](sockets.json) · [Runner](../../../todo/objects/compare.py)

One server process, 1024 preconnected Unix socket pairs, kqueue, two synchronized generator processes and 12 measured rotations after warm-up. Each run checks 229,376 responses across 32,768 cycles of create, read, complete, rename, read, delete and missing read. All twelve configurations occupy every position once. The harness checks the OS thread count before each measured run. The same machine runs both generators and the server.

| Threads | Server | Replies/s | p99 ms | Peak RSS MiB | Server CPU ms |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 | Object Clust | 742,634 | 1.742 | 14.27 | 328 |
| 1 | Clust P0 | 809,828 | 1.588 | 14.11 | 302 |
| 1 | Rust Hyper | 367,931 | 3.327 | 35.92 | 655 |
| 1 | ARM64 | 1,084,982 | 1.155 | 7.83 | 223 |
| 2 | Object Clust | 1,565,130 | 0.836 | 14.59 | 314 |
| 2 | Clust P0 | 1,706,593 | 0.769 | 14.43 | 289 |
| 2 | Rust Hyper | 590,508 | 2.118 | 35.98 | 814 |
| 2 | ARM64 | 1,772,671 | 0.703 | 7.88 | 270 |
| 4 | Object Clust | 1,621,876 | 1.007 | 14.63 | 569 |
| 4 | Clust P0 | 1,634,997 | 0.976 | 14.42 | 568 |
| 4 | Rust Hyper | 1,079,621 | 1.656 | 37.30 | 891 |
| 4 | ARM64 | 1,604,004 | 1.160 | 7.91 | 579 |

Medians across runs, with p99 computed per run. CPU and RSS cover the whole server process including warm-up. Both Clust builds use the P0 checkout c5dabd5, A8.4 and the same runtime and HTTP/JSON handler. Only the in-memory application changes. The object variant uses the shared TodoService with a native table adapter. The complete Array<Todo> application is measured separately below. Hyper uses one current-thread Tokio reactor per owner. The ARM64 implementation uses the standalone assembly server and the equal-thread launcher for multiple owners.

The median within-round throughput changes relative to P0 were −7.65% [−8.72%, −7.18%], −8.26% [−8.87%, −7.44%] and −0.86% [−3.21%, +1.90%] at 1, 2 and 4 threads. Against ARM64 at four threads the paired change was +2.48% [−0.86%, +3.45%]. These descriptive 95% intervals resample complete round pairs 10,000 times. They characterize this run only. Ratios of separate medians can differ from paired estimates.

All configurations passed cross-owner CRUD and competing deletes. The object variant also passed three-owner sparse ID and duplicate insertion checks, including a separate AddressSanitizer build of the host with C-side UBSan. No database or TCP listener participated in these timings.

## Full collection application

[Raw replay and build samples](batch.json) · [Runner](../../../todo/objects/batch.py)

The collection replay includes generated IDs, list queries and deletions. Each release executable processes 20,992 requests through standard streams. Medians cover 32 rotations after one warm-up. Timing includes process launch and file I/O. Both Clust programs and the assembly replay produced identical HTTP bytes. Every Hyper response matched the status and JSON oracle.

| Implementation | Replies/s | Peak RSS MiB |
| --- | ---: | ---: |
| Clust with Array<Todo> | 2,413,885 | 1.86 |
| Clust with 128-byte rows | 2,756,333 | 1.98 |
| ARM64 canonical replay | 2,595,234 | 1.84 |
| Hyper over Tokio standard streams | 49,339 | 4.41 |

The object application lost 12.4% by the ratio of medians. Hyper uses asynchronous standard streams with different flushing and buffering behavior. The other three use batched output. Use the socket table for server comparisons. The assembly replay accepts a narrower trusted grammar.

| Clust implementation | Vector allocation calls | Peak live vector bytes | Build ms | Build RSS MiB |
| --- | ---: | ---: | ---: | ---: |
| Objects | 40,993 | 206,509 | 358.8 | 61.95 |
| Flat | 40 | 533,760 | 335.7 | 61.02 |

The untimed vector probe counts realloc calls including initial allocations. Both variants ended with zero live vector bytes. The object application holds independent title snapshots. A separate 256-item probe observed one vector allocation per read, two per done patch, four per rename and none per delete. Another 256 creates took 769 calls including one growth of the collection. Updating a flag currently copies the title into the response model and again on write-back. Avoiding those copies is a concrete follow-up. This comparison does not isolate the cost of interface dispatch.

Build results are medians of eight alternating builds per variant, including LLVM emission, Clang optimization and linking, with the C transport precompiled. The release CLI in the main working tree built the collection programs. Its hash differs from the P0 checkout compiler used for the concurrent study.
