# PURO across five workloads

[Research plan](../../docs/native-compiler-checkpoints.md#puro-across-five-workloads) · [Measurements and limitations](../results/2026-12-26/puro-universality/README.md)

The [native default](../results/2026-12-26/puro-default/README.md) uses T1–T4.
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
| Compiler | Breadth-first traversal of a CSR graph. The fixture extracts named direct calls between `clustFrontend` and `clust.fN` functions in the verified bootstrap module. Keep the first edge per caller and target. | Sum each one-based node ID times its one-based discovery rank. The queue follows [COLI reachability](../../compiler/src/coli/suspension.cl). Graph construction and validation precede timing. |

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
