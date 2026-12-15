# Todo over loopback TCP with PostgreSQL

**16 December 2026 · Apple Silicon · PostgreSQL 16.15 · 16 database sessions**

[All six implementations](summary.md) · [Round measurements](samples.csv) · [Per-operation latency](operations.csv) · [Build hashes and settings](results.json) · [Raw file digests](raw.sha256) · [Run instructions](../../../../todo/README.md#live-tcp-and-postgresql-in-one-command)

**Server memory is the most consistent advantage.** Native PURO used less peak server RSS than both Rust services in all 30 comparisons against each. Most of the saving is shared with the Clust runtime and the earlier compiler. At 1,024 clients the current compiler with PURO disabled also used 15.98 MiB. The new optimizer's median throughput changes relative to the preceding compiler ranged from −1.85% to +1.96%. This run does not establish a general speedup from the update.

## What was measured

The [launcher](../../../../todo/live.py) ran the same seven-step HTTP/1.1 workload with one outstanding request per persistent connection. Every server used a private PostgreSQL cluster on a local Unix socket. The client accessed the server over loopback TCP. Each sample covered 4,096 cycles, with a separate warm-up cycle per connection. The client checked HTTP status, content type, length and exact JSON bytes. The harness cleared the table before each attempt and required an empty table after each successful sample.

The full matrix comprised five connection counts, six implementations and six rounds. Each implementation occupied each position once per load. There were **5,160,960 timed requests** and 342,972 warm-up requests in completed samples. The native process uses Clust HTTP and JSON handlers on the continuation runtime with kqueue and a Rust database driver. Hyper and Axum use Tokio and Serde. The test-buffer control uses the same native PURO handlers with a bounded storage substitution. Compare the three ordinary Clust modes to separate planner effects from differences in HTTP stacks and scheduling.

Throughput and RSS below are medians across six samples. The p99 columns give the median of six per-run 99th percentiles in milliseconds. RSS covers the server process, excluding the client, database and kernel socket buffers.

| Clients | PURO req/s | Hyper req/s | Axum req/s | PURO p99 | Hyper p99 | Axum p99 | PURO MiB | Hyper MiB | Axum MiB |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 20,928 | 20,252 | 19,151 | 0.071 | 0.077 | 0.108 | 8.32 | 8.96 | 9.12 |
| 16 | 107,791 | 104,514 | 98,598 | 0.294 | 0.297 | 0.305 | 8.52 | 9.45 | 9.55 |
| 64 | 115,401 | 117,136 | 106,221 | 0.857 | 0.748 | 0.802 | 9.02 | 11.25 | 11.39 |
| 256 | 118,171 | 112,859 | 101,699 | 2.933 | 3.224 | 3.738 | 10.48 | 16.43 | 16.90 |
| 1,024 | 117,700 | 107,505 | 96,797 | 11.998 | 12.799 | 14.998 | 15.98 | 39.27 | 40.08 |

### What changed with PURO

The percentage columns divide current PURO's median rate by the corresponding comparator's median rate and subtract one. The final columns count rounds where current PURO had higher throughput than the named comparator at the same connection count.

| Clients | vs previous PURO | vs current off | vs Hyper | vs Axum | Wins vs previous | Wins vs Hyper | Wins vs Axum |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | +0.02% | +2.48% | +3.34% | +9.27% | 2/6 | 5/6 | 6/6 |
| 16 | +1.96% | −0.17% | +3.14% | +9.32% | 3/6 | 3/6 | 5/6 |
| 64 | −1.85% | −2.78% | −1.48% | +8.64% | 3/6 | 3/6 | 4/6 |
| 256 | −0.93% | +0.64% | +4.71% | +16.20% | 2/6 | 5/6 | 6/6 |
| 1,024 | +0.88% | +1.95% | +9.48% | +21.59% | 2/6 | 4/6 | 5/6 |

At 1,024 clients server RSS was 59.31% below Hyper and 60.14% below Axum. Removing any one complete round left the median throughput advantage over Hyper between 7.71% and 11.31%. The individual paired changes ranged from −14.70% to +33.27%. Six rounds allow substantial uncertainty. One should not infer that every run will favor PURO.

The native median rate rose only 2.4% from 64 to 256 clients and then stayed near 118,000 req/s. Its median p99 rose from 0.857 to 11.998 ms between 64 and 1,024 clients. This pattern is consistent with queueing. The uninstrumented run cannot isolate the contributions of pool contention, PostgreSQL, socket readiness and client scheduling.

## Where the latency target failed

**At 64 clients, throughput was close while PURO's median p99 exceeded Hyper's by 14.51%.** PURO won three of six throughput pairs and two of six p99 pairs. After dropping each round in turn, the rate difference ranged from −5.37% to +2.43%. The p99 difference stayed unfavorable at +4.76% to +24.41%. The third PURO round recorded 94,403 req/s and a p99 of 1.706 ms. No observation was discarded.

Each operation contributed 4,096 timed observations per sample. The following table compares the medians of the six operation-specific p99 values at 64 connections, in microseconds.

| Operation | Current PURO | Previous PURO | Hyper |
| --- | ---: | ---: | ---: |
| Create | 902.5 | 944.4 | 740.8 |
| Read | 817.0 | 770.6 | 667.3 |
| Update done | 877.5 | 808.1 | 800.6 |
| Update title | 940.1 | 808.0 | 821.4 |
| Read updated | 768.5 | 707.0 | 690.4 |
| Delete | 883.0 | 786.5 | 721.8 |
| Read missing | 746.3 | 671.3 | 629.7 |

All seven medians were higher than Hyper's. Pooling the 172,032 individual latencies for each implementation at 64 clients instead of taking the median of per-run p99 values gives 1.167 ms for PURO and 0.809 ms for Hyper. The pooled figure gives more weight to slow requests in unusually slow runs.

## Buffer reuse and next experiment

The [in-memory socket experiment](../README.md#longer-runs) showed an approximately 9% paired improvement for the bounded buffer control at both 64 and 1,024 clients. In the database run the control reached 119,481 req/s at 64 clients, 3.54% above stock PURO. At 1,024 clients it reached 109,734 req/s, **6.77% below stock**, with p99 rising from 11.998 to 12.976 ms. Stock PURO was faster in five of six pairs at that load. The fixed-slot substitution should remain experimental. Changing both transport and storage between experiments prevents isolating the database's causal contribution.

Prioritize a separate 64-client stage profile with additional cycles per sample. Measure admission to the pool, PostgreSQL wait, host queue delay and reply submission on the same tail requests. Then compare ordinary builds with a fixed workload while varying the pool size. At high load, a 4,096-cycle sample leaves only four measured cycles per connection, so a longer steady-state run would be useful.

## Integrity and limitations

Run `20261215T213844.562053Z` completed in one launch. macOS reported local address exhaustion on three 1,024-client samples. The launcher retried the test-buffer variant in round 2, Hyper in round 4 and COLI in round 6, waiting 5 and 15 seconds before the successful attempts. Failed attempts contributed no timings to the medians. These pauses can change conditions between samples. Omitting round 4 from both sides leaves a 7.71% median rate advantage over Hyper at 1,024 clients.

A separate audit reproduced all 180 records from the raw arrays, checked connection and operation counts, elapsed time, nearest-rank percentiles, CPU, RSS, CSV rows and rotation order. The current compiler and all four server binary hashes matched the run metadata. The approximately 36 MiB of raw files remain in `target/todo-live/runs/20261215T213844.562053Z` in the local workspace. The saved checksums identify those files. The [operation breakdown](operations.csv) distinguishes the two successful reads by their ordinal within each cycle. The server and temporary cluster stopped after the run.
