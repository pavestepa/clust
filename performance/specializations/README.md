# R7 through R13 stream experiments

[Study and decisions](../../docs/native-compiler-checkpoints.md#r7-through-r13-specialization-study) · [Results and raw samples](../results/2026-12-26/stream-specializations/README.md) · [Runtime contract](../../docs/runtime-optimizations.md#bounded-request-and-reply-streams)

The production default remains R345c. The experiments use an explicit build
selection. The compiler exposes the read-only export ABI to any synchronous
native C export. The runtime exposes a generic framed owner and an independent
send setup option. The benchmark supplies the protocol adapters, storage and
build flags. It does not infer a scheduling policy from arbitrary Clust source.

## Reproduce the comparisons

Use a Darwin arm64 host with the [Todo prerequisites](../todo/README.md),
the release native compiler, a populated Cargo cache, and at least 2,300 open
descriptors available. Start at the repository root. Run the measurements
serially on an idle machine. The runner uses offline locked builds, writes
to `target/r7-run` and runs the server tests before timing each new binary.

```sh
cargo build --release --locked -p clust -p clust-runtime
study=performance/specializations
out=target/r7-run
python3 -B "$study/run.py" controls
python3 -B "$study/run.py" r7
python3 -B "$study/run.py" r8 --parent r7
python3 -B "$study/run.py" r9 --parent r8
python3 -B "$study/run.py" r10 --parent r9
python3 -B "$study/run.py" r11 --parent r9
python3 -B "$study/run.py" r11index --parent r9
python3 -B "$study/run.py" r11send --parent r9
python3 -B "$study/run.py" r12 --parent r11
python3 -B "$study/run.py" r13 --parent r12
python3 -B "$study/run.py" r11general
python3 -B "$study/run.py" r13 --parent r12 --also r11 --also r11general --final
python3 -B "$study/run.py" report --csv "$out/summary.csv"
```

The parent supplies the list of enabled stages. R8 is measured alone on R7
to quantify the cost of the new scheduler before fusion. R9 requires R8.
R10 is omitted from R11 and every subsequent combination. The two R11
components can run separately on R9. The general-driver check enables only
the send lease cache on the original R345c scheduler. The final command
rebuilds the selected binaries using the stored flags for each one.

The existing [pair launcher](../todo/socket_bench.py) starts separate client
and server processes. Each cycle checks seven responses. The HTTP workload
uses insert, reads, changes, deletion and a miss with escaped and UTF-8 data.
The binary workload sends records of 0, 7, 16, 29, 63, 128 and 511 bytes
followed by a four-byte marker outside the payload alphabet. A Clust handler
returns a little-endian weighted sum. The client computes each expected result
independently. The records bypass HTTP, JSON, application storage and database
sessions. Hyper and the assembly server implement the HTTP workload only.

## PostgreSQL check

On Apple Silicon, run [postgres.py](postgres.py) from the repository root.
It builds the compiler and six server configurations using the same Rust client,
Clust settings and checked CRUD requests as the stream study. Install the full
PostgreSQL server tools, Clang and Cargo. Set `PG_CONFIG` to select an installation.
Use the normal macOS terminal with permission to allocate PostgreSQL shared memory.
The runner creates a private temporary cluster on a Unix socket, ignores inherited
connection settings and stops the cluster on exit.

```sh
python3 -B performance/specializations/postgres.py --quick
python3 -B performance/specializations/postgres.py
```

The first command checks 1 and 16 HTTP streams over 64 measured CRUD cycles.
The second rotates all six variants across six rounds with 1, 16, 64, 256 and
1,024 streams, 16 PostgreSQL sessions and 4,096 timed cycles per sample.
For a focused comparison over loopback TCP or a build and HTTP check without
starting the database, use one of these commands.

```sh
python3 -B performance/specializations/postgres.py --transport tcp --connections 64 1024 --cycles 4096 --rounds 6 --pool 16
python3 -B performance/specializations/postgres.py --check
```

The default HTTP transport uses preconnected Unix sockets. Each sample begins
with a fresh table. One extra untimed cycle per connection warms the pool.
The client verifies status and payload. After the server exits the runner checks
the empty table and PostgreSQL's insert, update and delete counters, including
warm-up. Each cycle must produce one insert, two updates and one deletion.
The database must have statistics collection enabled.

R345c, R7, the R11 send cache and R7 with the cache all use the regular
continuation driver. The fixed-cohort handler cannot suspend on libpq, and
the R12 store would replace the database. The other controls are Hyper with
Serde and Hyper with the handwritten ARM64 JSON codec. The standalone
assembly server has no PostgreSQL adapter.

The runner prints the directory under `target/stream-postgres/runs`.
`results.json` records verified samples, write counts and per-operation
latencies. A completed run also produces `samples.csv` and `summary.md`.
The in-memory `--check` mode produces no database timings.

## Independent checks

```sh
cargo test --release --locked -p clust --test commands puro_bytes
cargo test --release --locked -p clust-runtime --test framed
cargo test --release --locked -p clust-runtime --lib matches_first_scalar_hit
rustc --edition 2021 -C opt-level=3 -C overflow-checks=yes "$study/index_probe.rs" -o "$out/index-probe"
"$out/index-probe" > "$out/index.csv"
```

For the compiler comparison, save the release Clust executable from the base
revision before rebuilding. Pass its path as the first argument below. The
script compares exit codes, LLVM output and diagnostics for the same source
tree in both optimization modes. It records a digest for each match.

```sh
python3 -B "$study/compare_cli.py" "$out/before" target/release/clust "$out/cli.json"
```

Recreate the summary from the checked-in samples on any host with Python 3.

```sh
python3 -B performance/specializations/run.py report \
    --out performance/results/2026-12-26/stream-specializations \
    --csv /tmp/clust-stream-summary.csv
```
