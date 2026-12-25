# PURO second pass, 25 December 2026

**The second pass sped up specific access patterns. The twelve application controls still emit
the same optimized LLVM as the first pass.** Their geometric mean execution time changed by
−0.4% in the main series and +0.4% in the independent 24-pair repeat. Neither Todo trace
established a throughput improvement.

[Measurements](measurements.md) · [Raw samples](raw) · [Manifest](manifest.json) · [Reproduction](../../../puro-global/round2/README.md) · [Plan](../../../../docs/native-compiler-checkpoints.md#global-puro-work-plan)

## Execution

The baseline is the [first research release](../puro-global/README.md). G0 refers to `151c450`.
Each row below gives absolute medians from the independent 24-pair follow-up. The percentage is
the change in the median paired ratio. Payload comes from separate allocation probes on the same
inputs. It excludes other memory in the process.

| Workload | First ms | Second ms | Time change | Peak live vector payload |
| --- | ---: | ---: | ---: | ---: |
| G2 indirect dispatch | 10.487 | 4.779 | −54.6% | 32 → 8 MiB |
| G4 sequential row updates | 8.917 | 3.988 | −55.7% | 32 → 8 MiB |
| G4 conditional row updates | 9.044 | 3.981 | −56.5% | 32 → 8 MiB |
| G3 local sum | 3.051 | 2.390 | −20.8% | 8 → 0 MiB |
| G3 filtered XOR | 3.345 | 2.692 | −17.3% | 8 → 0 MiB |
| G3 local XOR | 2.806 | 2.231 | −21.4% | 8 → 0 MiB |
| G8 two shared u64 fields | 14.894 | 12.428 | −16.7% | Uninstrumented |
| G7 smaller child frame | 7.437 | 7.199 | −3.1% | Uninstrumented |
| G7 child at 512 bytes | 9.248 | 9.282 | +0.2% | Uninstrumented |

- G2 and G4 reduced allocation requests from 18 to one for the targeted rows. Median peak
  process RSS fell from 35.45 to 9.34–9.36 MiB. The direct-call control kept its previous
  representation. Unknown targets and unproven updates keep full storage.
- G3 removed the final tuple buffer on three targeted reductions. The separate 256-element
  symbolic reduction trial from the first pass stays deferred.
- G5 lowered peak vector payload from 3 to 1 MiB for overlap and from 4 to 2 MiB for crossing.
  The timing intervals included parity. Treat these as memory results.
- G7 embeds the 504- and 512-byte children and keeps the 520-byte child separate. The first
  frame40 series included parity. The follow-up gain does not extend to the boundary case.
- G8 alone cut update time by 11.5–12.1% for the two-u64 case across one, two and four configured
  workers. The smaller packed pair had no clear gain. Worker settings do not measure writer
  contention. Separate correctness tests exercise stale snapshots and competing writers.

The twelve application controls have matching Rust implementations. In the 12-pair release matrix,
geometric mean time was 35.2% lower than COLI-only and 23.1% lower than Rust. Median per-program
reductions were 10.9% and 9.7%. Large differences on backedge and gather influence the geometric
mean against Rust. These comparisons include earlier optimizations. They do not measure the gain
of the second pass alone or establish performance across languages.

## Compiler costs and limits

All 86 available median build comparisons passed the 1.50 ceiling. Clean builds and one-edit
rebuilds use warm dependencies. The highest ratio against COLI-only was 1.199 on clean radix.
Against Rust it was 1.317 on edited LogQuery. The separate G6 repeat measured the following
emission times with 24 pairs.

| Input | G0 ms | First ms | Second ms | Second vs first | Second vs G0 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Sixteen windows | 108.282 | 116.437 | 111.334 | −4.9% | +3.0% |
| 128 earlier helpers | 106.240 | 108.566 | 106.553 | −1.7% | +0.6% |

Sixteen windows still exceed the 2% emission guard against G0. The upper bound for 128 helpers
is 1.030. A separate [24-pair follow-up](raw/r2guards.json) confirmed higher emission cost
against the first release on dispatch (+3.7%), editrow (+3.3%) and branchrow (+3.3%).
Each interval was entirely above 1.02. The initial rise for pair64 disappeared on repeat.
Profile planning on the three affected inputs before promotion. The build ceiling and the
per-stage timing guard are independent.

Three self-emissions per release host gave median wall times of 20.684 and 20.804 seconds.
Median peak RSS changed from 1,836.2 to 1,844.4 MiB.
The first pair showed a 10.8% RSS gap. The next two differed by less than 0.5% each.
The small sample does not establish a memory guarantee. Four compiler builds emitted the same
197,519,059 bytes of LLVM for a common compiler package. The bootstrap check compared 137 layouts,
the three hook sites and the referenced constructor and cleanup functions before refreshing hashes.

## Todo in memory

Each trace used private Unix socket pairs, 24 measured rounds per mode at each of five connection
levels and 7,168 checked responses per round. The six modes verified 10,321,920 timed responses in
total. The read-only trace seeds one row per connection and checks deletion outside the timer.
The four generated handler inputs retained identical LLVM across the release hosts.

| Trace at 1,024 connections | First PURO req/s | Second PURO req/s | Second COLI req/s | Hyper req/s | ARM64 codec req/s | First → second PURO p99 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| CRUD | 391,128 | 391,964 | 373,564 | 447,902 | 467,779 | 3.067 → 3.119 ms |
| GET | 396,096 | 396,300 | 376,668 | 481,856 | 489,130 | 3.246 → 3.300 ms |

The 95% intervals for inverse throughput included one at every level on both traces.
At 16 connections the CRUD p99 ratio was 1.082 [0.951, 1.395], leaving the 5% tail guard open.
The native server used about 15.2 MiB of peak RSS at 1,024 CRUD connections. Hyper used about
36.5 MiB. The ARM64 control uses a handwritten codec on the Hyper transport.

## Todo workload length

The original CRUD run timed just one seven-request cycle per connection. To test how much
that choice mattered, we repeated the run with one, four and sixteen cycles on the same
1,024 Unix socket pairs per sample. We rotated the order of the four variants and varied
the order of the three lengths. Each combination had one warmup round and 12 measured rounds.
The [144 archived samples](raw/r2-duration.json) cover 7,225,344 checked responses.
The [reproduction commands](../../../puro-global/round2/README.md#todo-workload-length)
verify both executable hashes against the original CRUD run.

| Requests per connection | Native PURO req/s | Hyper + Clust PURO req/s | Hyper + Serde req/s | Hyper + ARM64 req/s | Native / Serde throughput, paired 95% CI |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 7 | 379,842 | 399,460 | 414,064 | 437,594 | 0.910 [0.883, 0.928] |
| 28 | 418,846 | 383,153 | 423,112 | 433,098 | 0.979 [0.959, 1.027] |
| 112 | 426,467 | 372,171 | 415,512 | 442,669 | 1.033 [0.993, 1.106] |

Rates are rounded medians. This table divides native throughput by Hyper throughput,
so higher is better. The interval uses the median of paired ratios. The original matrix
and this follow-up have separate rounds and different sets of controls.

| Requests per connection | Native timed window | Native p99 | Hyper + Serde p99 | Native peak RSS | Hyper + Serde peak RSS |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 7 | 18.9 ms | 3.249 ms | 2.968 ms | 15.23 MiB | 36.55 MiB |
| 28 | 68.5 ms | 3.337 ms | 2.900 ms | 15.25 MiB | 36.58 MiB |
| 112 | 268.9 ms | 2.813 ms | 2.989 ms | 15.23 MiB | 36.55 MiB |

The [client](../../../todo/async_pg/src/load.rs) warms each connection before timing and
stops the clock at the last measured response. Server startup and socket creation are excluded.
The native throughput deficit is clear in the shortest run. At both longer lengths, the interval
includes one. This sample cannot establish a sustained throughput lead for either server.

The three [Hyper variants](../../../todo/async_pg/src/main.rs) share their transport, routing
and in-memory store. Across the three lengths, the Clust codec path delivered 5.0–7.5% fewer
requests per second than Serde by paired medians. The [codec adapter](../../../todo/async_pg/src/codec.rs)
copies input and output through an external call. The comparison includes that cost and JSON
processing together. The [native server](../../../todo/async_pg/src/native.rs) also changes HTTP
parsing, buffering, scheduling and storage access. These runs cannot assign the gap to any one
of those components. The ARM64 variant replaces the codec only. No database was involved.

## Correctness and scope

The compiler audit covers 108 inputs with overflow checks on and off. Diagnostics and exit
status matched the first release. Four pre-existing unsupported examples still fail to compile.
Analysis-only output matched PURO-off output. The Rust fallback initially allocated eight bytes
per scalar, changing the LLVM frame type in two examples. The fallback now computes the aligned
scalar prefix. Timings use frozen binaries from before this correction. The rebuilt CLI is
checked separately against all 432 native audit records and the seven async inputs.
All 106 targeted command tests passed, including two loopback tests run separately. The five
compiler-mode tests passed after the Rust correction. Both shared-state tests passed.

The linked-build series resumed after twenty complete cases. The interrupted application series
was restarted from the beginning. Some original build and screening runs overlapped with tests.
Application follow-ups and service traces ran sequentially. These results remain research data.
Full C9, individual removal of each second-pass change and replication on an isolated machine
are outstanding. The disposable PostgreSQL cluster failed during initdb because the environment
denied shared memory allocation. No PostgreSQL rate is inferred from the in-memory results.
