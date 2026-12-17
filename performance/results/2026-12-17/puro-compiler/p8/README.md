# P8. Static buffer reuse and dynamic reservation in PURO

17 December 2026 · macOS ARM64 · [frozen compiler](../../../../puro-compiler/checkpoints/c8/build.json) · [P7 allocation study](../p7/README.md)

**Result.** With bulk copies, reusable scratch storage and a reservation rounded to a power of two, generating LLVM IR for the compiler project took **18.78 seconds** versus **22.58 seconds** for the frozen C8 control. Median paired elapsed time fell 16.87%. The median paired peak RSS fell 0.57%, with one higher peak in ten pairs. The [rounded follow-up](#follow-up-on-physical-allocation-sizes) explains why this plan is preferable on this machine despite requesting more bytes than exact reservation.

A compiler built with bulk copies, reusable scratch storage and exact initial reservation emitted its own project as LLVM IR in **18.93 seconds**, down from **22.67 seconds**. The median paired time reduction was **16.53%**. Peak RSS increased **1.93%**. Cumulative requested payload decreased **62.38%**. The extra process memory is material to the decision even though the tracked live payload peaked at the same value.

These measurements cover compilation through LLVM emission. They exclude object generation and linking of the compiled program. The control is the frozen Clust compiler with PURO already enabled. The experiment does not remeasure parity against Rust or complete C9.

## Combined plan with exact reservation

Cells show uninstrumented process medians before and after the change. Percentages use median paired ratios, with the interval in brackets. Each row represents ten measured pairs. The [full compiler observations](pairs/compiler-full-emit-llvm.json) include one preceding warm-up pair.

| Compiler workload | Elapsed ms | Time change [interval] | Peak RSS MiB | RSS change [interval] |
| --- | ---: | ---: | ---: | ---: |
| `compiler/full/emit-llvm` | 22,668.70 → 18,925.97 | -16.53% [-17.03, -15.93] | 2,309.14 → 2,356.48 | +1.93% [+1.88, +2.69] |
| `todo-pg/check` | 91.54 → 67.11 | -26.13% [-26.42, -25.35] | 22.73 → 23.77 | +4.63% [+3.68, +5.57] |
| `todo-http/check` | 55.92 → 44.23 | -21.70% [-23.30, -20.58] | 19.41 → 20.36 | +4.67% [+3.74, +6.12] |
| `compiler/cursor_test/check` | 119.77 → 99.84 | -17.23% [-19.58, -15.55] | 38.78 → 39.60 | +1.31% [+0.51, +3.10] |
| `database/check` | 38.75 → 35.69 | -6.91% [-7.77, -6.56] | 17.23 → 16.99 | -1.23% [-2.81, -0.63] |
| `graph/check` | 16.48 → 15.99 | -1.85% [-2.86, -1.48] | 10.00 → 9.83 | -1.79% [-2.34, -1.41] |
| `router/renamed/check` | 90.54 → 66.86 | -25.53% [-26.41, -24.71] | 22.70 → 23.91 | +5.62% [+4.06, +5.85] |
| `router/reordered/check` | 90.03 → 66.17 | -26.22% [-27.00, -25.87] | 22.72 → 23.66 | +3.77% [+3.07, +4.68] |
| `todo-pg/emit-llvm` | 103.00 → 79.74 | -22.67% [-23.28, -19.86] | 29.23 → 30.18 | +3.16% [+2.82, +3.82] |
| `todo-http/emit-llvm` | 63.70 → 52.60 | -17.89% [-18.77, -16.58] | 24.27 → 25.27 | +3.59% [+3.35, +3.78] |
| `todo-pg/syntax` | 2.72 → 2.74 | -0.21% [-6.66, +7.10] | 2.55 → 2.52 | -1.33% [-1.44, -1.22] |

## Allocator traffic

On the compiler project the measured savings from seeding the field matched the P7 estimate to the byte. The original 4,873,140,822 pushes requested 108,528,118,912 bytes. Eight bytes per pushed index gives 38,985,126,576 bytes. The measured difference was **69,542,992,336 bytes**, with 53,808,885 fewer growth calls. The static reuse rule saved another 39,793,783,680 bytes. The two savings added exactly in request count and requested payload for each of the 37 workloads.

| Full compiler arm | Allocator requests | Requested GB | Peak live GB |
| --- | ---: | ---: | ---: |
| Baseline | 159,222,724 | 175.283 | 1.578 |
| Bulk copy | 159,222,724 | 175.283 | 1.578 |
| Bulk copy and reuse | 151,093,903 | 135.489 | 1.578 |
| Reservation only | 105,413,839 | 105.740 | 1.578 |
| Combined | 97,285,018 | 65.946 | 1.578 |

The combined plan reduced requested payload on 25 of the 37 workloads and left all 12 syntax cases unchanged. Peak tracked payload dropped on ten workloads and stayed flat elsewhere. For Todo PostgreSQL `check`, requests dropped from 1,070,254 to 532,749, cumulative payload from 755.65 to 266.31 MB, and peak payload from 12.30 to 11.43 MB. Peak process RSS increased in that same case. The [traffic table](traffic.csv) uses the C8 baseline for each arm. MB and GB are decimal. RSS figures use MiB.

## Which change helped?

In the ten paired rounds on Todo PostgreSQL `check`, bulk copying alone reduced median paired elapsed time by 10.76% with unchanged allocator traffic. Reuse on top of bulk copying reduced the point estimate by a further 1.30%, with an interval spanning no change. Reservation alone reduced elapsed time by 18.63% and increased peak RSS by 4.45%. With both optimizations and bulk copying, elapsed time fell 26.13% and peak RSS rose 4.63%. The renamed and reordered router workloads also improved in time and regressed in RSS.

This separates a useful reduction in copying overhead from the benefit of avoiding allocator calls. A planner that rewards the number of skipped requests alone would miss the copy improvement and the memory cost of some reservation choices. The ratios here compare individual plans with their indicated controls. Percentages for time cannot be added.

## Follow-up on physical allocation sizes

The exact reservation reduced tracked payload but increased RSS on multiple inputs. We tested whether grouping the requests into fewer sizes helped. The [rounding experiment](../../../../puro-compiler/p8_round.py) changes only the physical byte request at the unique guarded P8 reservation in the combined compiler module. The logical capacity, checks, initialization, copy plan, fallback and cleanup stay the same. For an eligible bound `n` the request is eight times the smallest power of two greater than or equal to `n`. A compiled LLVM control checked all 4,092 admitted sizes against an independent doubling loop. This is a separate lowering experiment on the generated LLVM module.

For the full compiler, rounding requested **81.34 GB** across **97,285,018 calls**, down 53.59% in bytes and 38.90% in calls from C8. The peak tracked payload remained 1,577,970,862 bytes. Rounding issued the same number of requests as exact reservation in all 37 allocation controls. Against C8, the only increase in peak tracked payload was 512 bytes on Graph `check`. See the [rounded allocation traces](round/allocations.json).

The [three-way series](round/plan.json) ran all six orders twice on ten smaller workloads, with the original warm-up and batch sizes. The primary metric was peak RSS. The [raw observations](round/samples.json) and [paired results](round/summary.csv) include both controls in the same rounds. Relative to exact reservation, rounding reduced RSS in seven of the ten cases. The time intervals for all nine non-syntax workloads included equality between these two arms. On Todo PostgreSQL `check`, rounding requested 363.32 MB instead of 266.31 MB and still lowered peak RSS by 4.79% versus exact reservation. The experiments isolate a size-policy effect. They do not measure allocator fragmentation or prove its cause.

The table below compares rounding with the C8 baseline measured within each follow-up series. The [full compiler series](round/full-plan.json) used ten separate alternating pairs and one preceding warm-up. It provides [raw observations](round/full-pairs.json) and a [paired summary](round/full-summary.json). Compare time or RSS between arms only within the same series.

| Compiler workload | Elapsed ms | Time change [interval] | Peak RSS MiB | RSS change [interval] |
| --- | ---: | ---: | ---: | ---: |
| `compiler/full/emit-llvm` | 22,575.16 → 18,783.26 | -16.87% [-17.20, -16.33] | 2,309.52 → 2,296.39 | -0.57% [-0.66, -0.34] |
| `todo-pg/check` | 86.94 → 63.49 | -26.47% [-27.06, -25.97] | 22.71 → 22.49 | -0.96% [-1.50, -0.83] |
| `todo-http/check` | 52.98 → 41.19 | -22.33% [-22.55, -21.84] | 19.50 → 19.23 | -1.08% [-2.18, -0.88] |
| `compiler/cursor_test/check` | 112.62 → 93.32 | -17.13% [-17.71, -16.62] | 38.81 → 38.72 | -0.26% [-0.84, +0.08] |
| `database/check` | 36.31 → 33.88 | -6.87% [-7.08, -6.61] | 17.30 → 17.05 | -1.71% [-2.08, -1.36] |
| `graph/check` | 16.64 → 16.34 | -1.36% [-2.15, -0.40] | 10.02 → 9.88 | -1.48% [-2.03, -1.40] |
| `router/renamed/check` | 86.56 → 64.15 | -26.11% [-26.83, -25.31] | 22.69 → 22.41 | -0.97% [-1.38, -0.69] |
| `router/reordered/check` | 86.43 → 63.75 | -25.93% [-26.38, -25.63] | 22.71 → 22.48 | -1.10% [-1.51, -0.34] |
| `todo-pg/emit-llvm` | 98.30 → 75.56 | -22.74% [-23.45, -22.25] | 29.10 → 28.94 | -0.51% [-0.85, -0.05] |
| `todo-http/emit-llvm` | 61.17 → 49.84 | -18.54% [-18.89, -18.34] | 24.25 → 24.09 | -0.68% [-1.23, -0.26] |
| `todo-pg/syntax` | 3.01 → 3.10 | +3.22% [+1.30, +5.84] | 2.55 → 2.54 | -0.41% [-0.81, -0.20] |

The rounded arm completed the compiler workload in **18.78 seconds** versus **22.58 seconds** for its paired C8 control. Time decreased by 16.87% and peak RSS by 0.57% on the median paired ratios. The median RSS went from 2,309.52 to 2,296.39 MiB. The candidate was faster in all ten pairs. In nine pairs it had a lower process peak. Pair six reached 2,463.5 MiB against 2,312.5 MiB, an increase of about 151 MiB. It remains in the sample. This result gives no worst-case memory guarantee. Rounding and exact reservation were compared directly on the smaller workloads. Their full compiler results use separate C8 controls.

### Short syntax control

The first rounded series showed a 3.22% timing regression on Todo PostgreSQL syntax, about 0.09 ms. That workload had identical allocation counters under all three arms. We retained the original result and [repeated the comparison](round/syntax/plan.json) with 36 balanced rounds of ten independent processes per arm after warm-up. The [repeat](round/syntax/summary.json) gave 2.44 ms for C8 and 2.42 ms for rounding. The paired change was -0.54% with an interval of -2.01% to +0.51%. The initial timing regression did not reproduce. Rounded RSS was 0.64% lower than C8 and 0.84% higher than exact reservation in this repeat. See [all repeat samples](round/syntax/samples.json).

### Decision

Use the rounded reservation as the next experimental baseline on this machine. It preserved the observed time benefit while avoiding the systematic RSS increase of exact reservation on both Todo projects. The trade-off on the full compiler was 15.40 GB more cumulative payload than exact reservation. The rounded executable was 16,880 bytes larger than C8. Do not select solely on requested bytes or extrapolate to other allocators. Keep all three transformations experimental pending evaluation on independent projects, additional architectures and a study of the high-RSS outlier. The cost of the new planning logic in a production build remains unmeasured.

The next research question for P9 is which allocations stay live together at the full compiler peak. Distinguish retained states from short-lived scratch storage before changing arena lifetimes. Measure the effect on both the live payload and the resident process footprint.

## What changed

The [planner](../../../../puro-compiler/p8/plan.rs) inspects verified MIR after ABI lowering. The [LLVM implementation](../../../../puro-compiler/p8/emit.rs) and [integration patch](../../../../puro-compiler/p8/host.patch) live in the experiment directory. The [build harness](../../../../puro-compiler/p8_build.py) applies them to a disposable copy of the matched Rust host. The Rust host builds the experimental Clust compiler. That executable then compiles the original programs. Neither the Clust port, the reference host, the runtime nor any input program was tuned to the measured sites. No model or profile is used during selection.

| Arm | Transformation | Purpose |
| --- | --- | --- |
| `base` | Frozen C8 C-on | Reference for this experiment |
| `bulk` | Copy the initialized prefix of a bundled `Array<usize>` with LLVM memcpy after the existing reserve succeeds | Measure loop removal with the original allocation sequence |
| `reuse` | Bulk copy plus one spare allocation per eligible active caller | Compare with `bulk` to isolate the benefit of reuse |
| `reserve` | Seed the capacity at a guarded first push | Isolate growth costs with unchanged copies |
| `both` | All three changes | Test their interaction |

### Safety boundaries

- **Bulk copy.** Restrict the rule to the pinned standard library's `Vec.copy` specialization for `usize`. It checks for a single loop branch, a dominating reserve and one push into the same local. The reserve still runs on the original path and reports failures at the original location. Zero length skips memcpy. The rule relies on the bundled copy contract for plain machine words. It cannot be generalized to arbitrary user-defined copies or resource owners.
- **Reuse.** Follow single-definition transfers to one owner. Require the caller's normal control-flow paths back to the copy to pass through its storage cleanup. Only direct scalar array operations and verified synchronous read-only unit consumers are admitted. Capture a buffer only at the original stamped normal drop. Accept an exact, nonempty capacity match of at most 4,096 words. Overwrite the complete prefix before returning the new descriptor. Free a mismatched spare before calling the ordinary copy routine. Unwind uses ordinary owner cleanup. Both return and panic release any spare. The limit is 32 KiB per eligible activation. The [P7 pilot](../p7/README.md) instead used an aggregate limit and dynamic interception of actual frees.
- **Reservation.** Require a loop indexed from zero by unit steps, a dominating length read through a read-only parameter, a direct vector field of a local owner, and one append along every normal iteration. Another access to the owner in the loop, side exit, nested cycle or an instantiated capacity query on this vector type prevents the plan. A runtime check requires zero capacity and a bound from 5 through 4,096. A failed speculative allocation falls through to ordinary push on the unchanged descriptor. Every push keeps its normal growth and overflow checks. A successful allocation changes resource use, so arbitrary forced out-of-memory schedules need not match.
- **Scope.** Functions with existing storage plans, packed variants, suspended frames and modules with tracked weak targets are excluded. Search is bounded by function size and a limited number of candidate sites. The planner selects at most one spare and one reservation per function. These research rules rely on the verified ownership and library contracts of this revision. They do not constitute a general proof for future library bodies or a production optimization gate.

### Validation

The [build record](build.json) identifies the compiler binaries, objects, source hashes and selected blocks. The baseline module matched C8 byte for byte. The [independent comparison](checks.json) checked 2,123 LLVM function bodies and hashed the surrounding module. Every changed body was listed in the plan. The four modified functions were the bundled copy routine, `analyze` and `visit` in [returns.cl](../../../../../compiler/src/coli/returns.cl), and `Summary.update` in [puro_fields.cl](../../../../../compiler/src/puro/puro_fields.cl). Individual edits matched their counterparts in the combined arm. After a negative test exposed a second append to the same field, the analysis was tightened. Both affected modules were re-emitted and matched the compiler workload's original candidate modules byte for byte.

All five executables matched 101 successful LLVM emissions and eight expected rejections from C7, including stderr, for 545 comparisons. The [rounded executable](round/corpus.json) repeated the 109 comparisons separately. The full compilation emitted the same 195,556,369-byte module as C8. The changed code is used to run the compiler. It does not install these rules into the Clust port's own optimizer.

The [42 control runs](controls.json) cover 21 fixtures with overflow checks on and off. They include escaping owners, non-word elements, zero and changing lengths, the 4,096-word boundary, capacity observations, prefilled fields, conditional and duplicate pushes, offsets, non-unit strides, early returns, panic with a live copy or a retained spare, failed copy allocation and failed speculative reservation. A separate [failure injector](../../../../puro-compiler/p8/fail.c) counted allocations and releases. No counted buffer was left live. The positive control also compares the off and analyze paths with the matched host.

## Measurement method

The [main plan](plan.json) records the inputs, tools, orders and primary metric. The main question is the time to run a compiler built with these rules. The cost of building the Rust host and Clang assembly of the tested compiler are excluded. All runs used macOS ARM64, `CLUST_PURO=optimize`, `--release --overflow-checks=on` and an empty tool search path. Compiler diagnostics and allocator instrumentation were disabled during timings.

- For each of ten smaller workloads, run one untimed warm-up per compiler and ten measured rounds with balanced positions and reversed order. Each syntax sample averages three independent processes. Other samples use a single process. For the full compiler project compare only `base` and `both` in ten alternating pairs after warm-up.
- Measure process launch through `wait4`. Check exit status and hash output and diagnostics after the clock stops. Record wall time, process peak RSS and user and system CPU time in the [raw pairs](pairs/). Compare within each pair, then take the median ratio. Ratios below one favor the candidate. A ratio of medians can differ from the median paired ratio.
- The [summary](summary.csv) includes medians, quartiles and distribution-free intervals for paired ratios. The interval uses the second and ninth order statistics for ten pairs, with 97.85% nominal coverage under independent continuous observations. For twelve pairs the third and tenth give 96.14% nominal coverage. An interval crossing one is inconclusive. Intervals describe individual comparisons without a multiple-testing adjustment.
- Use [separate allocation runs](allocations.json) and the [P7 baseline](../p7/totals.json) for the 37 workloads. These record the payload sizes requested by the generated LLVM module before allocator rounding. Every resize counts the entire new size. The adapter, allocator internals and diagnostic headers are excluded. Probe counters are unrelated to process RSS.

## Reproduction

From the repository root, use Python 3.9 or later with assertions enabled. Check the published data and regenerate the summary tables with the following commands.

```sh
lab=performance/puro-compiler
python3 -B "$lab/p8_verify.py" &&
PYTHONPATH="$lab" python3 -B -c 'import p8_round, p8_round_full, p8_repeat; p8_round.verify(); p8_round_full.verify(); p8_repeat.verify()'
```

For new measurements first follow [C7 and C8 reproduction](../../../../puro-compiler/README.md#c7-and-c8-reproduction) on the pinned toolchain and retain the verified `work` directory. The scripts use the existing P7 data. Keep the measurement machine idle and run the following commands serially. Large intermediate modules and binaries stay under `target/puro-compiler/p8`.

```sh
lab=performance/puro-compiler
export PURO_BOOTSTRAP_DIR="$work"
export PURO_P8_STATIC_DIR="$(mktemp -d "$PWD/target/puro-compiler/measure-p8.XXXXXXXX")"
python3 -B "$lab/p8_build.py" &&
python3 -B "$lab/p8_controls.py" &&
python3 -B "$lab/p8_check.py" &&
python3 -B "$lab/p8_measure.py" &&
python3 -B "$lab/p8_verify.py" &&
python3 -B "$lab/p8_round.py" &&
python3 -B "$lab/p8_round_full.py" &&
python3 -B "$lab/p8_repeat.py"
```
