# Object-oriented Todo

[Measurements and scope](../../results/2026-12-29/todo-objects/README.md)

## Collection API

[main.cl](main.cl) implements the same in-memory HTTP routes as the [flat router](../clust/main.cl). POST /todos assigns monotonically increasing IDs up to 4096. GET /todos lists live tasks in insertion order. GET, PATCH and DELETE /todos/{id} operate on one task. POST accepts a title. PATCH accepts a title or a boolean done field. Titles are nonempty validated JSON strings up to 126 bytes including their quotes and escapes. The synchronous C transport supports one connected client at a time.

The controller parses and validates requests. [TodoService](domain.cl) applies typed actions to a Todo through the TodoRepository interface. The [collection repository](repository.cl) stores an Array<Todo> with tombstones for deletion. It owns each title separately from the response snapshot. The writer implements TodoWriter and can emit the validated string token verbatim. Titles use owned byte arrays. No code in the service relies on row widths, byte offsets or JSON escaping.

From the repository root with the release CLI built, run the following commands to build the full application and compare it with the original, Hyper and the Darwin ARM64 replay. The runner needs Clang, Python 3, Cargo and the cached dependencies in the Axum lockfile.

```sh
target/release/clust check performance/todo/objects/main.cl
python3 -B performance/todo/objects/batch.py
TODO_PORT=8080 target/todo-objects/batch/objects
```

The last command starts the loopback server. Without TODO_PORT the program accepts HTTP through standard input. The batch runner checks response equivalence, invalid inputs, delimiter splits, deletion, independent mutations, the capacity limit and cleanup. It writes target/todo-objects/batch/batch.json.

## Concurrent P0 adapter

The equal-thread test uses the separate point API from the runtime study. The host supplies validated UTF-8 bytes and explicit positive IDs for POST /todos/{id}. It has no list route. [point.cl](point.cl) is a host fragment. The builder replaces the original memory function in a staged copy with the same unchanged domain module and a PointRepository adapter. The repository projects native rows into Todo snapshots and writes updates to the shared table while holding the existing shard lock. Response encoding reads the stored row under that lock. The Clust candidates share a single HTTP/JSON object, native runtime archive, stream owner and table implementation. The PostgreSQL path is outside this comparison.

The socket runner requires Darwin arm64, libpq development files, cached Cargo dependencies, sufficient descriptors for 1024 socket pairs and the P0 checkout at c5dabd5b56399eb577181c8972b8e3031a9978a7 with its release CLI. It looks for the equal-thread tools in the current repository or target/port/checkout. Supply another checkout with --p0. The collection application has no dependency on that checkout.

```sh
python3 -B performance/todo/objects/compare.py --p0 target/port/checkout
python3 -B performance/todo/objects/summarize.py performance/results/2026-12-29/todo-objects
```

The first command rebuilds controls by default. The recorded run used --controls target/port/equal-threads and the retained nativePuro.o under target/port/backend-comparison/pairs/release/build. This verifies control, compiler, source and handler hashes before rebuilding both Clust servers. The runner writes target/todo-objects/sockets.json after each round. The second command validates and summarizes the archived JSON files.

## Native PURO model study

For the historical baseline, run both controls above with
`CLUST_PURO_MODELS=0` in the environment. Without that override the current
CLI applies U13. Keep the two control directories intact. For a fresh P0 build, pass the directory
containing its single matching `out/nativePuro.o` to `--handler`. The two
runners must use the same domain and point adapter sources.

```sh
cargo build --offline --locked --release -p clust
cargo test --release --offline --locked -p clust --test compiler_modes
python3 -B performance/todo/objects/puro.py --p0 target/port/checkout
python3 -B performance/todo/objects/puro_summary.py performance/results/2026-12-31/todo-puro
```

The runner verifies frozen server, handler, runtime and client hashes. It
compiles only the candidate with the selected cumulative level. For example,
`--stages 2 4` measures M1+M2 and M1 through M4. The selector `--stages 0`
replays the current compiler with all model rules disabled. Each level writes
`target/todo-puro/mN/results.json`, including compiler decisions, controls and
individual measurements. The summary expects five completed 15-round files
named `m1.json` through `m5.json` in the supplied directory.

