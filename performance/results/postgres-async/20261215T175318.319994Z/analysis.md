# Concurrent Todo benchmark with PostgreSQL 16.15

At 1,024 concurrent HTTP connections, Clust PURO delivered 112,610 requests/s with a median per-round p99 of 11.46 ms and median peak server RSS of 37.06 MiB. Its throughput exceeded Axum in all five rounds. The 0.29% difference from ARM64 is small relative to round-to-round variation. PURO won three of the five paired comparisons with ARM64 at this load.

## Scaling with 16 database sessions

Each throughput column gives the median of five rounds in requests/s. The last two columns show PURO latency and memory.

| Clients | Axum | Hyper | COLI | PURO | ARM64 | PURO p99 ms | PURO RSS MiB |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 19,997 | 20,336 | 19,921 | 20,082 | 19,893 | 0.075 | 8.91 |
| 16 | 103,953 | 104,843 | 106,659 | 106,994 | 108,490 | 0.270 | 9.55 |
| 64 | 107,414 | 87,958 | 113,674 | 114,938 | 116,973 | 0.761 | 10.84 |
| 256 | 100,526 | 114,944 | 107,342 | 112,139 | 115,433 | 2.905 | 16.09 |
| 1,024 | 98,723 | 109,798 | 111,319 | 112,610 | 112,282 | 11.457 | 37.06 |

PURO reached its highest median throughput at 64 connections. Increasing concurrency from 64 to 1,024 reduced throughput by 2.0% while p99 grew about 15 times. The measurements include pool wait, the HTTP stack, PostgreSQL and the load generator. Identifying the bottleneck requires a separate pool-size sweep or direct queue timing.

## Paired comparisons at 1,024 connections

The percentages compare median throughput. Wins count rounds in which PURO completed more requests per second than the indicated variant.

| Variant | Median req/s | Range across rounds | PURO difference | PURO wins | Median p99 ms | Peak RSS MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| axum | 98,723 | 95,290–106,577 | +14.07% | 5/5 | 13.352 | 39.94 |
| hyper | 109,798 | 89,455–114,594 | +2.56% | 3/5 | 12.660 | 39.20 |
| coli | 111,319 | 96,303–111,836 | +1.16% | 3/5 | 11.701 | 39.28 |
| puro | 112,610 | 107,143–113,191 | — | — | 11.457 | 37.06 |
| arm64 | 112,282 | 105,440–115,298 | +0.29% | 3/5 | 12.266 | 37.06 |

## Operation latency at 1,024 connections

Each entry gives p50 / p99 in milliseconds. There are 4,096 observations per operation per round. Each percentile uses nearest rank within a round followed by the median across rounds.

| Operation | Axum | Hyper | COLI | PURO | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: |
| POST create | 9.50 / 11.40 | 8.66 / 10.54 | 8.79 / 10.58 | 8.71 / 10.49 | 8.54 / 10.54 |
| GET original | 9.65 / 11.35 | 9.04 / 10.47 | 9.40 / 10.51 | 9.12 / 10.44 | 8.97 / 10.47 |
| PATCH done | 10.02 / 13.26 | 9.23 / 11.72 | 9.51 / 10.93 | 9.41 / 10.68 | 9.41 / 10.83 |
| PATCH title | 10.95 / 13.44 | 10.50 / 12.79 | 10.56 / 11.34 | 10.55 / 11.61 | 10.48 / 10.82 |
| GET updated | 9.35 / 10.88 | 9.02 / 12.17 | 8.75 / 10.63 | 8.81 / 10.47 | 8.69 / 10.42 |
| DELETE | 9.26 / 10.48 | 8.88 / 11.76 | 8.66 / 10.18 | 8.63 / 10.18 | 8.47 / 10.05 |
| GET missing | 9.33 / 10.35 | 8.79 / 13.32 | 8.72 / 10.10 | 8.61 / 10.07 | 8.45 / 9.91 |

## Interpretation and verification

All 125 samples matched their expected schedule, raw latency files and CSV metrics, covering 3,584,000 timed requests. A fresh private cluster started after sample 73, between PURO and ARM64 in round three at 1,024 connections. The same executable and workload were used throughout. No completed samples were excluded. Individual rounds can vary substantially. For example, Hyper ranged from 66,168 to 113,855 requests/s at 64 connections.

The [benchmark](../../../todo/README.md#concurrent-postgresql-benchmark) shares one Tokio thread, Hyper transport and the libpq pool across variants. Axum adds routing and extractors. The JSON codecs run in each target language. This experiment leaves the performance of an independent Clust scheduler open. A stronger test of a small codec difference would use longer runs and more paired repetitions.

See [summary](summary.md), [individual measurements](samples.csv) and [run metadata](results.json).
