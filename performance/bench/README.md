# bench

The [application benchmark design](../../docs/language-transition.md#application-performance-experiment) defines the build-time and runtime comparisons for the native compiler. The programs here measure individual operations.

These Clust programs isolate arithmetic loops, scalar calls, aggregate operations and class allocation. Use the same overflow policy, optimization level and compiler toolchain on both sides of a measurement. The workspace test suite checks the source programs and keeps the comparative timing probe opt-in.

## Native Collatz comparison

The Clust and Rust versions both search starting values from 1 through 1,999,999 and return the maximum step count modulo 251. On aarch64-apple-darwin, both returned 54. A local run used Apple Clang 21.0.0 and rustc 1.100.0 (LLVM 23.1.5), default host targets and disabled overflow checks. Build commands from the repository root:

```sh
clust build performance/bench/collatz.cl --release --overflow-checks=off -o /tmp/collatz-clust
rustc -C opt-level=3 -C overflow-checks=off performance/bench/collatz.rs -o /tmp/collatz-rust
```

Elapsed time includes process startup. After one warmup per executable, five timed pairs alternated execution order.

| Program | Median | Range | Executable size |
| --- | ---: | ---: | ---: |
| Clust | 215.9 ms | 214.2–228.3 ms | 16,848 bytes |
| Rust | 215.4 ms | 214.7–224.0 ms | 467,824 bytes |

This arithmetic workload exercises integer control flow. The binaries link different startup libraries. Application throughput, allocation behavior and scheduler performance require separate measurements.

## Vector growth and capacity reuse

The `vec_reuse.cl` and `vec_reuse.rs` programs append 65,536 pseudo-random
unsigned integers, read them in a permuted order, clear the vector and reuse
its capacity for 128 rounds. Both print the checksum `332701564844113920`.
The Clust executable was built with the Rust fallback unavailable. Using the
Collatz build flags above on the same host, nine alternating timed pairs after
one warmup gave the following process elapsed times.

| Program | Median | Range | Executable size |
| --- | ---: | ---: | ---: |
| Clust | 10.43 ms | 10.28–14.05 ms | 33,568 bytes |
| Rust | 14.14 ms | 14.02–24.36 ms | 472,160 bytes |

The measurement includes process startup and writing the checksum. It measures
one plain-element workload and does not cover per-element destructors.

## Vector axpy and aliasing attributes

`vec_axpy.cl` and `vec_axpy.rs` add three times one 4,096-element `Vec<i64>` into another 100,000 times; both exit with 7. Built with `-O3` and overflow checks off on an Apple M3 Pro: Clust 130 ms, Rust 50 ms. After LLVM inlines `axpy` into `main` the Clust inner loop has no bounds checks left but stays scalar; with `axpy` kept out of line it takes 90 ms.

This program and the 20 programs in `bench` and `var-rebinding` were used to decide which pointer attributes to add (checkpoint item F):

- `nonnull`, `align 8` and `captures(none)` on every `noalias` parameter, and `dereferenceable(1)` on the fault flag: 7 programs compile to identical machine code and the other 13 run in the same time.
- `noalias` on both `Vec` parameters of `axpy`: no change inlined (130 ms) or out of line (90 ms). Scoped alias metadata for distinct `Vec` buffers would state the same fact for the buffers, and the measurement shows that aliasing is not what keeps the loop scalar.

None of these attributes was added. The remaining gap is in how the loop reaches the vectorizer, not in alias information.
