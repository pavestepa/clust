# Native task scope lifecycle probe

Run the owner-local scheduler probe with:

```sh
cargo run --release --locked --offline -p clust-runtime --example task_scope
```

It measures two distinct workloads: 4,096 immediate children whose handles
are joined, and 4,096 children parked on long timers whose abandoned handles
request cancellation before the parent is joined. Each workload validates all
results or cleanup counts, discards a warm-up, and reports seven measured
rounds' median, range and nominal nanoseconds per child. Neither workload
requires sockets, external services, Tokio, or the generated Rust backend.

The two workloads perform different operations and are not a performance
comparison. Use a single machine, fixed toolchain and idle execution
environment for before/after comparisons of a specific lifecycle change.

## Bounded channel probe

Build [channels.cl](channels.cl) once per configuration. Run the resulting
executable several times to exclude compilation from measurements.

```sh
target/release/clust build performance/task-scope/channels.cl --release -o target/channel-probe
target/channel-probe
```

Four producers send 4,096 timestamped messages each through a single queue
of capacity 64. The consumer checks per-producer order and delivery counts.
The first output line gives the elapsed nanoseconds for all 16,384 messages
including task creation, timestamping, validation and joining. The second
gives the nearest-rank p99 in nanoseconds from the start of send to consumer
observation, including backpressure. Sorting happens outside the timed interval.

To compare configurations, repeat with `--by-rust-compile` and with
`CLUST_RUNTIME_LIB` set to the absolute path of the independent runtime
archive at build time. Keep the hardware, build profile and scheduling
environment fixed. Report the distribution over repeated runs.
