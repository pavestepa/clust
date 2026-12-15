# Native Clust on kqueue with PostgreSQL

Native PURO delivered the highest median throughput at 1,024 concurrent HTTP connections. Native COLI had the lowest median p99 and peak server RSS at that load. The throughput gap between them was 1.64%, with PURO ahead in four of seven rounds.

## Native PURO versus PURO on Tokio/Hyper

Each value is a median of seven rounds. Throughput changes compare medians at equal concurrency. Both hosts used one server thread, 16 PostgreSQL sessions and the same load generator.

| HTTP clients | Hosted req/s | Native req/s | Change | Hosted p99 ms | Native p99 ms | Hosted RSS MiB | Native RSS MiB |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 19,871 | 15,883 | -20.07% | 0.088 | 0.101 | 8.98 | 8.30 |
| 16 | 109,163 | 106,126 | -2.78% | 0.262 | 0.275 | 9.58 | 8.61 |
| 64 | 112,185 | 113,924 | +1.55% | 1.044 | 1.021 | 11.33 | 9.14 |
| 256 | 112,822 | 109,295 | -3.13% | 2.868 | 3.591 | 16.86 | 10.52 |
| 1,024 | 106,440 | 113,405 | +6.54% | 12.086 | 15.819 | 39.81 | 16.06 |

Native PURO used less server memory in all 35 paired comparisons. At one connection it lost all seven throughput comparisons with hosted PURO. At 1,024 it won six, with a 59.65% reduction in median peak RSS. The two hosts differ in parsing, buffering, pooling and scheduling. Comparing native COLI with native PURO isolates the compiler mode more closely.

## All variants at 1,024 connections

Wins count rounds in which native PURO delivered higher throughput than the named variant. The ARM64 control runs a handwritten JSON codec on the shared Rust host. RSS covers the server only.

| Variant | Req/s | p50 ms | p99 ms | Peak RSS MiB | Native PURO vs variant | Wins |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Native Clust PURO | 113,405 | 8.92 | 15.82 | 16.06 | — | — |
| Native Clust COLI | 111,580 | 9.09 | 11.56 | 16.03 | +1.64% | 4/7 |
| Assembly ARM64 | 109,947 | 9.30 | 12.52 | 39.55 | +3.14% | 5/7 |
| Rust Hyper | 108,755 | 9.33 | 11.69 | 39.73 | +4.28% | 7/7 |
| Clust PURO | 106,440 | 9.56 | 12.09 | 39.81 | +6.54% | 6/7 |
| Clust COLI | 103,107 | 9.73 | 16.54 | 39.69 | +9.99% | 6/7 |
| Rust Axum | 101,617 | 9.90 | 13.43 | 40.02 | +11.60% | 7/7 |

## Where the latency spikes occurred

At 1,024 connections each client performed one warm-up cycle followed by four measured cycles of seven requests each. All 9,401 native PURO latencies over 15 ms occurred in the first eight measured positions per connection, spread across rounds 2 through 5. The raw samples identify request order within a connection. They do not identify which subsystem caused a delay.

The last column is a sensitivity check that omits the first measured CRUD cycle from each connection for all four variants. It recomputes nearest-rank p99 within each round and reports the median. The official results retain all measured requests.

| Variant | Requests over 15 ms | Of these, in cycle 1 | Full p99 ms | Cycles 2–4 p99 ms |
| --- | ---: | ---: | ---: | ---: |
| Native Clust PURO | 9,401 | 8,739 | 15.82 | 11.14 |
| Native Clust COLI | 1,661 | 0 | 11.56 | 11.59 |
| Clust PURO | 4,761 | 0 | 12.09 | 12.14 |
| Rust Hyper | 7,587 | 0 | 11.69 | 11.74 |

## One-connection latency

Time scheduler wakeups, socket registration and database waits separately before attributing the single-client overhead to a particular subsystem.

| Operation | Hosted PURO p50 µs | Native PURO p50 µs | Difference µs |
| --- | ---: | ---: | ---: |
| POST create | 57.42 | 69.79 | +12.38 |
| GET original | 33.79 | 46.00 | +12.21 |
| PATCH done | 60.42 | 72.42 | +12.00 |
| PATCH title | 61.12 | 72.83 | +11.71 |
| GET updated | 33.96 | 46.46 | +12.50 |
| DELETE | 58.62 | 71.17 | +12.54 |
| GET missing | 33.33 | 45.96 | +12.62 |

## Reproducibility

All 245 scheduled samples matched the CSV and per-connection latency files. Both executable hashes matched the binaries present during verification. The run covered 7,024,640 measured requests on macOS with PostgreSQL 16.15 and completed without a checkpoint restart. The recorded Git revision is the base commit. The native implementation was still uncommitted at measurement time.

A targeted repeat with longer warm-up and 16 measured cycles per connection can test whether the early latency spikes persist. Keep the original full-sample p99 as the baseline.

```sh
python3 -B performance/todo/async_bench.py --native --connections 1024 --warmup 4 --cycles 16384 --samples 7
```

See the [workload](../../../todo/README.md#native-clust-networking), [full summary](summary.md), [individual samples](samples.csv) and [run metadata](results.json).
