# Measuring sequential aliases

[Measurements and coverage](../results/2026-12-19/coli-local-aliases/README.md) · [COLI task](../../docs/todo/coli-local-aliases.md)

The [compiler RSS follow-up](rss/README.md) reuses the release binaries and allocator probes from this experiment.

This study uses the default PURO planner. The reference is the release compiler at `151c4500358e19beecea906c8b0d2c5ac254abba`. Both tools read the same input paths in the checkout containing the candidate. A type-check failure on an old input is part of the comparison. The new kernels have their own acceptance and timing protocol.

## Reproduction on Apple Silicon

Use the repository root, Apple Clang, Rust, Cargo and Python 3.9 or newer. Reserve `target/aliases` for this experiment. Keep the two compiler binaries, runtime archives and specialized driver modules together. To reproduce from a fresh checkout, use distinct Cargo target directories. Inspect the printed bootstrap profiles. Both need the reviewed P8-rounded, P9, P10 and P11 transformations.

```sh
set -e
unset CLUST_PURO CLUST_COMPILER_TIMINGS CLUST_PURO_EXPLAIN CLUST_EXCLUSIVITY CLUST_CLANG
export PYTHONDONTWRITEBYTECODE=1
lab=performance/coli-local-aliases
out=performance/results/2026-12-19/coli-local-aliases
work="$PWD/target/aliases"
mkdir -p "$work/reference" "$work/old" "$work/new"
git archive 151c450 | tar -xf - -C "$work/reference"
for tag in old new
do
  root="$PWD"
  if [ "$tag" = old ]; then root="$work/reference"; fi
  dest="$work/build-$tag"
  cargo build --locked --release --manifest-path "$root/Cargo.toml" --target-dir "$dest" -p clust -p clust-runtime
  cp "$dest/release/clust" "$dest/release/libclust_runtime.a" "$work/$tag/"
  find "$dest/release/build" -name driver.ll -exec cp {} "$work/$tag/driver.ll" \;
  "$work/$tag/clust" --version
  python3 "$lab/probe.py" "$work/$tag"
done
python3 "$lab/prepare.py"
python3 "$lab/corpus.py" scan
python3 "$lab/corpus.py" measure --rounds 10
python3 "$lab/runtime.py" build
python3 "$lab/runtime.py" wrap
python3 "$lab/runtime.py" verify
python3 "$lab/objects.py"
python3 "$lab/runtime.py" run --rounds 6
python3 "$lab/fallback.py"
python3 "$lab/bench.py" --samples 40 --out "$out/kernels.json"
python3 "$lab/sequence.py"
python3 "$lab/sequence.py" --build
python3 "$lab/runtime.py" run --rounds 30 --ids 95
python3 "$lab/corpus.py" recheck
python3 "$lab/report.py"
```

`prepare.py` recreates the two combined Todo sources from the repository, builds the selector from the published P14 coefficients and stages the compiler probes. The selector is a test input. P14 is disabled in the compiler. Historical C7 paths provide the application list, including the current classes example. The extra inventory covers documentation examples, legacy CLI inputs, compiler experiments and six probes. Repeated source texts remain visible to make path-sensitive differences detectable. Error hashes may include the checkout path.

## Interpreting the samples

- `old.json` and `new.json` store source hashes, exit status, stdout and stderr hashes and the first diagnostic. The five allocation fields are the number of allocation or reallocation requests, cumulative requested bytes, peak simultaneously live bytes, bytes live on return and entries into the extra proof. The old compiler has no such proof.
- `probe.py` uses a separate build of the same optimized native compiler IR. It redirects allocator calls to [the counting allocator](../logquery/probe.c). It pins the candidate module hash before inserting the call counter. Probe output must match the uninstrumented executable. This measures the generated compiler module. The CLI shell, system allocator metadata, Clang and linking are outside this count.
- `compilation.jsonl` records per-process elapsed nanoseconds, peak RSS in bytes from Darwin `wait4` and CPU nanoseconds. Both `check` and `emit-llvm` include process launch. They run in alternating order after one warm-up per compiler. Three large compiler inputs use two pairs without a warm-up. The timing runs use ordinary release binaries.
- `objects.jsonl` covers emission plus Clang `-O3` object generation. The CLI does not offer library emission for async programs. All programs therefore use the same two explicit steps. The row contains the sum of their elapsed times, the larger of the two RSS peaks and the sum of CPU times. Python data transfer and linking are excluded. Object hashes must match the separately assembled objects. Four pairs per application and one per large compiler input.
- `runtime.jsonl` records one warm-up and six measured pairs per executable. Each measured sample includes startup. The harness compares exit status, stdout and stderr in every run. Nonzero codes often encode the result. `runtime.py` supplies deterministic inputs and local peers for the HTTP and PostgreSQL examples. This exercises the application code without a live database. For the two snapshot programs the peer supplies the diagnostic symbol only. The reported application RSS comes from the OS.
- `checked-faults.json` and `wrapping.json` separate the nine arithmetic workloads that require wrapping. All nine must panic at the same location with checks enabled, then agree under wrapping arithmetic. All other timings preserve overflow checks. `fallback.jsonl` records three warm executions after one initial run for programs with native lowering gaps, compiled with `--by-rust-compile` and reported separately.
- `kernels.json` contains input seeds, checksums, times, peak RSS and metadata for the three new programs, the two single-name controls per program, Rust and assembly. All use one C caller. It times a single call with `CLOCK_MONOTONIC_RAW`. Five warm-ups precede 40 samples with rotating order, alternating direction, runtime seeds and 60,000,000 to 60,000,007 iterations. Every binary also checks 504 short-input vectors against a separate integer implementation. The optional `node performance/coli-local-aliases/check-asm.mjs` check models the instruction subset alone.
- The edited compiler samples replace `var n = rounds;` with `var n = rounds ^ 1;`. Each measurement starts a fresh CLI process. These are rebuilds after a source edit. No persistent LSP or incremental compiler cache is measured. The separate sequence experiment moves the same alias declaration across a series of explicitly written calls. It reports 20 pairs for each series length. One loop body has one static call site regardless of trip count.

The report uses the median of paired ratios for each input and the median across inputs. Percentages are time or memory deltas relative to the named control. Smaller is better. The 95% intervals are percentile bootstrap intervals over pairs within one input or over per-input medians for the corpus. Fewer than five pairs give descriptive results only. The corpus summary also excludes documentation copies in a separate calculation. Runtime comparisons for inputs taking at least 20 ms on the reference are reported separately because process startup can dominate small examples.
