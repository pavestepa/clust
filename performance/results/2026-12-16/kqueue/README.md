# Clust scheduler and kqueue cost on Apple Silicon

The [local readiness probe](../../../../runtime/examples/readiness_cost.rs) measures driver overhead on macOS 26.6.2 arm64. Each cycle waits for a readable Unix socket, receives a single byte and sends the byte back through the other endpoint. One additional idle read stays pending like a listener. The cycle starts with a byte already available. No network round trip, SQL, HTTP parsing or JSON serialization is included.

## Results

The time columns show median elapsed microseconds per completed cycle across ten release runs per cell. Each run divides wall time by 16,384 total cycles across all active pairs. This measures aggregate work per cycle, not individual request latency. The kevent columns count system calls in separate diagnostic runs with the same cycle count.

| Active pairs | Before µs | After µs | Time reduction | Before kevent | After kevent | Faster rounds |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 38.860 | 1.737 | 95.53% | 98,305 | 16,385 | 10/10 |
| 16 | 4.321 | 1.518 | 64.88% | 36,865 | 1,025 | 10/10 |
| 64 | 2.460 | 1.710 | 30.49% | 33,794 | 513 | 10/10 |
| 256 | 2.439 | 1.893 | 22.39% | 33,541 | 772 | 10/10 |
| 1,024 | 2.543 | 1.967 | 22.65% | 33,553 | 784 | 10/10 |

## What changed

Previously each socket registration and each deletion issued a separate kevent call. A short sequence of ready transfers also probed unrelated sockets repeatedly. The new driver submits additions with the next wait and uses one-shot filters for sockets. Delivery removes the filter automatically. Work that remains queued rearms its direction. The permanent file-worker wake socket stays level-triggered.

At one active pair the driver made 16,385 filter additions in both builds. Explicit deletions fell from 16,385 to one, for cancellation of the parked read. Submitting additions in batches and deferring redundant zero-timeout probes reduced the total call count. The improvement at one pair is specific to this continuously ready workload. The data cannot establish the change in PostgreSQL latency.

## Method and reproduction

The two binaries were built from the same uncommitted runtime workspace before and after the scheduler changes using rustc 1.100.0. The probe was identical in both builds. A separate 2,048-cycle invocation per variant and concurrency preceded the measured runs. Each measured sample used a fresh process. Socket setup preceded the timer. The timed interval includes scheduler drain and socket teardown. Pair order alternated, and the starting concurrency rotated each round. The [timings](samples.csv) use default features. The [call counts](counters.csv) use the diagnostic feature.

Run the probe with the number of active socket pairs and total cycles. The 1,024-pair configuration requires more than 2,048 open descriptors.

```sh
cargo run --release --locked -p clust-runtime --example readiness_cost -- 1 16384
cargo run --release --locked -p clust-runtime --features diagnostic --example readiness_cost -- 1 16384
```

| Probe | SHA-256 |
| --- | --- |
| before default | `5465e4cfa71a1b3cbcce5d040777b5df2fb224de60aee83dafa9f0849ed1016a` |
| before diagnostic | `51aa52186d15f9b4849bfc87b441024a703ed17b57c47c3fcff124c985ff1a2e` |
| after default | `44647e6221f8e7a7e267c6b0acc63a857310917fe5065a14f2aa374d0c2220e6` |
| after diagnostic | `df20c17b8c44157c26ac1bdc06f43e22e5f9cda53049ea12b4a7baaa387575d5` |

The [paired PostgreSQL procedure](../../../todo/README.md#paired-native-runtime-builds) compares executable versions directly. The saved baseline is the native binary from the [previous live run](../../postgres-async/20261215T182034.994173Z/analysis.md). The [live comparison](../../postgres-async/20261215T184204.973054Z/analysis.md) measured a 31.3% throughput gain for native PURO at one HTTP connection. At 1,024 connections throughput rose by 4.9% and median p99 rose by 6.9%.
