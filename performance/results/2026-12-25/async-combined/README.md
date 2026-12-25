# Combining R3 and R4 with adaptive R5

25 December 2026 · Darwin arm64 · [Plan](../../../../docs/native-compiler-checkpoints.md#puro-async-runtime-and-scheduling) · [Scheduling contract](../../../../docs/runtime-optimizations.md#combined-transfers-and-adaptive-scheduling) · [Reproduction](../../../todo/README.md#combined-r3-and-r4-with-adaptive-r5) · [All medians](summary.csv)

**R345c is the native PURO Todo default.** Set `TODO_RUNTIME_STAGE=r2` at build
time to repeat the previous baseline. R345c
preserves the fast short turn for small active sets, avoids the collapse when most
of a large pool is parked and keeps local resumptions available under heavy load.
Its thresholds were chosen on this host. Validation on other workloads and
transports remains open.

## Matched server results

Each server cell shows thousands of requests per second and p99 in microseconds.
R34 combines local continuation and compact storage. R345b uses only queue depth to
gate local completion. R345c also accounts for outstanding I/O. The last column
shows paired throughput change versus R2 and a 95% resampling interval.

| Active streams | R2 | R34 | R345b | R345c | Rust Hyper | ARM64 | R345c vs R2 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 108.6 / 14.2 | 109.4 / 13.9 | 109.7 / 14.1 | 109.4 / 14.2 | 127.8 / 14.2 | 145.2 / 11.0 | +0.8% [+0.2, +1.1] |
| 16 | 403.6 / 75.8 | 390.2 / 72.8 | 550.9 / 43.5 | 542.9 / 42.6 | 410.9 / 50.9 | 753.7 / 27.9 | +34.3% [+26.0, +37.5] |
| 64 | 583.6 / 137.2 | 584.2 / 152.0 | 588.5 / 152.1 | 591.4 / 138.4 | 455.9 / 241.3 | 862.4 / 89.0 | +0.9% [+0.5, +1.9] |
| 1,024 | 559.1 / 2,252.3 | 583.6 / 2,088.2 | 584.8 / 2,094.0 | 574.5 / 2,100.4 | 411.7 / 2,910.3 | 811.5 / 1,460.9 | +2.1% [-0.8, +7.0] |
| 1,024 long | 573.2 / 2,802.9 | 598.6 / 2,110.0 | 590.9 / 2,646.1 | 604.6 / 2,177.3 | 415.5 / 3,801.0 | 833.5 / 2,016.9 | +6.8% [+3.4, +9.5] |
| Ramp | 519.4 / 2,006.8 | 537.8 / 2,041.5 | 493.2 / 2,058.1 | 543.7 / 2,076.8 | 417.8 / 2,938.7 | 814.3 / 1,466.2 | +4.4% [+2.4, +6.4] |

[Short sweep](r345c.json) · [Long run](r345c-long.json) · [Live load changes](r345c-ramp.json)

At one stream both external controls lead. At 16 streams the paired p99 falls 42.6%
versus R2. At 64 the p99 change is +0.7% [−2.0%, +2.7%]. On the long run the
paired gain is 6.8% over R2 with p99 down 8.9% [−31.7%, −0.3%]. Against R34 the
throughput estimate is +2.0% [−3.2%, +3.3%], so the extra gain from adaptation
at saturation remains uncertain. R345c is 45.2% ahead of Hyper and 27.2% behind
the assembly control in the same paired comparison.

## What changed when the workload varied

The same 1,024 connections stay open on one owner throughout the ramp. No server
restart, reconnection or extra warm-up occurs between phases. Each cell below is
the median number of requests per second. The last two rows follow the peak.

| Active | R2 | R34 | R345b | R345c | Rust Hyper | ARM64 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 16 | 427,618 | 384,960 | 239,664 | 431,094 | 403,696 | 755,772 |
| 64 | 471,100 | 536,275 | 533,821 | 527,448 | 443,510 | 869,850 |
| 1,024 | 590,132 | 590,550 | 582,953 | 589,308 | 409,212 | 804,081 |
| 64 | 450,045 | 533,990 | 531,686 | 532,912 | 444,871 | 875,928 |
| 16 | 433,064 | 388,734 | 297,330 | 434,868 | 399,202 | 758,046 |

Short turns can induce additional polling while other sockets remain parked.
R345c preserves a 64-phase turn above 64 ready plus outstanding operations.
A sparse queue still defers local sends. In this experiment R345c recovered the
throughput of R2 at both sparse levels and gained 12.0% and 18.2% at the two
64-client levels. The ramp as a whole gained 4.4% [2.4%, 6.4%] versus R2 and
1.1% [0.3%, 2.7%] versus R34. Aggregate p99 was inconclusive at +2.1%
[−4.3%, +8.2%].

## Intermediate comparisons

| Trial | Outcome and decision |
| --- | --- |
| [R34](r34.json) | At 1,024 streams throughput gained 3.9% versus R2. At 64 streams p99 rose 18.2%. Retain as a fixed-policy control. |
| [R345](r345.json) and [long run](r345-long.json) | Adaptive turns alone reached 544k requests/s on 16 streams. Always allowing eligible local sends with R34 brought that down to 391k. The long 1,024-stream gain of 7.1% versus R2 did not establish a gain over R34. |
| [R345b](r345b.json) and [long run](r345b-long.json) | Gating local completion on the ready budget brought 16-stream throughput to 537k. The long gain over R2 was 1.4%. In the [ramp](r345b-ramp.json), the two 16-client phases lost 32.1% and 34.1% with 1,008 sockets idle. Keep for review. |

## Storage and mixed scheduling

The [allocator test](../../../../runtime/tests/send_storage.rs) counts isolated Rust
continuation allocations. One full write requires three with the original queued
path, two with compact storage, and one with combined compact local completion.
Four partial writes require six, five and four, respectively. All paths return the
same backing allocation. The driver, pre-existing buffers and generated handler
allocations are outside this count.

A separate [scheduler probe](../../../../runtime/examples/scheduler_probe.rs)
measured 96 offloads, a pending socket and 48 timers with two workers. The busy
case adds 7,500 owner-local ready phases. Each cell is the median of 15 per-run
p99 values in microseconds. With these counts p99 is the maximum of each run.
The HTTP memory service submits no worker jobs. These are isolated dispatch and
timer delays. See the [initial](scheduler.csv) and [final](scheduler-final.csv) probes.

| Schedule | Worker dispatch | Timer lateness | Worker, busy | Timer, busy |
| --- | ---: | ---: | ---: | ---: |
| r2 | 2,237.0 | 55.5 | 130.0 | 173.6 |
| r5 | 2,256.5 | 59.6 | 43.5 | 60.1 |
| r5wake | 28.9 | 74.5 | 112.3 | 146.8 |
| r5adaptive | 28.2 | 72.5 | 46.8 | 64.2 |
| r345c | 25.9 | 71.2 | 42.6 | 65.5 |

When the owner could park, the adaptive wake path shortened the median dispatch
p99 from 2,237 to 25.9 microseconds while timer lateness rose from 55.5 to 71.2
microseconds. On the busy owner, both delays fell. The worker tests cover the
publication race, coalescing, rearming, error returns and owner-local delivery.

## Method

The client checked 270,606,336 timed responses across nine JSON files. Each comparison
rotated all executables through 12 measured rounds after a discarded warm-up round.
A separate untimed CRUD cycle primed each connection. Each timed cycle covers seven
operations with status and payload checks. The long run uses 896 timed requests per
connection. The ramp times each level separately, sums its intervals and pools raw
latencies for aggregate percentiles. CPU and RSS refer to the server process lifetime.

Compare within each series. R2 was rebuilt with each scheduler revision, and the ramp
client was added during the experiment. Each JSON records compiler and executable
hashes. The table uses marginal medians. Paired changes use the median of within-round
ratios with 5,000 paired bootstrap resamples and seed 14791. These intervals describe
one machine and one workload. The same results informed the candidate selection.

Clust uses PURO-generated HTTP and JSON handlers on a Rust owner and kqueue driver.
The Rust control uses Tokio current-thread, Hyper and Serde. The standalone
[handwritten ARM64 server](../../../todo/async_pg/server.s) implements kqueue, HTTP
framing, a restricted JSON parser, storage and output. It does less validation and
accepts the trusted corpus only. All cases use preconnected Unix streams and memory
storage. No TCP, database or Linux performance conclusion follows from this run.
