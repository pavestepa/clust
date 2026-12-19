# Reduce compiler memory use and compilation time

[Task index](README.md) · [Plan and status](../native-compiler-checkpoints.md#research-backlog)

## Starting point

The [first C9 series](../../performance/results/2026-12-17/puro-compiler/README.md) recorded 85 passes, ten regressions and six inconclusive comparisons across 101 emissions. The single full-tree warm-up is preliminary. Body feedback reached [912.04 MB live](../../performance/results/2026-12-17/puro-compiler/p11/README.md), including earlier inputs. Physical MIR arguments reserved [111.08 MB for 33.96 MB initialized](../../performance/results/2026-12-17/puro-compiler/p10/README.md). Neither number is an estimate of achievable savings.

The [IR smoke investigation](../../performance/results/2026-12-19/coli-local-aliases/rss/README.md) traced 128.91 MiB of the 867.14 MiB live peak to merge buffers in `returns.visit`. A diagnostic build with exact reservation at just this P8 site saved 46.80 MiB of requested payload and 32.23 MiB of usable storage. The single marked RSS observation increased by 29.98 MiB. Compare paired release builds across the full corpus before changing the pinned bootstrap. Track peak RSS, physical footprint and time separately, including failure paths.

## Prepare a full-tree input

Run from the repository root after [building the toolchain](../../compiler/README.md#build-and-verify). Keep the same staging path for comparisons because diagnostic locations appear in emitted IR.

```sh
python3 compiler/bundle.py --check --stage target/compiler-source
target/release/clust --version
target/release/clust check target/compiler-source/driver.cl
```

Stage once outside timed runs. This smoke check establishes the input and active compiler plan. Repeat measurements under the controlled conditions below.

## Experiments

1. Follow the [C9 protocol](../research/compiler-in-clust.md#c9-performance-and-limits). Record the compiler revision, `clust --version`, compiler build plan, target planning mode and overflow policy separately. Compare builds of the Clust compiler with host PURO on and off against the matched Rust compiler. `--coli-only` changes the program being compiled. It cannot change how the installed compiler was built.
2. Repeat full-tree `check` and `emit-llvm`, clean and edited compiler construction with Cargo and Clang, and second and third generation [self-builds](../../compiler/README.md#rebuild-the-compiler-with-clust). Compare supported programs, negative cases, Todo HTTP and PostgreSQL, renamed and reordered variants, small examples and [large projects](project-scaling.md).
3. Measure parsing, body feedback, result inference, MIR validation, PURO, emission, [LLVM optimization and linking](llvm-build-cost.md) separately. Trace allocation count, requested bytes, live payload, peak process RSS and peak overlap in separate diagnostic runs. Recheck the [weak-vector discrepancy](weak-vector-unwind.md) before treating its cases as equivalent.
4. Isolate [incremental work](incremental-analysis.md), [contract reuse](contract-reuse.md), [capacity](adaptive-array-capacity.md), [representation](data-representation.md), [region allocation](region-allocators.md), [pass fusion](pass-fusion.md) and [P12 output buffering](p12-llvm-output.md). Evaluate combinations only after measuring isolated effects. Keep [P14](p14-plan-selection.md) offline.

## Acceptance

Require unchanged outputs, diagnostics, fault and cleanup behavior, and equivalent self-builds. Report raw paired samples and 95% intervals per workload against the current direct configuration and the Rust control. Show both time and peak RSS. The strict C9 target requires both upper bounds against Rust at or below 1.00. An interval crossing 1.00 is inconclusive. Apply the separate [1.50 build ceiling](../native-compiler-checkpoints.md#build-time-and-code-size-budget) to clean and edited application builds. Report failures individually and repeat on another architecture before generalizing.
