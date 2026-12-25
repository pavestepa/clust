# Native PURO default on 26 December 2026

[Compiler policy](../../../../docs/native-compiler-checkpoints.md#five-compiler-transformations) · [CLI settings](../../../../docs/cli.md#puro) · [Reproduction](../../../universality/README.md#native-compiler-trials) · [Original experiments](../puro-trials/README.md)

**T1, T2, T3 and T4 are enabled by default.** Each rule requires its
existing proof and retains its fallback. The compiler recognizes program
operations independently of benchmark and application names.

| Rule | Reason for the decision |
| --- | --- |
| T1 | A guarded bound removes repeated overflow checks in a closed byte sum. The original loop handles unsupported seeds and lengths. |
| T2 | An initial byte append can use one allocation with the same observable capacity. A failed speculative allocation retries the ordinary push loop. |
| T3 | Vectorize complete 16-byte chunks using the T1 bound. Longer payloads benefited most. Short payloads and remaining bytes use the scalar tail. |
| T4 | Read a proven complete packed field on little-endian ARM64. Invalid indices take the original decoder, preserving the first fault. |
| T5 | Keep stack storage opt-in. The original KV test avoided one allocation, with a small gain on short batches and an inconclusive result on large ones. The rule can add up to 4 KiB per eligible call. |

## Default comparison

Median microseconds per invocation on macOS 26.6.2 arm64. Lower times
are better. The last column reports median within-round throughput ratios
with 95% paired bootstrap intervals. The ratios can differ from the
quotient of displayed medians. A ratio above one favors the new default.

| Workload | Previous PURO | T1–T4 | T1–T5 | Rust | C++20 | ARM64 | T1–T4 / previous |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| KV, 1,024 commands | 1.334 | 1.332 | 1.307 | 0.980 | 0.874 | 0.904 | 1.005 [0.996, 1.006] |
| MQ, 256 mixed frames | 1.910 | 0.614 | 0.603 | 1.703 | 0.585 | 0.443 | 3.109 [3.077, 3.148] |
| Log, 4 MiB | 568.075 | 563.788 | 569.759 | 182.355 | 175.242 | 155.029 | 0.996 [0.986, 1.013] |
| World, 131,072 entities × 32 ticks | 219.103 | 166.337 | 166.005 | 147.584 | 130.157 | 130.466 | 1.315 [1.306, 1.325] |
| Compiler, 2,130-node graph | 25.794 | 16.767 | 16.561 | 12.381 | 10.268 | 9.215 | 1.548 [1.522, 1.592] |
| KV over Unix sockets | 2.810 | 2.836 | 2.763 | 2.501 | 2.391 | 2.444 | 1.000 [0.986, 1.008] |
| MQ via bounded queue | 2.699 | 1.033 | 1.216 | 2.621 | 0.958 | 0.878 | 2.629 [2.568, 2.656] |
| MQ, 7-byte payloads | 0.476 | 0.434 | 0.441 | 0.438 | 0.277 | 0.323 | 1.102 [1.081, 1.137] |
| MQ, 255-byte payloads | 5.285 | 0.652 | 0.641 | 5.489 | 1.113 | 0.782 | 8.091 [7.854, 8.348] |
| World, 131,073 entities | 226.958 | 170.938 | 172.295 | 153.189 | 137.300 | 138.296 | 1.322 [1.310, 1.329] |
| KV, 65,536 commands | 158.599 | 139.094 | 135.459 | 123.603 | 121.815 | 121.661 | 1.138 [1.001, 1.259] |

The [main run](trial-default.csv) used 14 balanced rounds across 11
workloads and seven executables, giving [1,078 samples](trial-default.json)
after warm-up. The actual default had neither PURO selector set. Its IR
and decisions matched explicit T1–T4. The control explicitly disabled
these rules while keeping earlier PURO optimizations enabled. Both it and
the T1–T5 comparison emitted the same modules as their archived versions.
All executables passed 688 model comparisons each. The Rust host and
transport stayed fixed. The ARM64 column covers handwritten kernels.

On the ordinary mixed-frame MQ case the new default remained slower than
handwritten ARM64. On fixed 255-byte payloads it ran faster. The losses
seen in the isolated T2 and T4 experiments did not recur with T1–T4
on that workload. Keep the individual cases as regression tests.
World grew its byte array once instead of 16 times. The main KV, KV socket
and Log intervals include one. The large KV batch has high variability.

## Why T5 stays experimental

A [21-round repeat](recheck-default.csv) used the same binaries for six
cases, adding [882 samples](recheck-default.json). With T5, KV gained
1.48% on short batches and 1.62% over sockets relative to T1–T4.
The large KV interval included one. MQ handoff throughput fell by 15.1%
in the first series and by 3.7% on repeat. The repeat ratio was
0.963 [0.903, 0.981]. T5 matched only KV in this module, so these data
do not establish a mechanism for the indirect MQ loss. Revisit stack cost
and placement before widening adoption.

Without T5 the 255-byte MQ gain repeated at 8.03× and handoff at 2.59×
against the original PURO. These results apply to the measured batches.

## Compilation and tests

The [compiler measurements](compilation-default.json) cover checked
release LLVM generation for the combined five-kernel module, including
process startup and excluding Clang and linking. Each of four configurations
ran in 16 balanced rounds with IR verification. The previous binary took
30.912 ms. The rebuilt binary took 31.122 ms with T1–T4 disabled and
31.035 ms with the default. The paired throughput ratio of default to
disabled was 0.999 [0.992, 1.007]. Median peak RSS was 17.883 MiB for the
default. Its object grew from 11,976 to 12,560 bytes.

The release CLI passed 192 command tests and six compiler-mode tests.
The ten benchmark tests also passed. The [rule tests](../../../../cli/tests/commands/puro_trials.rs)
exercise the unconfigured compiler, explicit overrides, failure paths and
the exclusion of T5. A separate 64-bit field check returned the maximum
unsigned value and preserved both the truncated-input and overflowing-index
diagnostics of the original decoder.

## Compatibility

The [corpus check](coverage.json) compared 68 repository programs against
the [previous release](../puro-trials/default-emission.json) with arithmetic
checks on and off. In both modes the unconfigured compiler matched the
previous binary with explicit `t1,t2,t3,t4`. Setting `CLUST_PURO_TRIALS=''`
reproduced the earlier PURO output. Of the 64 accepted modules, only the
two LogQuery programs and Todo changed IR. They include the byte append
helper. All four existing rejection diagnostics were identical.

The complete staged compiler produced byte-identical LLVM IR to the earlier
release. The compiler graph benchmark measures traversal of packed data.
It gives no estimate of the time to compile a complete application.
The Rust compiler backend, COLI-only mode, arithmetic policy and R345c
scheduler retain their prior behavior.