The socket test checks the number of threads in the running process.
The collection replay also checks a separate 2,144-request mutation stream
under AddressSanitizer. Only the single-threaded collection replay exercises
the managed row array. The [study](../../results/2026-12-31/todo-puro/README.md)
separates the two protocols.

Run `python3 -B performance/todo/objects/puro_probe.py` after the M5 run to
count guard hits in separate binaries. The probe inserts calls at LLVM
block entries, compiles the same P0 adapter with one worker and checks the
collection response hash. The counters are single-threaded. Never use these
instrumented runs for timing. Results go to `target/todo-puro/counts/counts.json`.

## Interprocedural model lifetimes

The [M6 comparison](../../results/2026-12-31/todo-lifetimes/README.md)
adds the frozen M5 executable to every rotation. Keep the controls above
and both M5 binaries in `target/todo-puro/m5`. For a fresh experiment
without a saved M5 build, first run `puro.py --stages 5` and its probe
with the same release compiler. Each probe checks the recorded compiler
hash. Preserve the output of the M5 probe before changing compiler builds.

```sh
python3 -B performance/todo/objects/puro.py --stages 6 --rounds 36
python3 -B performance/todo/objects/puro_probe.py --stage 6
python3 -B performance/todo/objects/puro_summary.py performance/results/2026-12-31/todo-lifetimes
```

The measured server must use the original domain and adapter. The runner
checks their hashes and verifies the M5 allocation counters on replay.
For a new report, copy `target/todo-puro/m6/results.json` as `m6.json`
to a separate directory and run the summary there. Use complete multiples
of 18 socket rounds. The M6 counters go to `target/todo-puro/counts-m6/counts.json`.

## Collection optimization study

Keep the M6 controls and their JSON files as described above. Run the
following from the repository root on Darwin arm64. Execute stages in
order so the collection runner can validate and reuse the preceding
executable and its allocator counts.

```sh
cargo build --offline --locked --release -p clust
cargo test --release --offline --locked -p clust --test compiler_modes
for stage in 7 8 9 10; do
    python3 -B performance/todo/objects/puro.py --stages "$stage" --rounds 36
    python3 -B performance/todo/objects/puro_probe.py --stage "$stage"
done
python3 -B performance/todo/objects/puro_routes.py --stages 6 7 8 9 10 --rounds 42
python3 -B performance/todo/objects/confirm_collection.py
python3 -B performance/todo/objects/collection_pressure.py
python3 -B performance/todo/objects/check_model_slots.py
python3 -B performance/todo/objects/collection_summary.py performance/results/2026-12-31/todo-collection
```

The last command checks the archived [measurements](../../results/2026-12-31/todo-collection/README.md).
For a fresh comparison, put the original `m6/results.json` in a sibling
`todo-lifetimes` folder as `m6.json`. Copy the new `mN/results.json`,
`counts-mN/counts.json` and `routes/routes.json` from `target/todo-puro`
as `mN.json`, `mN-counts.json` and `routes.json` respectively. Also copy
`m10/confirmation.json` and `pressure/pressure.json` into that directory.
The confirmation repeats the final comparison in both launch directions.
The pressure run holds the operation counts fixed at three live-set sizes.
The handoff test links wrappers around the generated allocation and drop
helpers and transfers ownership across four threads under sanitizers.

Each stage rotates the collection builds for 120 rounds. The two flat
controls distinguish the original target from improvements available to
both programs. Each separate network rotation uses 36 rounds of all six
servers at three widths. The point adapter only exercises rules M1 to M6.
Route timing uses the original IR with a separate diagnostic transport.
Do not use the probe executables for the main throughput comparison.

## Generalized model plans

The [C++20 collection reference](reference.cpp) uses the same C transport
and bounded HTTP/JSON profile as the Clust application. The
[generalization runner](../../universality/README.md#cumulative-model-study)
checks both implementations on valid requests, rejected requests and
split header delimiters. It also compares the canonical stream with Rust
Hyper and the trusted-input ARM64 program. Read
[the stage report](../../results/2026-12-31/model-study/README.md) for
both flat comparisons and the separate Hyper adapter check.
