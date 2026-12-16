# Reproducing the PURO generalization study

The [research note](../../docs/puro-generalization.md) explains the transformations and their limits. The [archived report](../results/2026-12-16/puro-study/README.md) contains timings, counters, diagnostic checks and comparisons with Rust. [prototype.patch](prototype.patch) is an isolated experiment against `054240b160e346e7855c24dcaa0455ee4f00df64`. It changes no language syntax or runtime API.

## Test the current compiler

The [follow-up report](../results/2026-12-16/puro-ranges/README.md) tests the working compiler against the archived baseline and isolated prototype. Run these commands sequentially with the prerequisites below.

```sh
python3 -B performance/puro-study/ranges.py
python3 -B performance/puro-study/verify_ranges.py
```

Both scripts build the working release CLI. They reuse cached historical binaries only if the archived hashes match, otherwise they reconstruct the two historical builds from the pinned revision and patch. [ranges.py](ranges.py) writes `target/puro-fold/timings.json` and assembly for the original sum. It includes a runtime-only control on AArch64 that removes the unroll attachment while retaining the same LLVM instructions. [verify_ranges.py](verify_ranges.py) writes `target/puro-fold/validation.json`. It checks deep relay chains, compiler timings with PURO disabled, the existing billion-step generator, output and failures, historical IR and LogQuery allocation counts. Its reused historical fold checks call the working candidate `prototype` inside the nested decision records. Both JSON files identify the working compiler by SHA-256.

## Reproduce the isolated prototype

Use a 64-bit Unix machine with Python 3.9 or later, Git with that commit available, tar, the project's Rust and Cargo toolchain, locked dependencies and a compatible Clang with AddressSanitizer. Keep Python assertions enabled. Use a quiet machine. Run the following sequentially from the repository root.

```sh
python3 -B performance/puro-study/study.py --checks
python3 -B performance/puro-study/study.py
python3 -B performance/puro-study/application.py
python3 -B performance/puro-study/strategy.py
python3 -B performance/puro-study/capacity.py
python3 -B performance/puro-study/scale.py
python3 -B performance/puro-study/study.py --repeat
python3 -B performance/puro-study/summarize.py
```

With cached dependencies, `CARGO_NET_OFFLINE=true` avoids a registry connection. An optional `study.py --quick` smoke run uses one timed build and two executions per variant. The full repeat uses a second order seed of 75,229 after the initial 14,791. It rebuilds the two compilers and all five cases, retaining the original sample counts. Recompute the published tables without a compiler build with the following command.

```sh
python3 -B performance/puro-study/summarize.py performance/results/2026-12-16/puro-study
```

Each experiment creates a temporary tree from a Git archive, builds the baseline, applies the patch inside the archive and builds the prototype using the same paths. Both builds must have the same runtime archive. The scripts use the repository's [LogQuery input generator](../logquery/measure.py) and [phase parser](../logquery/phases.py). Keep these at the baseline revision when reproducing. The summarizer checks revision, patch digest and matching binaries across reports. Avoid mixing data from different runs. New JSON files go under `target/puro-study/`. Archived data and the working compiler are untouched.

| Script | Output | Question |
| --- | --- | --- |
| [study.py](study.py) | `measurements.json`, `repeat.json` or `smoke.json` | How do two forwarding functions, flat and nested rows, separate passes and 16 concurrent requests affect time and memory? |
| [checks.py](checks.py) via `study.py --checks` | `checks.json` | Do outputs, faults, cleanup, unsupported cases, suspension lifetimes and existing programs agree? |
| [application.py](application.py) | `application.json` | Can a LogQuery refactoring preserve both batch reductions? |
| [strategy.py](strategy.py) | `strategy.json` | How much comes from explicit reservation, and how much from changing an index calculation? |
| [capacity.py](capacity.py) | `capacity.json` | What happens when an output count is only bounded, including zero and sparse filters? |
| [scale.py](scale.py) | `scale.json` | What does analysis cost with many independent functions or a deep chain? What happens at 512 wrappers? |
| [summarize.py](summarize.py) | Standard output | What are the medians and paired time ratios? |

## Controls

- `off` runs the baseline with `CLUST_PURO=off`. `stock` and `prototype` run with default planning. The three use identical Clust input per primary case. Clust builds with `--release --overflow-checks=on`, a prebuilt runtime and unavailable Rust fallback commands. Separate `emit-llvm` runs require native code generation and collect decisions via `CLUST_PURO_EXPLAIN=1`.
- [reference.rs](reference.rs) uses `rustc --edition=2021 -Copt-level=3 -Coverflow-checks=yes -Ccodegen-units=1`. The basic versions build complete rows. The compact versions accumulate immediately or store a pair. The tuned lookup also reserves exactly 524,288 pairs and masks the index. The split Clust control writes two separate scalar arrays.
- [fold.cl](fold.cl) and [lookup.cl](lookup.cl) read a seed byte. A Python oracle follows the entire generated sequence and index trace. The nested and two-pass forms keep the same expected checksum. [retention.cl](retention.cl) generates tasks sharing a gate. Assertions verify both saved slices and child results. Instrumented variants also snapshot live storage before releasing the gate and after completion.
- [filter.cl](filter.cl) reads a threshold. Each hand-selected policy runs the same executable across four thresholds. The recount control repeats only a deterministic local predicate. Replaying a producer with visible effects or external reads would require an independent legality proof.
- Scale timings include `emit-llvm` and its output capture. The last control changes the iteration limit only inside the disposable prototype after all measurements. It runs once per mode to identify the cause of the diagnostic. This control is absent from the patch.

## Measurement boundaries

The harness discards one warm-up per mode, shuffles blocks with recorded seeds in the scripts and rotates within each block. A build sample removes the previous executable and times the full standalone command through linking with dependencies available. An execution sample includes startup, input reading, output and exit. Preparing files and comparing output happen outside the timer. Every timed program must return successfully with exact output and empty standard error.

Samples are `[wall_ms, max_rss_bytes, order_in_round]`. RSS comes from `wait4` on the measured process, normalized for macOS or Linux. For builds it does not sum the simultaneous memory of the compiler and linker. Scale samples are `[emit_ms, puro_ms, order_in_round]`. For each comparison, match the same round of both modes, divide elapsed times, then take the median. The reported interval uses equal-tailed order statistics from a binomial sign test with at least 95% nominal coverage for independent rounds. A single machine, thermal drift, multiple comparisons and short processes limit inference.

The [probe](../logquery/probe.c) runs separately on native IR redirected at vector `realloc` and `free` calls. It reports request count, cumulative requested sizes, maximum simultaneous requested capacity and remaining bytes. This excludes allocator overhead, temporary relocation, stacks, task frames and other runtime allocations. The counters assume a single execution owner and are unsuitable for parallel worker instrumentation. RSS is measured on the uninstrumented binary. The sanitizer runs add the LLVM function attribute and check that Clang actually inserted address checks.

The isolated compiler was also checked with the following commands in a patched baseline tree containing its example and performance fixtures.

```sh
cargo clippy --locked -p clust-core --lib -- -D warnings
cargo test --locked --release -p clust-core --lib puro::
cargo test --locked --release -p clust --test commands puro_ -- --test-threads=4
```
