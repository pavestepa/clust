# single-active-reference

Benchmarks for the [single-active-reference research](../../docs/research/single-active-reference.md). They compare passing two dynamically indexed elements of one array to two `var` parameters under the experimental `CLUST_EXCLUSIVITY` modes with the forms the current compiler accepts and with hand-written Rust.

| File | Purpose |
| --- | --- |
| `generate.py` | Writes every `.cl` and `.rs` program in this directory and in `async/`. |
| `measure.py` | Builds each program at -O3, at -O3 with callees not inlined, and at -O0; times alternating runs and reports peak RSS, binary size, build time and IR counts. |
| `measure_async.py` | Builds and times the four-task programs in `async/`. |

Programs are grouped by the prefix before the first underscore: `rows` (512-byte elements), `pairs` (scalar elements), `accounts` (class objects) and `async/tasks`. `*_direct.cl` compiles only with `CLUST_EXCLUSIVITY=check` or `nocheck`; `*_copy.cl` and `*_index.cl` are the current workarounds; `accounts_flag.cl` emulates a per-object access flag. Each Clust program and its Rust counterparts exit with the same checksum modulo 251.

```sh
cargo build --release --locked -p clust -p clust-runtime
python3 generate.py
python3 measure.py /tmp/single-active-reference 7
python3 measure_async.py /tmp/single-active-reference-async 7
```
