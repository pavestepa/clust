# PURO across five workloads

[Research plan](../../docs/native-compiler-checkpoints.md#puro-across-five-workloads) · [Measurements and limitations](../results/2026-12-26/puro-universality/README.md)

The [December 26 baseline](../results/2026-12-26/puro-default/README.md) uses T1–T4. Native Clust now also runs [A8.4](#a84-reuse-and-cost) by default.
The historical control named `puro` sets `CLUST_PURO_TRIALS=''` to retain
the original checked PURO for paired comparisons and the manual IR follow-up.
Use [the default comparison](#native-compiler-trials) to test the current CLI.

Which costs can the current compiler remove without application-specific hints?
Compare native Clust on identical source with PURO disabled and enabled first.
Use Rust, C++ and handwritten Darwin AArch64 kernels to estimate the remaining
gap. Repeat the work with transport, different input distributions and isolated
changes. Track regressions for each rule and for the selected combination.
The scripts never change the compiler defaults.

## Reproduce

Use macOS on Apple Silicon, Python 3.9 or later with assertions enabled, Apple
Clang, Rust and Cargo. Build from the repository root with the usual target
directory. The first command populates the Cargo cache and creates the verified
bootstrap IR required by the graph fixture. The measurement tools build offline.

```sh
cargo build --release --locked -p clust -p clust-runtime
study=performance/universality
out=target/puro-universal
python3 -B "$study/test_study.py"
python3 -B "$study/measure.py" --quick
python3 -B "$study/measure.py" --reuse --gib
python3 -B "$study/report.py" "$out/samples.json" "$out/summary.csv"
python3 -B "$study/followup.py"
python3 -B "$study/report.py" "$out/followup.json" "$out/followup.csv"
python3 -B "$study/self_emit.py"
python3 -B "$study/self_diff.py"
```

Run serially on an idle host. A quick run builds and checks the kernels, then
runs one discarded and one measured round in `quick.json`. The main run writes
`samples.json`. Omit `--reuse` to rebuild. Reuse verifies compiler, runtime,
source, fixture and executable hashes. Omit `--gib` to skip the 1 GiB file.
The runner creates the file under the ignored output directory. It can be
removed after the run. The separate compiler check stages the full package,
uses one temporary LLVM file at a time and requires memory for self-compilation.
The portable [tests](test_study.py) and the report command on archived JSON
need only Python. The report checks for incomplete or unbalanced rounds.
Its CSV compares every variant with off and PURO. The console also gives
paired ratios against the external references and the transport controls.

## Contracts

[Clust](kernels.cl), [Rust](reference.rs), [C++](reference.cpp) and
[ARM64](kernels.s) implement the same five synchronous exports. Each accepts
one borrowed byte range and returns a 64-bit result. The [driver](driver.rs)
links one implementation at a time. Inputs remain valid through each call.
[Independent models](corpus.py) generate the expected results, including
incomplete frames, zero lengths, overlapping candidates, SIMD tails, cycles,
repeated edges and disconnected vertices. The graph reader requires validated
CSR. All other kernels handle incomplete trailing records as described below.

| Kernel | One invocation | Observable result |
| --- | --- | --- |
| ClustKV | A fresh zeroed table with 4,096 slots. Four-byte operations carry a 12-bit key, two-bit opcode and byte value. SET, DELETE and two GET encodings share the same order. Skip short tails. | Sum the value before each operation times its one-based byte position. Zero represents absence. |
| ClustMQ | Read a topic and length byte, then that many payload bytes. Select topics congruent to one modulo four. Stop at an incomplete frame. | Sum selected payloads and a term weighted by frame position and length. |
| ClustLog | Count LF-separated records containing the literal `ERROR`, once per matching record. Accept a final record without LF. | Count only. The line-oriented source uses the existing [LogQuery](../logquery/main.cl) search functions. The [direct variant](direct.cl) and the external references skip to candidate bytes and skip matching rows. |
| ClustWorld | Packed byte columns for positions and velocities. Copy positions, advance 32 ticks modulo 256 and ignore an unmatched trailing byte. | Sum each final position times its one-based entity index. Initialization and checksum are timed. |
| Compiler | Breadth-first traversal of a CSR graph. The fixture extracts named direct calls between `clust_frontend` and `clust.fN` functions in the verified bootstrap module. Keep the first edge per caller and target. | Sum each one-based node ID times its one-based discovery rank. The queue follows [COLI reachability](../../compiler/src/coli/suspension.cl). Graph construction and validation precede timing. |

## Comparison boundaries

The [build](build.py) uses the native Clust release compiler with explicit
`CLUST_PURO=off` or `optimize`. Both have checked arithmetic, the same export
ABI and no source-to-Rust step. Clang compiles LLVM IR and C++20 with
`-O3 -mcpu=native`. Rust uses optimization level 3, native CPU, one codegen
unit and checked arithmetic. The `*-wrap` diagnostics turn off arithmetic
overflow checks only in each respective kernel build. C++ and ARM64 use
unsigned machine arithmetic. Corpus sums fit. The common Rust host stays
checked. No build uses cross-language LTO. Assembly uses libc for dynamic
storage in World and graph. It provides one reference implementation, with
no guarantee of a performance ceiling.

| Case | What the timer includes |
| --- | --- |
| CPU | Repeated calls on one resident fixture with the result checked every time. Each process first makes an untimed call. |
| Socket | A client and one [framed owner](../../runtime/src/io/readiness/framed.rs) thread serve 32 preconnected Unix pairs using kqueue. Each turn sends 32 KV batches and checks 32 replies. One turn warms the connections. Both policies use fusion. Only `socket` enables indexed persistent reads and prepared sends. |
| Handoff | A producer and one worker exchange eight owned batches over bounded Rust channels with acknowledgements. The timer includes the worker drain. The `copy` control clones each outgoing batch. This tests explicit host ownership transfer. |
| Stream | Read 256 separate 4 MiB blocks into one reused buffer. Each block ends at LF. Validate the final total and EOF. File creation and opening precede timing. The OS may cache the file. |

[Measurement](measure.py) discards a full warm-up round, rotates modes within
each workload and reverses workload order between rounds. Each sample starts
a fresh process. Throughput divides fixed work by median elapsed time. The
[report](report.py) also takes the median of within-round throughput ratios
and estimates percentile intervals from 5,000 deterministic paired resamples.
These exploratory intervals capture variation within one run. They do not
correct for multiple comparisons, thermal drift or other hosts. Peak RSS and
CPU cover the whole child process. The elapsed timer covers the workload.
Reported microseconds per call are amortized times, including for concurrent
transports. They are unsuitable for inferring individual request latency.

The [allocation probe](../logquery/probe.c) intercepts only vector reallocations
and frees in separately compiled Clust IR. It reports calls, cumulative requested
bytes, peak live payload and remaining payload. Every measured call must release
all vector payload. These counts exclude host memory and allocator metadata.

## Follow-up and compiler checks

[Follow-up experiments](followup.py) change one variable at a time. The
`bounded` diagnostic edits a copy of the benchmark IR after checking the
fingerprints of the exact payload loop and its sole caller. The unsigned
one-byte length proves that no partial sum can exceed 255 × 255. Only that
overflow branch is bypassed. A changed definition requires a new review.
The other changes use Clust source. One reserves the destination before a
known-length copy. Another reads the high byte of an already validated word
first. Do not apply that reorder to potentially invalid inputs without
preserving the first observable fault.

[Self-emission](self_emit.py) runs the existing Clust and Rust compiler
implementations on the same staged compiler sources. Both emit checked release
LLVM with PURO on and off in two opposite orders. Verify SHA-256 equality per
mode across drivers and rounds. Wall time includes process startup through
emission to a temporary file. Hashing, downstream Clang compilation and
linking are excluded. This measures the cost of applying PURO during compilation.
The driver binary itself stays fixed. The [IR comparison](self_diff.py)
repeats native emission with optimizer explanations enabled, checks both
outputs against the timed hashes and compares corresponding lines. It
records up to ten examples in `self-diff.json`. Both large temporary files
are removed when the audit exits.

## Native compiler trials

[Results, scope and decisions](../results/2026-12-26/puro-trials/README.md) · [All comparisons](../results/2026-12-26/puro-trials/comparison.csv)

Run the following on Darwin arm64. The first build regenerates the verified
release compiler. The second builds the comparison binaries and restores
the exact 2,130-node compiler graph used before T1. Omit `--graph-from`
to study the current compiler graph instead. Preserve any previous raw
measurements before reusing the output directory.

```sh
cargo build --offline --locked --release -p clust -p clust-runtime
study=performance/universality
archive=performance/results/2026-12-26/puro-trials
python3 -B "$study/build.py" --graph-from "$archive"
python3 -B "$study/trials.py" default
python3 -B "$study/recheck.py" --default
python3 -B "$study/compile_trials.py" --default
```

The `default` series removes both PURO selectors. It requires the same
IR and decisions as explicit `t1,t2,t3,t4`, with no T5 decision. It times
the original PURO, the default, the default with T5, PURO disabled, Rust,
C++20 and handwritten ARM64 in the same rounds. Inspect
`target/puro-universal/trial-default.csv` for the results. The default recheck
reuses those binaries over three complete rotations on KV, MQ and transport
cases. It writes `recheck-default.csv`.

To reproduce the earlier individual experiments with the same build, continue
in the same shell.

```sh
for flags in t1 t2 t3 t4 t5 t1,t2,t3,t4,t5
do
    python3 -B "$study/trials.py" "$flags" || exit 1
done
python3 -B "$study/recheck.py"
python3 -B "$study/compare_trials.py" target/puro-universal
python3 -B "$study/verify_trials.py" "$archive"
```

[Trials](trials.py) requests native compiler decisions using
`CLUST_PURO_TRIALS`. It compiles the identical source file with arithmetic
checks on, verifies the disabled output against the control, checks the
selected decisions and runs 688 independent model comparisons per variant.
`--compiler PATH` selects a development compiler while leaving the release
control frozen. The optional `--quick` flag is for smoke checks only.
The allocation instrumentation runs in a separate executable.

T3 includes the T1 proof. Explicit lists containing T3 time a T1-only control called
`scalar` in the same rounds. LLVM can still auto-vectorize that control.
The [recheck](recheck.py) runs the already measured T2, T4 and T5 binaries
together in three full rotations. The [comparison tool](compare_trials.py)
rejects mixed fixtures, control executables and partial runs. It can also
regenerate the archived table directly from the six trial JSON files.

[Release verification](verify_trials.py) checks seven IR hashes against the
selected archive and recompiles matching IR to verify object files against
the local trial builds. It requires the same source paths and compiler
inputs. Different versions or paths can change the IR and should be
reviewed separately. The original measurements used incremental development
builds. The release check binds them to the finished native compiler.

For the wider corpus, run the [parity checker](../bench/puro/corpus.py)
with `CLUST_PURO_TRIALS=''` and `--reference-puro` pointing to the saved
pre-trial CLI. This keeps the historical controls identical. Pass the
resulting `--corpus target/parity/default-emission.json` to
`verify_trials.py` to compare all five rules enabled with the checked
pre-T1 control. This also verifies the previous diagnostics on rejected
programs.

Two optional diagnostics use the existing trial outputs. Run each on an
otherwise idle machine.

- [Layout](layout.py) requires a completed `recheck.py` run. It verifies
  that PURO, T2 and T4 have identical MQ instructions after local label
  normalization. If their entry offsets modulo 64 are distinct, it rebuilds
  each at each observed offset by adding padding before the symbol, checks
  the linked addresses, runs the model suite and times the three MQ cases.
  This changes the layout of neighboring code as well. It is an experiment
  on generated assembly, separate from the five compiler transformations.
- [Compilation cost](compile_trials.py) uses the results of `trials.py default`
  with `--default`, or the historical `verify_trials.py` output without that
  flag. Pass `--before` with the pre-adoption CLI to include it as a control.
  All modes compile the same five-kernel module to checked release LLVM.
  The runner discards one warm-up, rotates the order four times for default
  comparisons or twice for historical trials, and checks each IR digest. It includes CLI startup, parsing,
  verification, planning and output to a temporary file. It excludes
  hashing, Clang and linking. RSS covers the whole compiler process.

## Semantic planning

Use the [stage plan](../../docs/native-compiler-checkpoints.md#semantic-planning) and [design](../../docs/semantic-planning.md). Preserve a release CLI from `8eb6aeb` as `target/semantic/baseline` before building the branch. Both builds use the locked dependencies. Run from the repository root on an idle Apple Silicon machine.

```sh
cargo build --offline --release --locked -p clust -p clust-runtime
python3 -B performance/universality/semantic.py prepare --compiler target/semantic/baseline
python3 -B performance/universality/semantic.py s0
```

Repeat the last command with each implemented cumulative stage. The [runner](semantic.py) uses the frozen CSR corpus, verifies all five canonical fixtures, builds the checked T1–T4 PURO, checked Rust, unsigned C++ and ARM64 controls once, and checks their hashes before each run. Each candidate must reproduce baseline IR with the selector unset. S0 must also emit identical IR when selected. The harness checks every timed result and 1,040 independent examples per binary before timing. Use the same input path throughout because fault sites embed paths.

The ten CPU cases include the five original workloads, long and short messages, an odd entity count, a large KV batch and noisy logs. There are 15 rotating rounds for each primary case and ten for each extra case after warm-up. In each CSV row a ratio above one favors the candidate over the named implementation. The interval uses the existing paired bootstrap. JSON files retain samples and build metadata. These are isolated CPU workloads using the common Rust driver. Neither the network stacks nor an entire compiler are compared by this command.

Reproduce all stages in the same working directory after preparation. Keep the two compiler binaries separate. The [results](../results/2026-12-26/semantic/README.md) distinguish the stage-by-stage measurements from follow-up controls.

```sh
for stage in s0 s1 s2 s3 s4 s5 s6
do
    python3 -B performance/universality/semantic.py "$stage" || exit 1
done
python3 -B performance/universality/semantic_parity.py
python3 -B performance/universality/semantic_controls.py
python3 -B performance/universality/semantic_self.py
```

- [Incremental updates](incremental.cl) use a separate [driver](incremental.rs) for S5 and S6. Each batch contains 1,024 three-byte updates and two trailing bytes. The oracle recomputes the sum after every write. In each of 12 measured rounds the implementations alternate execution order. Different call counts keep the fast implementation measurable. The observation counts and medians are stored under `build.incremental` in the stage JSON.
- [Parity](semantic_parity.py) replays the 68 source paths in the archived T1–T5 inventory. It compares current default and S0 output to the frozen release CLI and records changes at S6.
- [Additional controls](semantic_controls.py) use 18 rotating rounds for LLVM emission and check the recorded IR digest on every run. On a dot-product capable Apple ARM64 machine, a second comparison replaces only the selected World loop with a [handwritten inner routine](semantic_world.s) for 20 paired rounds. A separate lowered threshold exercises the checked fallback. The [fault probe](semantic_probe.c) instruments only the test objects and compares allocator calls, cleanup, status and diagnostics. Additional inputs change trip counts, literal bytes, delimiter and the number of table lifetimes.
- [Self-emission](semantic_self.py) compiles the entire staged compiler to LLVM once per mode. It is an exploratory time and RSS check. A single observation cannot establish an end-to-end build budget.

## Conditional analysis before COLI

Use the [U checkpoints](../../docs/native-compiler-checkpoints.md#generalizing-semantic-planning-before-coli) and [results](../results/2026-12-26/universal/README.md). Preserve the checked release CLI from `8eb6aeb` as `target/semantic/baseline` and the S6 release from `15be012` as `target/semantic/frozen-s6`. The control preparation records hashes for both. The archived T1–T4 binary hash is checked to prevent accidental substitution. Build the current branch in release mode. Keep the same working directory and avoid other loads during measurement.

```sh
set -e
cargo build --offline --locked --release -p clust -p clust-runtime
python3 -B performance/universality/semantic.py prepare --compiler target/semantic/baseline
python3 -B performance/universality/universal.py prepare
python3 -B performance/universality/equivalent.py prepare
for stage in u0 u1 u2 u3; do
    python3 -B performance/universality/universal.py "$stage"
    python3 -B performance/universality/equivalent.py "$stage"
done
python3 -B performance/universality/semantic_parity.py --early
python3 -B performance/universality/universal_checks.py
python3 -B performance/universality/semantic_self.py --early
```

[The canonical run](universal.py) and [the alternate run](equivalent.py) use identical input bytes, expected results and external controls. The latter builds [different source forms](equivalent.cl) for three Clust kernels and recompiles both frozen Clust controls on that module. The original KV and graph code stay in both modules as controls. The Rust, C++ and ARM64 objects remain fixed. The extra S6 executable makes six participants. Each takes each position three times on the original fixtures and twice on the five variations after warm-up.

Look for `u0` through `u3` and `alt-u0` through `alt-u3` under `target/semantic`. Each JSON file contains raw process observations and build metadata. The corresponding CSV lists medians per call, within-round throughput ratios to the named reference, bootstrap intervals and process RSS. A ratio above one favors the candidate. Keep ratios within their own series. The extreme speedup for an equivalent source can reflect a much slower baseline on that source.

The [release checks](universal_checks.py) require identical IR for each recorded stage and source, then exercise lower diagnostic guard thresholds, the allocator failure harness, renamed variants and a forwarded table sum. A separate World comparison replaces just the inner arithmetic with [the matched ARM64 routine](semantic_world.s). The early parity and self-emission options preserve the previous S measurements under separate filenames. Use the same-branch default as the control for the cost of enabling analysis.

For the supplementary self-emission pairs run the command below four times in the same directory after `semantic_self.py --early`. Select `u3` on runs one and four and leave the selector unset on runs two and three. The recorded pairs use the same clean Clust environment, wall clock through process exit, `wait4` peak RSS in bytes and output digest as the first self-emission. Each output must match the default module.

```sh
CLUST_RUSTC=/missing CLUST_CARGO=/missing target/release/clust emit-llvm \
  "$PWD/target/semantic/self-input/driver.cl" --release --overflow-checks=on \
  > target/semantic/repeated.ll
```

## Typed symbolic analysis

The [V checkpoints](../../docs/native-compiler-checkpoints.md#typed-symbolic-analysis) extend the U3 compiler. [Results and raw samples](../results/2026-12-26/symbolic/README.md) include all five original and five additional inputs for each source form. The seventh participant is the frozen U3 build. Before rebuilding, keep the two earlier controls described above and preserve that U3 release CLI as `target/semantic/frozen-u3`. Its binary hash must match `compiler` in [the U3 checks](../results/2026-12-26/universal/universal-checks.json). The U3 snapshot came from the working tree after S6. The S6 commit alone cannot reproduce that binary. Archived CSV reduction only needs the JSON and Python.

Run serially on an idle Apple Silicon host from the repository root. The [stage driver](symbolic.py) prepares U3 controls for both Clust modules and checks their hashes against the U archive. It verifies all control modules before each run. Each stage measures both modules. Each participant appears in each position three times on the main fixtures and twice on the variations. The raw samples and CSV files are written to `target/semantic`.

```sh
set -e
study=performance/universality
out=target/semantic
cargo build --offline --locked --release -p clust -p clust-runtime
python3 -B "$study/semantic.py" prepare --compiler "$out/baseline"
python3 -B "$study/universal.py" prepare
python3 -B "$study/equivalent.py" prepare
python3 -B "$study/symbolic.py" prepare
python3 -B "$study/observations.py" u3 --compiler "$out/frozen-u3"
for stage in v0 v1 v2 v3; do
    python3 -B "$study/observations.py" "$stage"
    python3 -B "$study/symbolic.py" "$stage"
done
python3 -B "$study/semantic_parity.py" --symbolic
python3 -B "$study/symbolic_checks.py"
python3 -B "$study/symbolic_replay.py"
python3 -B "$study/symbolic_cost.py"
python3 -B "$study/semantic_self.py" --symbolic
clang -O0 -Wno-override-module -c "$out/self-v3.ll" -o "$out/self-v3.o"
clang -O2 compiler/io.c "$out/self-v3.o" -o "$out/self-v3"
python3 -B "$study/symbolic_checks.py" --bootstrap --compiler "$out/self-v3"
```

- [Typed inputs](observations.cl) are built from bytes inside Clust. The [independent model](observations.py) checks 792 cases per build. A diagnostic copy lowers both reduction guards to 16 to exercise the checked paths on small arrays.
- [Release checks](symbolic_checks.py) require exact IR matches, compare allocator traces and normalized assembly, time the six readers together with construction and cleanup, and repeat the graph, MQ and matched World comparisons. The additional [cost study](symbolic_cost.py) forces either or both guards to zero in separate diagnostic copies. Only the original V2 and V3 columns are production compiler outputs for those selectors.
- [Replay](symbolic_replay.py) checks the changed programs from the 68-source comparison. The Todo server uses ordinary standard input and output. A second version of the dot product bounds the generator and iteration count so the checked loop can be reached.
- The [self-emission check](semantic_self.py) saves the V3 compiler module for an additional bootstrap round. The resulting executable must reproduce the measured application modules and typed examples. This compares output, independent of the speed of the executable built at `-O0`.

For the eight additional process trials, start a fresh Python process for each call to `symbolic_checks.timed_observations()` after the release checks. Keep every result including slow runs. Use `report.paired(run["samples"]["v2"], run["samples"]["v3"])` for the extra `v3_over_v2` entry in each trial. The in-process medians include Python call overhead. Compare variability across processes separately from the within-process intervals.

To regenerate a CSV without building the historical CLIs, copy the corresponding JSON to a scratch directory. From the repository root run the following command with that copy. Use an empty prefix for the original source or `alt-` for the alternate one.

```sh
PYTHONPATH=performance/universality python3 -B -c \
  'from pathlib import Path; from symbolic import summarize; summarize(Path("target/semantic/v3.json"), "")'
```

## LIRA, SEAL and ARCO

See the [A checkpoints](../../docs/native-compiler-checkpoints.md#lira-seal-and-arco) and [full comparisons](../results/2026-12-27/architecture/README.md). Keep the three original Clust releases required by the V procedure and a fourth executable at `target/semantic/frozen-v3`. Its digest must match the release CLI in [symbolic-checks.json](../results/2026-12-26/symbolic/symbolic-checks.json). U3 and V3 are working tree snapshots. Preserve them before replacing the local release executable. The hashes prevent silently substituting a later build. The current selectors can reproduce old application outputs, but compiler timings require the actual archived executables.

Run these commands from the repository root on an idle Apple Silicon host. The measurement tools use the existing graph, paired validation and checked arithmetic settings. If the V control directory is intact and its hashes pass, the first four prepare commands can be skipped.

```sh
set -e
study=performance/universality
out=target/semantic
cargo build --offline --locked --release -p clust -p clust-runtime
python3 -B "$study/semantic.py" prepare --compiler "$out/baseline"
python3 -B "$study/universal.py" prepare
python3 -B "$study/equivalent.py" prepare
python3 -B "$study/symbolic.py" prepare
python3 -B "$study/architecture.py" prepare
for stage in a0 a1 a2 a3; do
    python3 -B "$study/architecture.py" "$stage"
done
python3 -B "$study/architecture_checks.py" check
python3 -B "$study/architecture_checks.py" time
python3 -B "$study/architecture_checks.py" bootstrap
```

[The stage runner](architecture.py) measures eight implementations on the original and alternate Clust sources. The other implementations stay fixed. Each participant occupies each position three times on main inputs and twice on variations. Raw JSON and the matching CSV files use the selector name and an optional `alt-` prefix. To regenerate one CSV from archived data alone, copy the JSON to scratch first and call `architecture.summarize(path, prefix)` with a `pathlib.Path` and the matching prefix.

[The checks](architecture_checks.py) replay 68 ordinary sources and execute [the typed fixture](planning.cl) on 804 inputs per selector. They also compare allocator failure traces, recheck all measured modules and compare exported assembly. Additional measurements use the identical A3 and V3 executables in 30 alternating pairs. A [diagnostic C harness](architecture_probe.c) invokes the separately compiled word sum on prepared arrays. Only the name and linkage of that private function change. This harness assumes the checked private signature and vector descriptor verified in the emitted IR. The primary five-workload benchmark uses the original public ABI throughout.

The compile study measures eight compiler modes in 16 rotating rounds. It records wall time through LLVM emission and peak process RSS. The bootstrap check stages the compiler once, emits its IR under each selector and uses the A3 module to construct another compiler. It verifies the measured programs and checks byte-for-byte reproduction of the complete A3 compiler module. Its unoptimized verification executable is excluded from throughput measurements.

## Automatic service selection

[The F0 and F1 runner](service.py) repeats both source forms, all five regular cases and the five variations, adding a frozen A3 control to the preceding comparison. Each of the nine executables occupies each position three times in a main case and twice in a variation. The runner verifies the earlier control hashes and runs the same 1,040 oracle checks for each candidate module. It records offers and compares object bytes with A3. This is a regression check for code without a stream owner.

Use the retained `target/semantic` controls from the [architecture experiment](#lira-seal-and-arco), including its A3 applications. From the repository root run each stage separately with other measurements idle.

```sh
python3 -B performance/universality/service.py f0
python3 -B performance/universality/service.py f1
```

See the [joint report](../results/2026-12-27/services/README.md) and [concurrent service procedure](../todo/README.md#automatic-service-selection). The [archive checker](../results/2026-12-27/services/verify.py) reproduces the CSV tables without the original compilers or executables.

### Direct byte transfers

[The F2 runner](buffers.py) adds the frozen F1 application and verifies both F1 and A3 against retained binaries. Keep the same `target/release/libclust_runtime.rlib` as the F1 study for this CPU-only driver. Build the new networking runtime separately for the [service comparison](../todo/README.md#direct-byte-transfers). Run `python3 -B performance/universality/buffers.py` from the repository root with other measurements idle. The runner records 30 main rounds and 20 variation rounds for ten implementations in each source form. The [archive](../results/2026-12-27/buffers/README.md) includes the object comparison and the raw samples.

### Pricing direct access

Run `python3 -B performance/universality/selection.py` from the repository root with the [F2 controls](#direct-byte-transfers) still in place. The runner adds F2, checks the frozen binaries and runtime library, then compares checked F3 IR and object bytes against F2 in both source forms. There are 33 main rounds and 22 variation rounds for eleven implementations. With 1,040 oracle checks per candidate module the [study](../results/2026-12-27/selection/README.md) also tests that code without an applicable host contract remains unchanged. See [reproduction and verification](../todo/README.md#pricing-direct-access).

## Related lengths, helper effects and representation costs

The [A4–A6 archive](../results/2026-12-27/advance/README.md) extends the F3 series. Keep the F3 compiler, original executables, release runtime library, fixtures, and both generated sources from the preceding series. Each checkpoint rechecks the frozen controls, compiles both source forms, validates 1,040 cases per source and rotates all implementations. The runner stops on changed control hashes. The A5 rotation needs A4 and the A6 rotation needs both earlier stages.

From the repository root, run one selector at a time. Follow each CPU comparison with its [Todo run](../todo/README.md#cumulative-selectors-after-f3) before advancing. Use a compiler that supports the selector. To time application behavior, the stage driver only emits checked LLVM IR. Clang builds all timed Clust objects at the same optimization level.

```sh
python3 -B performance/universality/advance.py a4 --compiler target/release/clust
```

Repeat for `a5` and `a6`. The raw samples and tables are under `target/semantic` with `alt-` marking the equivalent sources. Variants cover short and long messages, a world tail, a larger table and noisy logs. The graph operation follows the compiler's ordered traversal. The CPU numbers exclude surrounding service and compiler work.

After all rotations, run the focused checks against one release compiler.

```sh
python3 -B performance/universality/advance_checks.py
python3 -B performance/results/2026-12-27/advance/verify.py --compiler target/release/clust
python3 -B performance/results/2026-12-27/advance/verify.py
```

The [probe](advance_probe.c) checks allocation order and cleanup in separately instrumented modules. The graph probe observes each dequeued node. Repeated static-size calls pass a literal-size descriptor to an inlined copy of the validated reduction. Dynamic and mixed calls retain the actual length. All timing samples use uninstrumented allocation paths. The optional release verifier uses the generated inputs retained by the Todo runs. With no arguments the verifier recomputes the archived tables from the raw observations.

## A7 release review

Use the [archive verifier](../results/2026-12-28/review/verify.py) to regenerate all six tables in a temporary directory, compare them byte for byte and check the recorded identities and compiler reproduction evidence. Run it from the root with assertions enabled.

```sh
python3 -B performance/results/2026-12-28/review/verify.py
```

To recheck the [decisions before and after the edit](../results/2026-12-28/review/edits.json) with the exact compiler used for the archive, append `--compiler target/release/clust` to the verification command. This requires the original generated kernel source. The verifier also compares IR with explanations enabled and disabled.

For fresh timings use an idle Darwin ARM64 host, the measured A7 release CLI at `target/release/clust`, the [A4–A6 controls](#related-lengths-helper-effects-and-representation-costs), their raw runs, and the [Todo controls](../todo/README.md#cumulative-selectors-after-f3) from that checkout. Preserve the generated sources, fixtures, application executables and dependency artifacts under `target`. The stage runner checks frozen hashes, so a clean checkout alone can verify the archive but cannot recreate historical compilers. Run the following in sequence.

```sh
python3 -B performance/universality/review.py
python3 -B performance/todo/review_bench.py network
python3 -B performance/todo/review_bench.py application
python3 -B performance/todo/review_bench.py cost
python3 -B performance/universality/review_builds.py
python3 -B performance/universality/review_checks.py variants
python3 -B performance/universality/review_checks.py validate
python3 -B performance/universality/review_checks.py bootstrap
```

The [CPU driver](review.py) extends the previous rotation with A7. The [build driver](review_builds.py) extracts each kernel in isolation and checks a full build and a changed result in the same temporary workspace. The Todo case also links the executable and checks the edited store limit. Rust incremental compilation uses a fresh directory per pair. Clust re-emits the module. All separate compilation steps are timed with the same clock. Peak RSS is the largest child peak in each build. Use `--case graph` or `--case todo` for a single build experiment. Only a complete run produces the comparison table.

The [release checks](review_checks.py) compare the affected rules against both an earlier policy and an identical-IR control, run programs with independent output models, then check the exact bootstrap package. The final step builds the compiler again and compares the entire re-emitted module and nine smaller modules. It requires the matching release build directory under `target/release/build/clust-native`. A changed bootstrap module must undergo a new review. Outputs are under `target/semantic/review` and `target/service/review`. See [results and release decisions](../results/2026-12-28/review/README.md).

For the companion regression checks, run the following separately from the timed rotations. The compiler source directory below is the one staged by the bootstrap step.

```sh
cargo test --release --offline --locked -p clust --test commands
cargo test --release --offline --locked -p clust --test compiler_modes --bin clust
CARGO_TARGET_DIR="$PWD/target/service/test-runtime" cargo test --release --offline --locked -p clust-runtime --test framed
d=target/semantic/review
CLUST_SEMANTIC=a7 target/release/clust emit-llvm "$d/src/validation_test.cl" --release --overflow-checks=on > "$d/verify-a7.ll"
clang -Wno-override-module -O0 "$d/verify-a7.ll" -o "$d/verify"
"$d/verify"
CLUST_SEMANTIC=a7 target/release/clust check "$d/src/main.cl" --release --overflow-checks=on
```

## A8.1 independent fragments

To verify the [archived results](../results/2026-12-28/fragments/README.md), use Python with assertions enabled. The [verifier](../results/2026-12-28/fragments/verify.py) reconstructs the seven summary tables in temporary storage and checks the controls against A7.

```sh
python3 -B performance/results/2026-12-28/fragments/verify.py
```

For a new timing run, retain the [A7 artifacts](#a7-release-review) as well as the earlier controls. Use the same Darwin ARM64 host, prebuilt Rust dependencies and release compiler with the A8 selector. The scripts validate the controls before accepting the comparisons. A fresh checkout without these historical binaries supports archive verification. Run the measurements serially from the repository root on an idle machine.

```sh
set -e
cargo build --release --offline --locked -p clust --bin clust
cargo test --release --offline --locked -p clust --test commands -- semantic::fragments
python3 -B performance/universality/fragment_checks.py
for stage in edits cpu network application cost builds
do
  python3 -B performance/universality/fragments.py "$stage"
done
python3 -B performance/universality/fragment_layout.py
python3 -B performance/universality/fragment_objects.py
python3 -B performance/universality/fragment_release.py parity
python3 -B performance/universality/fragment_release.py bootstrap
```

The [continuation tests](fragment_checks.py) compare both selectors with an independent model of the byte update and record scan. Only the diagnostic fault executables redirect the abort call to a known exit status. The [rotation driver](fragments.py) uses the A7 source edits throughout the separate edited suite, including Rust, C++ and ARM64. It adds one to the observable answer in all five programs. It also measures the two original source forms, [Todo](../todo/README.md#a81-independent-fragments), checked IR emission and per-project native builds. Use the CPU and build files together to distinguish a faster application from a more expensive rebuild.

The [layout check](fragment_layout.py) reorders the edited objects so the graph is first and records the graph symbol address, IR and object hashes. Temporary paths appear in the panic diagnostic. The [object check](fragment_objects.py) recreates the exact isolated graph objects using the paths in the two graph-first binaries and then compares both selectors at the same path. The [release checks](fragment_release.py) exercise the [typed sum and its live index](fragments.cl), the application inventory and four independent models. They also compare the instruction sections of the standalone A8, A7 and F3 services and repeat short CRUD with all six possible launch orders. The bootstrap check measures the complete compiler, audits the bootstrap package, rebuilds from A8 IR and compares the resulting emissions. Repeat the companion regression commands under A7 above with `d=target/semantic/fragments` and `CLUST_SEMANTIC=a8`. The output directories are `target/semantic/fragments` and `target/service/fragments`.

## A8.2 internal entries

The [A8.2 archive](../results/2026-12-28/entries/README.md) contains the raw measurements. To check the control hashes, coverage and eight tables without running the compiler, use the following command.

```sh
python3 -B performance/results/2026-12-28/entries/verify.py
```

For fresh timings use an idle Darwin ARM64 host and retain the [A8.1 setup](#a81-independent-fragments), including its edited executables, answer corpus, earlier CPU modules, prebuilt Rust dependencies and Todo controls. The historical hashes are part of the comparison. Run the following commands serially from the repository root with Python assertions enabled.

```sh
set -e
cargo build --release --offline --locked -p clust --bin clust
cargo test --release --offline --locked -p clust --test commands -- semantic::inner_entries semantic::fragments
python3 -B performance/universality/entry_checks.py
for stage in edits cpu network application cost builds
do
  python3 -B performance/universality/entries.py "$stage"
done
python3 -B performance/universality/entry_focus.py
python3 -B performance/universality/entry_release.py parity
python3 -B performance/universality/entry_release.py bootstrap
python3 -B performance/universality/entry_layout.py
```

The [differential checks](entry_checks.py) cover an early return, a merge, an optional loop, an earlier independent loop, a zero update count and a different separator. The singleton returns 61 before executing the guarded region. A second check forces an overflow in the consumer and intercepts the abort only in its diagnostic executable. For the [typed sum](entries.cl) the terminal index is part of the answer.

The [rotation driver](entries.py) preserves the previous source edits and adds the `a8.2` selector to the existing CPU, [Todo](../todo/README.md#a82-internal-entries), emission and native build rotations. The [live-output comparison](entry_focus.py) makes the same guard and terminal counters observable in Clust, Rust, C++ and handwritten ARM64. Each implementation must pass all 1,040 answers. The graph links first in this rotation to control its placement. The timed builds of the two changed kernels exclude the host link.

The [release checks](entry_release.py) replay the program inventory and standalone service, then reproduce the compiler IR and eleven application modules. The [layout check](entry_layout.py) uses the same five guarded objects twice for each selector and links the graph first and last. It checks the graph object at a common source path and measures 48 rotations of the four executables.

For the companion checks use the A7 regression commands above with `d=target/semantic/entries` and `CLUST_SEMANTIC=a8.2`. Results are staged under `target/semantic/entries` and `target/service/entries`. The unmodified A8.1 selector is `a8`.

## A8.3 composition

The [A8.3 measurements](../results/2026-12-28/composition/README.md) include source changes that need multiple independent schedules. Recreate the summary tables from the archive without a compiler build.

```sh
python3 -B performance/results/2026-12-28/composition/verify.py
```

With the original measured executables available, add `--linked` to check the linked instruction sections and the edited graph with `otool` and `nm`. The console output from the historical CPU driver compares each run against F3. Use the `a8.2-app` rows of the two CPU tables to compare with the preceding selector.

For a fresh comparison retain the [A8.2 setup](#a82-internal-entries), including all pinned controls, Rust dependencies, answer corpora and the earlier compile packages. Use an idle Darwin ARM64 host, run the actions in separate processes with Python assertions enabled, and keep timing runs serial.

```sh
set -e
cargo build --release --offline --locked -p clust --bin clust
cargo test --release --offline --locked -p clust --test commands -- semantic::composition_ semantic::phase_boundaries semantic::inner_entries semantic::fragments
python3 -B performance/universality/compose_checks.py
python3 -B performance/universality/composition.py edits
python3 -B performance/universality/compose_focus.py
python3 -B performance/universality/compose_records.py
for stage in cpu network application cost builds
do
  python3 -B performance/universality/composition.py "$stage"
done
python3 -B performance/universality/compose_release.py parity
python3 -B performance/universality/compose_release.py bootstrap
```

The [differential checks](compose_checks.py) include the [two-sum example](composition.cl), three reductions, alternative arms, a failed proof before a valid sum, record searches with different separators, two weighted folds and both orders of the mixed cases. They also force portable vector lowering. The [native comparison](compose_focus.py) runs two passes in one function in Clust, with equivalent observable results in Rust, C++ and handwritten ARM64. The three other workloads keep the checked result edit. Both link orders share the same five objects per selector.

The [record check](compose_records.py) reuses the same ten executables with newlines, alternating delimiters and semicolons on the same 4 MiB block. The second pass looks for semicolons, which are absent from the original fixture.

The [rotation driver](composition.py) adds the selector to the existing CPU, [Todo](../todo/README.md#a83-composition), emission and native build rotations. The [release checks](compose_release.py) verify the application inventory and independently reproduce the compiler IR and 14 application modules. Repeat the companion checks under A7 above with `d=target/semantic/composition` and `CLUST_SEMANTIC=a8.3`. These include the disjointness probe in the native validation program. Results are staged under `target/semantic/composition` and `target/service/composition`.

## A8.4 reuse and cost

A8.4 is now the native default. The archived runs used the previous PURO default. To reproduce them with their original scripts, use the pre-promotion revision `c9201ca` and the recorded controls. For a direct comparison with today's compiler, run it once without a selector and once with `CLUST_SEMANTIC=off`. Leave `CLUST_SEMANTIC_CACHE` unset for both runs.

The [A8.4 archive](../results/2026-12-28/reuse/README.md) includes two size policies, cache invalidation checks, seven edit scenarios and the earlier workload, network and build comparisons. Regenerate the summary tables from the archive with `python3 -B performance/results/2026-12-28/reuse/verify.py`. Add `--linked` on the measurement host to check the original executable code.

To measure again, keep the [A8.3 setup](#a83-composition) and its frozen binaries, including both link orders. Use an idle Darwin ARM64 host, Python assertions, a writable temporary directory and separate processes for the serial actions. Leave `CLUST_SEMANTIC_CACHE` unset for all ordinary rotations. The [edit study](reuse_edits.py) supplies its own isolated directories.

```sh
set -e
unset CLUST_SEMANTIC_CACHE
cargo build --release --offline --locked -p clust --bin clust
cargo test --release --offline --locked -p clust --test commands -- semantic::reuse_ semantic::growth_ semantic::composition_ semantic::phase_boundaries semantic::inner_entries semantic::fragments
python3 -B performance/universality/reuse_checks.py
for stage in cpu network edits paired separators application cost builds
do
  python3 -B performance/universality/reuse.py "$stage"
done
python3 -B performance/universality/reuse_edits.py
python3 -B performance/universality/reuse.py parity
python3 -B performance/universality/reuse.py bootstrap
```

[Reduction tests](reuse_checks.py) cover two through six sums, with short and long inputs and twelve fresh builds per implementation. The [rotation driver](reuse.py) reuses the A8.3 fixtures and reference binaries. The graph comparison changes link order without changing the source. Repeat the companion checks under A7 with `d=target/semantic/reuse` and `CLUST_SEMANTIC=a8.4`. Measurements go to `target/semantic/reuse` and `target/service/reuse`. The archived pilot documents an earlier rejected size policy and is excluded from current runs.

## Cumulative model study

Run the [model study](model_study.py) on Darwin arm64. The canonical
exports stay unchanged. A second [implementation](model_kernels.cl)
uses domain objects for the same five inputs, exports and oracles. The
Todo replay uses the full collection API, both the original and equally
optimized flat source, Rust Hyper, C++20 and the standalone ARM64 program.

```sh
cargo build --offline --locked --release -p clust -p clust-runtime
cargo test --offline --locked --release -p clust --test compiler_modes
python3 -B performance/todo/objects/check_model_slots.py
python3 -B performance/universality/model_study.py
python3 -B performance/universality/model_study.py --report target/model-study
```

To compare across compiler versions, place a copy of the pre-change release
executable at `target/model-study/original` before rebuilding. Without a
saved copy the script freezes the current CLI. In both cases it requires
explicit levels 0 and 10 on the new compiler to match the historical
PURO and M10 controls. It also checks that the current default matches
explicit U13 on all four sources. The archived column named `puro`
always means level 0, even after promotion.
Use `--reuse-controls` only with the same compiler, sources and fixtures.
This validates the kernel control manifest before rebuilding the remaining
binaries. The separate probe executables count Clust vector allocations
outside the timers. Never run other benchmarks in parallel.

Run the [Hyper replay check](model_replay.py) after the model study to
isolate the cost of the Tokio stdin/stdout adapter. It stages the original
Rust package under the study directory and replaces only the file adapter
with an in-memory connection. The timer still includes reading the entire
input and writing the complete output. It requires more memory than the
fixed-size buffered controls. The original Hyper executable participates
in both comparisons.

```sh
python3 -B performance/universality/model_replay.py
```

Run `python3 -B performance/universality/model_confirm.py` for the
240-round check of the Todo gap. It reuses the already validated input,
response hash and executables, reverses direction after each six-round
rotation and writes `target/model-study/confirmation.json`. The two
supplementary runs and all three main level comparisons are in the
[31 December report](../results/2026-12-31/model-study/README.md).
