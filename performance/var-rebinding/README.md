# var-rebinding

Micro-benchmarks for the [`var` rebinding research](../../docs/research/var-rebinding.md). They compare read-only, promoted, shadowed and write-back `var` parameters, class alias rebinding and task mobility, each with a hand-written Rust equivalent.

| File | Purpose |
| --- | --- |
| `generate.py` | Writes every `.cl` and `.rs` program in this directory. |
| `measure.py` | Builds each program at `-O3` with overflow checks off and times alternating runs. |
| `ir_variants.py` | Rewrites the emitted LLVM IR to model `noinline` callees and `noalias` parameters, then counts IR operations and times each variant. |
| `mobility_probe.rs` | Prints which functions `movable_tasks` accepts for each parameter form. |
| `async/` | Tasks that call a sync loop function with a promoted, shadowed or write-back parameter. |

Programs are grouped by the prefix before the first underscore: `array`, `axpy`, `class`, `promote` and `scalar`. Each Clust program and its Rust counterpart exit with the same checksum modulo 251.

```sh
cargo build --release --locked -p clust -p clust-runtime
python3 generate.py
python3 measure.py /tmp/var-rebinding 11
python3 ir_variants.py /tmp/var-rebinding-ir 11
```

`ONLY=<prefix>` limits `ir_variants.py` to one group. The results are recorded in the research document.

## Linked object workloads

Run the [scoped COLI comparison](linked_objects.py) on a quiet machine. Build the previous CLI and its runtime at `c3b7bc6` in a separate checkout. Keep each runtime beside its CLI. From the current repository root run

```sh
python3 performance/var-rebinding/linked_objects.py \
    --baseline ../previous/target/release/clust \
    --current target/release/clust \
    --output target/linked-objects.json
```

Add `--coli-only` for the same workloads with PURO disabled. The script runs two warm-ups and 18 measured rounds in rotating order. It checks every executable against a separate periodic checksum. The JSON file contains elapsed milliseconds and peak RSS in MiB for each process, including startup. Compiler timings cover `emit-llvm --release` without assembly or linking.

Use `--wide-sum` to accumulate in `i64` and take the remainder once after the loop. The default computes the remainder on every iteration using `i32`. Both versions have the same expected checksum. This comparison shows how a dependency between successive iterations affects the measured cost. The [recorded runs](../results/2026-12-31/coli-scopes/) include both accumulator variants in both compiler modes.

| Workload | Iterations | Control | Linked version |
| --- | ---: | --- | --- |
| Scope | 30,000,000 | Return from the branch using a separate local | Rebind the outer name and then update it |
| Setter | 20,000,000 | Spell out the guarded write and its counter updates | Call a setter with the same effects |
| Task | 200,000 | Transfer an owned holder and compute the increment from the result | Pass a linked holder, join and increment the original object |

Compare `prior` and `control` for a compiler change on identical source. Compare `linked` and `control` for the cost of the new source form using one compiler. The task control has equivalent numeric output but performs no update to a retained object. These small workloads isolate the changed paths and do not estimate server throughput.

## Parent work before a linked wait

Use the CLI and runtime at `919ab32` as the baseline for [parent_work.py](parent_work.py). Run from the repository root with each runtime next to its matching CLI.

```sh
python3 -B performance/var-rebinding/parent_work.py \
    --baseline ../previous/target/release/clust \
    --current target/release/clust \
    --output target/parent-work.json
```

Add `--coli-only` for the second mode. The [recorded runs](../results/2026-12-31/coli-parent/) use two warm-ups and 18 timed rounds with the same order rotation, per-process measurements and checksum validation as the linked object workloads above. The previous compiler accepts the immediate wait and rejects the delayed one. Each pair of current programs differs only in the position of `let saved = task.join();`. Both update the original object after the wait.

| Workload | Iterations | Child | Parent work moved before the wait |
| --- | ---: | --- | --- |
| Local | 150,000 | Yield and read a linked field | Run 16 arithmetic steps directly in the parent |
| Compute | 150,000 | Yield and read a linked field | Call a function with the same 16 arithmetic steps |
| Yield | 120,000 | Yield and read a linked field | Yield and increment an independent object |
| Timers | 16 | Sleep for 4 ms and read a linked field | Sleep for 4 ms and compute a remainder |
| Batch | 128,000 | Yield and read a linked field | Run the compute workload across 64 separate functions |

In the recorded builds, compute and batch dispatch the scalar helper to a worker. Local executes the same loop in the calling frame. Check for calls to `clust_worker_packet_v1` in the emitted LLVM IR when comparing different compiler versions.

The batch has 64 independent spawn sites in the compiler input. The program calls each function 2,000 times in sequence. Use it to compare emission cost and compiler memory on a larger input. It never has 64 children in flight.

Compare `prior` and `control` for the same immediate wait across compiler versions. Compare `linked` and `control` for the effect of delaying the wait on the current compiler. The timer pair measures overlapping waits on the owner-local scheduler. It does not measure parallel CPU throughput.

## Concurrent linked children

Run [sibling_tasks.py](sibling_tasks.py) from the repository root with the release CLI and matching runtime from `96272f8` as the baseline.

```sh
python3 -B performance/var-rebinding/sibling_tasks.py \
    --baseline ../previous/target/release/clust \
    --current target/release/clust \
    --output target/sibling-tasks.json
```

Repeat with `--coli-only`. The [measurements](../results/2027-01-02/coli-multi/results.md) use two warm-ups followed by 18 timed rounds with rotating order and an independently calculated checksum. The JSON files store timed rounds only. Compare `prior` and `control` for the same serial source across compiler versions. Compare `control` and `linked` for the effect of publishing all children before the first wait on the current compiler. Publication and wait order are fixed.

| Workload | Iterations | Concurrent children per group |
| --- | ---: | --- |
| Readers | 50,000 | Four readers of the same object through a holder |
| Wide | 6,250 | 32 readers of the same object through a holder |
| Writers | 100,000 | Two writers updating separate counters |
| Fields | 100,000 | Two writers updating different fields of one object |
| Timers | 16 | Four readers sleeping for 4 ms each |
| Batch | 48,000 | Four readers across 32 separate parent functions |

Except for timers, each child yields once. Readers and Wide each launch 200,000 children. Batch has 128 static spawn sites and four children in flight. Timers measure overlap on the local scheduler. No workload requires parallel execution on multiple CPU cores.

The script checks that the previous compiler rejects overlapping tasks with `E0950` and records whether both compilers produce identical LLVM IR on the serial input. It measures full batch builds separately with one warm-up and all six orders of the three variants. Each timed build includes Clang and linking. Its binary runs after the timer stops to verify the result. Use `--build-rounds 0` to skip this phase.

For the longer PURO repeat, add `--groups readers wide writers fields --rounds 12 --scale 10` and choose a different output file. This multiplies the iteration counts while keeping the number of tasks per group and their wait order fixed.
