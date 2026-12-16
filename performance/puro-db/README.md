# PURO storage and database experiment

The [results](../results/2026-12-16/puro-db/README.md) compare native Clust, an earlier Clust release build and handwritten Rust. The [checkpoint](../../docs/native-compiler-checkpoints.md#further-puro-work) lists the supported transformations and limits.

## Run

Use the repository root, an available Git history, Python 3.9 or newer, Cargo, Rust, Clang and its AddressSanitizer runtime. The runner needs a Unix platform with `wait4`. Keep the machine idle during timing.

```sh
python3 -B performance/puro-db/check_guards.py
python3 -B performance/puro-db/measure_db.py --builds 12 --runs 48
python3 -B performance/puro-db/sweep.py --rounds 24
python3 -B performance/puro-db/measure_db.py --report target/puro-db/timings.json
```

By default the driver builds the baseline from a temporary Git archive of `94fe487814d9b76aeb2ab2bb758447699fdac9c1`. Use `--baseline path/to/clust` to reuse an existing release binary from that revision. The current CLI and runtime are built in release mode. The optional `--previous path/to/clust` adds a second historical executable. For the published run this was the exact binary from the [field-path comparison](../results/2026-12-16/puro-graph/timings.json). It was an intermediate working tree, so this extra series requires that saved executable. The regular comparison works from Git history.

Select one task with `--only database`, `--only windows` or `--only backedge`. Single-task reports use the task name under `target/puro-db/`. Read the published samples with the following command.

```sh
python3 -B performance/puro-db/measure_db.py --report performance/results/2026-12-16/puro-db/timings.json
```

## Workloads

| Program | Operations | Rust controls |
| --- | --- | --- |
| [database.cl](database.cl) | Load 32,768 accounts and 300,001 invoices. Build a sorted primary key index and a secondary index of invoice chains. Update every 97th invoice, including logical deletions. Join, filter, group by 256 regions, sort with heapsort, perform 4,096 indexed lookups and one miss. | [database.rs](database.rs) uses exact reservations. The dense version retains the three account and four invoice fields used in the query, with a fixed array for sums. `--cfg full` retains all six and eight fields. |
| [windows.cl](windows.cl) | Materialize two 1,048,576-element sample buffers in sequence. Visit each by a different permutation. The first aggregate seeds the second stage. | [windows.rs](windows.rs) reserves one buffer and clears it for reuse. |
| [backedge.cl](backedge.cl) | Construct 300,001 parent/child pairs, read the parent through the child's weak reference and sum the results. | [backedge.rs](backedge.rs) uses `Rc::new_cyclic` and `Weak`. The tighter `--cfg borrow` version exploits the known lifetime and uses a scoped reference. |

The database is an in-process fixed-schema relational workload. It implements these operations directly. There is no SQL parser, persistence, transaction manager, network or concurrent request traffic.

The final report also includes the [earlier five workloads](../puro-graph/README.md) measured again with the same compiler. Run `python3 -B performance/puro-graph/bench.py --only time` and `python3 -B performance/puro-graph/bench.py --only tuned` after verification to regenerate those timing series.

## Input sweep and conditional updates

The [input sweep](sweep.py) compares the database against the same dense Rust implementation and the Git baseline. It shuffles the five input values within each round and rotates the order of the three executables for each input separately. This changes the access pattern and the fraction of invoices accepted by the predicate. Inspect a saved run using `python3 -B performance/puro-db/sweep.py --report target/puro-db/sweep.json`.

The [guard checks](check_guards.py) generate twelve tiny kernels. They enumerate every operand pair for each signed and unsigned 8-bit add, subtract, multiply, AND, OR and XOR. A wider calculation decides whether the result fits. Each iteration first skips the update and then enables it only when the operation fits. The script compares a rolling digest per kernel to Python in both overflow modes, with and without PURO. The [command tests](../../cli/tests/commands/puro_regions.rs) separately cover an actual overflow, wrapping, a skipped division by zero and a visible side effect.

## Controls and checks

The runner uses [the existing native harness](../puro-graph/bench.py) and [sampling helpers](../puro-study/study.py). Each application build is a separate compiler invocation with the destination removed and the toolchain already built. Release builds keep overflow checks on. Rust uses one code generation unit and optimization level 3. Clust runs with its Rust backend disabled. The `off` mode uses the current frontend with PURO disabled. The `before` mode uses the historical CLI with its optimizer enabled. The ordinary Rust row is the manually optimized implementation.

For each phase the driver shuffles a block of modes and rotates the starting position. It discards the first round, then records elapsed milliseconds, the process high-water mark in bytes and the mode's position within each round. Application times include process startup, input and output. The timed input is byte 81. Use process RSS for the cross-language comparison. Build RSS, if inspected, is specific to the processes observed by `wait4` and does not sum the toolchain's simultaneous allocations.

The [reference calculations](measure_db.py) use direct aggregation and Python sorting for the database, sums independent of traversal order for the two permutations and a scalar checksum for the object graph. Every executable is compared with this oracle on five input bytes. Timed runs must also match exactly. Each optimized Clust program is separately compiled with verified AddressSanitizer instrumentation. A separate [allocation probe](../logquery/probe.c) counts requests to Clust's realloc and calloc sites, records peak live payload and checks for zero retained bytes at exit. A failed first arena request must return 101 with no retained bytes. These probes are absent from timed builds.

Run the wider correctness suite separately before taking timings.

```sh
cargo test --locked --release -p clust-core --lib --tests
cargo test --locked --release -p clust --test commands -- puro_ weak
python3 -B performance/puro-graph/bench.py --only graphs
python3 -B performance/puro-graph/bench.py --only validate
```
