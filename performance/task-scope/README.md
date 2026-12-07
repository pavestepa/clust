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
