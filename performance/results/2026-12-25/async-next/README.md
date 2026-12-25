# PURO async runtime experiments R3 through R6

25 December 2026 · Darwin arm64 · [Plan](../../../../docs/native-compiler-checkpoints.md#puro-async-runtime-and-scheduling) · [Contracts](../../../../docs/runtime-optimizations.md#puro-service-plans) · [Reproduction](../../../todo/README.md#puro-scheduling-experiments-r3-through-r6)

**R2 was the default during this study.** The [combined study](../async-combined/README.md)
led to the adoption of R345c. Standalone R3 helps at high concurrency and hurts p99 at 64 streams.
R4 reliably eliminates one allocation per send. Its end-to-end benefit varies with
load. R5 improves some scheduling delays and regresses others. The isolated variants remain opt-in.
R6 covers Unix socket pairs with one and four processes. TCP, PostgreSQL, epoll and
io_uring remain open.

## HTTP results

Each row is a separate 12-round comparison with 1,024 concurrent streams and 896
timed requests per stream per executable per round. Each server cell gives median
**thousands of requests/s and p99 in ms**. R3, R4 and both R5 policies each start
from R2. The R6 rows repeat R4 as the candidate using the owner harness.

| Trial | R2 | Candidate | Rust Hyper | Standalone ARM64 | Candidate throughput vs R2, paired median [95% interval] |
| --- | ---: | ---: | ---: | ---: | ---: |
| [R3](r3-long.json) | 575.3 / 2.53 | 597.8 / 2.50 | 404.0 / 3.36 | 824.3 / 1.58 | +4.1% [+3.1, +5.4] |
| [R4](r4-long.json) | 572.8 / 2.32 | 590.3 / 2.19 | 412.5 / 3.75 | 839.2 / 1.53 | +3.1% [+0.6, +5.4] |
| [R5, 16 ready phases](r5-long.json) | 576.2 / 2.19 | 577.5 / 2.20 | 415.1 / 3.12 | 829.8 / 1.44 | −0.2% [−1.9, +1.3] |
| [R5, worker signal](r5wake-long.json) | 566.3 / 2.26 | 569.6 / 2.23 | 402.8 / 3.01 | 802.5 / 1.50 | +0.9% [−1.1, +2.4] |
| [R6, one owner](owners-1-kqueue-unix-memory-long.json) | 532.8 / 2.70 | 563.9 / 2.44 | 372.5 / 3.68 | 778.8 / 1.75 | +2.4% [−0.4, +9.6] |
| [R6, four owners](owners-4-kqueue-unix-memory-long.json) | 595.2 / 2.36 | 586.3 / 2.47 | 579.2 / 2.53 | 588.3 / 2.49 | +0.9% [−4.0, +4.1] |

At one owner R3 was 47.7% above Hyper and 27.2% below the standalone server by paired
throughput. At four owners the paired R4 interval spans zero against both Hyper
(−8.4% to +11.4%) and assembly (−3.3% to +6.6%). A common client, scheduling across
processes and independent maps limit the scaling interpretation. The four-owner ARM64
median fell below its one-owner result. These measurements do not establish equal
per-core throughput or predict TCP performance.

The [summary](summary.csv) includes all short and long cases, p50, p95, p99, CPU time
and peak RSS. The files [R3](r3.json), [R4](r4.json), [R5 batch](r5.json),
[R5 wake](r5wake.json), [one owner](owners-1-kqueue-unix-memory.json) and
[four owners](owners-4-kqueue-unix-memory.json) contain the short rounds.

## Decisions from the short sweep

| Candidate | 1 stream | 16 | 64 | 1,024 | Reason to retain for review |
| --- | ---: | ---: | ---: | ---: | --- |
| R3 | +0.2% | −2.0% | −0.4% | +0.6% | At 16 streams the throughput interval is [−3.4%, −0.3%]. At 64 streams p99 rises 16.5% [+9.8%, +19.7%]. |
| R4 | +0.3% | −2.9% | −0.4% | +1.6% | The short high-load gain repeats in R6. The longer R6 intervals include zero. |
| R5 batch | −0.7% | +35.3% | −3.1% | −1.1% | At 16 streams p99 falls 42.1%. At 64 it rises 4.7% and throughput drops [−3.5%, −2.4%]. |
| R5 wake | +0.4% | +0.8% | −0.1% | −1.0% | The memory service submits no worker jobs. These are idle-path controls. |

At one stream Hyper still leads the Clust variants. At 16 streams R5 batch reached
541k requests/s, compared with 411k for Hyper and 756k for assembly. A fixed small
budget is unsuitable as a universal choice.

## Allocation, backpressure and scheduling probes

The [storage test](../../../../runtime/tests/send_storage.rs) drives 1,000 sends per
case and checks the output address, range and live allocation balance. With one
completion, R4 cuts measured continuation allocations from 3 to 2. With four partial
completions it cuts them from 6 to 5. Pending storage drops from 112 to 96 bytes and
queued storage from 96 to 80 bytes on this build. The existing 5,120-byte input and
1,024-byte output buffers remain live in both. The driver and application allocate
separately. A slow reader test blocks a 256 KiB payload behind a small send buffer
until a timer fires. Tests also cover interruption, cancellation and write-zero errors.

The [mixed probe](../../../../runtime/examples/scheduler_probe.rs) has one pending
socket read, two workers, 96 serial CPU offloads and 48 timers. The busy case adds
7,500 owner-local ready phases. Each cell below is the median of 12 per-run p99 values
in microseconds, measured from worker completion to owner dispatch or from deadline to
timer dispatch. With fewer than 100 observations per run these p99s are maxima.
See [individual observations](scheduler.csv).

| Policy | Worker | Timer | Worker, busy | Timer, busy |
| --- | ---: | ---: | ---: | ---: |
| Standard | 2,242.5 | 56.6 | 148.5 | 194.2 |
| ShortBatch | 2,235.3 | 58.9 | 56.4 | 67.4 |
| WorkerWake | 23.9 | 72.6 | 125.3 | 162.4 |

WorkerWake reduced median elapsed time from 124.6 to 13.8 ms with an otherwise idle
owner. The timer regression keeps this policy opt-in. The stress tests check callback
thread identity, 512 completions, socket and timer progress, coalescing and repeated
parking. The original 2 ms watchdog remains active.

## Method and limitations

Across 12 JSON files the client verified **311,377,920 timed requests**. The first
round is discarded. Every connection also executes an untimed CRUD cycle. Each timed
cycle performs insert, read, two updates, read, delete and a missing read. The driver
rotates executable order and checks status, content type and bytes. The single client
times each response before comparing the body. Throughput includes validation.
CPU covers the server process lifetime. Four-owner CPU and RSS are sums of process
CPU and individual RSS peaks, respectively. Peaks need not be simultaneous.

The last column reports median within-round ratios. It can differ in sign from
the ratio of the two marginal medians. Intervals use 5,000 paired bootstrap resamples
with seed 14791. These are exploratory intervals for this host and workload.
Executable hashes accompany each series. R2 was rebuilt alongside the scheduler and
owner harness changes. Compare within each row. The bootstrap used to generate the
handlers during the sweep ran without compiler-only rounded P8, P10 and P11 while
their new module pins were under review. The final compiler rebuilt with all three
enabled and produced byte-identical LLVM IR for the 16 generated handler modules
checked against the measured compiler and saved build outputs. On the compiler
fixture, the only change from the previous compiler in optimize mode was the
eligible leaf marker. Off and analyze output were byte-identical. An adapter test
using the previous compiler exercised the missing-marker fallback.

Clust uses a Rust socket and scheduler host with generated Clust handlers. The Rust
control uses Tokio current-thread, Hyper and Serde. The [assembly control](../../../todo/async_pg/server.s)
implements kqueue, HTTP, JSON, storage and output in handwritten Darwin ARM64.
Its parser accepts the restricted trusted corpus and does less validation. No hosted
assembly codec appears in these comparisons.

The loopback listener failed at bind with EPERM. The disposable PostgreSQL 16.15
cluster failed at shmget with EPERM during initdb. This Darwin host has no available
Linux runner. The harness requires an explicit backend and omits the assembly process
for Linux and PostgreSQL. There are no timings for these unavailable combinations.
