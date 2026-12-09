# Research: `var` rebinding, promotion and performance

**Date:** 9 December 2026. **Status:** research record on the local branch `research/var-rebinding`; not normative. It changes no language rule.

Sources: [SPEC.md](../../SPEC.md) invariant 18, the [owner promotion rule](../language-transition.md#owners-and-ffi), the [value and class semantics decision](../decisions/value-and-class-semantics.md). Benchmarks: [performance/var-rebinding](../../performance/var-rebinding/README.md).

## Question

The language transition says that `var value;` "upgrades the existing read binding in place" and must "reject a borrowed parameter". The question is whether allowing a read-only binding to become mutable, or rebinding a `var` that holds a class object, costs performance, and which design to choose for three cases:

- **(a)** rebinding a `var` local that refers to a class object: `var alias = a; alias = b;`
- **(b)** making a read-only parameter mutable inside the callee: `fn f(x: T) { var x; ... }` and `var x = x;`
- **(c)** the new write-back `var` value parameters: `fn bump(var n: i32)`.

## Summary

1. The `let`/`var` flag itself costs nothing. The checker and COLI use it; MIR lowering and both native backends ignore it, and LLVM's `mem2reg` turns every scalar local into SSA values whether it is `let` or `var`.
2. What matters is **how a parameter is passed** and **whether a function holds a pointer into another frame**:
   - a read-only value-type parameter is passed **by value**, including large arrays (`[1024 x i64]` as one LLVM value);
   - a `var` parameter and every class parameter are passed as a **pointer**;
   - any pointer-typed local (a COLI "view") makes a function **not movable** to a worker in the async runtime.
3. The rule "a borrowed parameter cannot be promoted" protects the read-only guarantee that the caller relies on. It is what allows read-only data to be passed by pointer without a copy and lets the compiler state `noalias readonly` to LLVM. Promoting a **class** parameter would break this. Promoting a **value-type** parameter is harmless: it is already the callee's own copy.
4. Measured costs (Apple M3 Pro, medians of 11 alternating runs):
   - passing an 8 KiB read-only array by value to a function that is not inlined: **214.7 ms vs 25.1 ms** by pointer (8.6×). Rust passes the same `[i64; 1024]` by hidden pointer and needs 25.4 ms;
   - two pointer parameters without `noalias`: **130.0 ms**; with `noalias`: **114.0 ms**, equal to Rust `&mut`/`&` (113.9 ms);
   - a sync loop function called from a task: movable (`var m = n;`) **162.9 ms**; not movable because of `var n;` promotion **1038.9 ms**; not movable because of a `var n` parameter **1372.2 ms**. With four tasks: 183.9 ms vs 5552.8 ms vs 5514.6 ms;
   - scalar promotion, shadowing and write-back in a hot loop: no measurable difference (335–346 ms, equal to Rust);
   - class alias rebinding: no measurable difference from direct field access or Rust `&mut` rebinding (18.9–19.2 ms).
5. Recommendations: **(a)** keep rebinding as switching the object an alias refers to; **(b)** allow promotion and shadowing of value-type parameters as a callee-local copy, keep rejecting promotion of class parameters; **(c)** keep write-back semantics, but lower scalar `var` parameters as copy-in/copy-out and mark pointer parameters `noalias`. Details below.

## Method

- Host: Apple M3 Pro (6 performance and 6 efficiency cores), macOS 26.6.2, Apple clang 21.0.0, rustc 1.100.0. Clust compiler from this branch, `cargo build --release`.
- Clust programs: `clust build --release --overflow-checks=off` with the Rust fallback disabled (`CLUST_RUSTC` points to a missing file), so the LLVM backend is used. Async programs need the continuation runtime and use the Rust backend.
- Rust programs: `rustc -C opt-level=3 -C overflow-checks=off`. Both sides use `-O3`-level optimization and no overflow checks.
- Every program returns its checksum modulo 251 as the exit status; each Clust/Rust pair returns the same status.
- Timing: one warmup per executable, then 11 rounds (9 for the async programs) whose order alternates; elapsed process time including startup. Median and range are reported.
- Compiler changes are **emulated by rewriting the emitted IR** (`ir_variants.py`): `noinline` on every Clust function models a callee too large to inline or one called through a function value; `noalias` adds `noalias` to every pointer parameter; `fault` adds it only to the hidden fault-flag pointer. Rust variants add `#[inline(never)]` to the callee.
- IR counts are taken from the largest function of the `clang -O3` output. For `noinline` variants this can be `main`, so the counts are only indicative; the timing is the result.
- Task mobility is read from `mir::suspension::movable_tasks` with `mobility_probe.rs`.

## What the read-only/`var` distinction does today

| Construct | Checker and COLI | MIR and LLVM | Measured effect |
| --- | --- | --- | --- |
| `let` vs `var` local | Write permission, exclusivity | None: same `alloca`, removed by `mem2reg` | None |
| Read-only value parameter `x: T` | Owned copy, no loan | Passed by value; `[1024 x i64]` is one IR value | Large arrays are copied at each call |
| `var x: T` value parameter | Mutable loan of the caller's place | `ptr`, no `noalias` | Pointer; blocks worker mobility |
| Class parameter `c: C` / `var c: C` | Shared / exclusive loan | `ptr`, no `noalias` | Pointer; blocks worker mobility |
| `var x;` promotion | Inserts a short read loan `<promotion check>` | That loan is a view local | Blocks worker mobility |
| `var m = x;` shadowing | New owned local | Copy, then SSA | None |

The emitter writes no `noalias`, `readonly` or TBAA metadata. LLVM infers `readonly` and `captures(none)` itself, and infers `noalias` only for allocas it can see. The hidden `ptr %fault` parameter is passed to every function and may alias any other pointer for LLVM.

There is no git history for the promotion rule: the repository history starts after it was written. Its text in the language transition says what it protects: the promotion "neither clones nor moves the value", must not overlap a live exclusive loan, and must keep a live shared loan's read guarantee. A promoted borrowed parameter would write through the caller's shared loan.

## Current behaviour of the three cases

Checked with `clust eval` on this branch.

| Program | Result |
| --- | --- |
| `fn f(x: i32) { var x; x += 1; return x; }`, caller keeps `a` | Accepted; the caller's `a` is unchanged (copy) |
| `fn f(x: i32) { var x = x; ... }` and `var y = x;` | Accepted (copy) |
| `fn f(xs: {i32; 3}) { var xs; xs[0] += 1; ... }` | Accepted; the caller's array is unchanged |
| `fn f(c: C) { var c; c.v += 1; }` | `E0317` "cannot promote a borrowed binding" |
| `fn f(c: C) { var d = c; d.v += 1; }` | `E0317` "assignment requires a mutable place", note at `c`: "this binding only grants readonly access" |
| `var alias = a; alias.v += 10; alias = b; alias.v += 100;` (both `var`) | Accepted; `a.v = 11`, `b.v = 102` |
| Same with `let a` | `E0317` at the write through `alias` |
| `var alias = a; alias = C.new(5);` | `E0382` "rebinding an alias requires an existing place" |
| `var alias = a; a.v = 7; return alias.v;` | `E0381`, the write conflicts with the live alias |
| `fn r(var c: C, d: C) { c = d; }` | `E0317`: `d` is read-only |
| `fn r(var c: C) { var c2 = c; c2.v = 3; }` | Accepted; updates the caller's object |

## Measurements

Raw output of `measure.py` and `ir_variants.py`. "Exit" is the checksum status.

### Read-only large value parameter (`array_sum_*`)

`sum` reads a `{i64; 1024}` 400,000 times; the caller changes one element between calls.

| Variant | Median | Range | Exit |
| --- | ---: | ---: | ---: |
| Clust read-only `xs: {i64; 1024}`, inlined | 58.3 ms | 57.6–63.4 | 176 |
| Clust read-only, not inlined | 214.7 ms | 213.5–231.2 | 176 |
| Clust read-only, not inlined, `noalias` | 215.2 ms | 213.6–224.6 | 176 |
| Clust `var xs`, inlined | 25.9 ms | 25.3–30.7 | 176 |
| Clust `var xs`, not inlined | 25.1 ms | 24.3–28.7 | 176 |
| Clust class `Buffer` holding the array, not inlined | 25.1 ms | 24.9–27.8 | 176 |
| Rust `[i64; 1024]` by value, inlined | 57.7 ms | 57.1–59.9 | 176 |
| Rust by value, `#[inline(never)]` | 25.4 ms | 24.8–25.9 | 176 |
| Rust `&[i64; 1024]`, `#[inline(never)]` | 25.5 ms | 24.9–31.0 | 176 |
| Rust `&mut [i64; 1024]`, `#[inline(never)]` | 25.4 ms | 24.8–39.3 | 176 |

Signatures after `clang -O3`:

```llvm
; read-only parameter
define internal fastcc i64 @clust.f0([1024 x i64] %a0)
; var parameter
define internal fastcc i64 @clust.f0(ptr nonnull readonly captures(none) %a0)
```

The inlined read-only and Rust by-value versions both copy the array once per call (58 ms). A non-inlined Clust call materializes the 8 KiB value in registers and stack slots on both sides (215 ms). Rust's ABI passes large values by hidden pointer, so it needs no copy when the callee does not write.

### Two array parameters (`axpy_*`)

`y[i] += k * x[i]` over 1,024 elements, 400,000 calls; `y` is always `var`.

| Variant | Median | Range | Exit |
| --- | ---: | ---: | ---: |
| Clust `x` read-only (by value), inlined | 148.9 ms | 147.8–152.0 | 50 |
| Clust `x` read-only, not inlined | 303.9 ms | 300.0–314.9 | 50 |
| Clust `var x` (pointer), inlined | 113.4 ms | 111.7–119.6 | 50 |
| Clust `var x`, not inlined | 130.0 ms | 128.2–136.7 | 50 |
| Clust `var x`, not inlined, `noalias` on pointers | 114.0 ms | 112.1–120.9 | 50 |
| Clust `var x`, not inlined, `noalias` only on `%fault` | 130.1 ms | 128.4–142.7 | 50 |
| Rust `&mut`, `&`, `#[inline(never)]` | 113.9 ms | 111.8–123.3 | 50 |
| Rust `&mut`, by value, `#[inline(never)]` | 114.1 ms | 111.5–130.5 | 50 |

Without `noalias` LLVM keeps one load–multiply–store per iteration, because a store to `y` might change `x`:

```llvm
define internal fastcc void @clust.f0(ptr nonnull captures(none) %a0, ptr nonnull readonly captures(none) %a2, i64 %a4) {
index_ok21:
  %t25 = load i64, ptr %t22
  %t37 = load i64, ptr %t36
  %t40 = mul i64 %t37, %a4
  %t44 = add i64 %t40, %t25
  store i64 %t44, ptr %t22
```

With `noalias` the loop is unrolled and interleaved four ways (`vector.body` with four independent loads, multiplies and stores per iteration). The fault pointer did not block this loop because it is not written inside it with overflow checks off.

### Promoting a large read-only parameter (`promote_*`)

The callee makes the parameter mutable, increments element 0 and sums.

| Variant | Median | Range | Exit |
| --- | ---: | ---: | ---: |
| Clust `xs: {..}` + `var xs;` (current by-value ABI), inlined | 82.0 ms | 80.1–90.4 | 82 |
| Clust same, not inlined | 214.6 ms | 211.0–220.6 | 82 |
| Clust `var xs` + `var c = xs;` (pointer, copy in callee), inlined | 59.0 ms | 58.3–60.8 | 82 |
| Clust same, not inlined | 58.6 ms | 56.1–62.4 | 82 |
| Rust `mut xs: [i64; 1024]`, `#[inline(never)]` | 59.6 ms | 58.4–71.6 | 82 |
| Rust `&[i64; 1024]` + `let mut xs = *xs;`, `#[inline(never)]` | 66.1 ms | 64.9–82.8 | 82 |

Copying the array once in the callee costs about 33 ms over 400,000 calls (≈ 83 ns per 8 KiB), compared with 25 ms for read-only access by pointer. This is the price of copy-on-promotion; the current by-value ABI pays more without inlining.

### Scalar parameter changed in the callee (`scalar_*`)

Collatz step counts for 1..3,000,000.

| Variant | Median | Range | Exit |
| --- | ---: | ---: | ---: |
| Clust `n: u64` + `var n;` | 336.3 ms | 331.8–348.8 | 57 |
| Clust `n: u64` + `var m = n;` | 346.4 ms | 331.0–371.7 | 57 |
| Clust `var n: u64` (write-back) | 339.5 ms | 331.3–365.1 | 57 |
| Clust write-back, not inlined | 346.3 ms | 330.9–395.9 | 57 |
| Rust `mut n: u64` | 335.2 ms | 332.0–381.3 | 57 |
| Rust `n: &mut u64` | 357.9 ms | 334.3–377.2 | 57 |

All variants are within run-to-run noise. Without inlining the write-back version keeps one extra `alloca` and store; it does not show in time.

### Class alias rebinding (`class_*`)

200,000,000 iterations of `var alias = p; alias.x += i; alias = q; alias.y ^= alias.x + i;`.

| Variant | Median | Range | Exit |
| --- | ---: | ---: | ---: |
| Clust rebinding alias | 19.2 ms | 18.5–21.4 | 167 |
| Clust direct `p.x`, `q.y` | 18.9 ms | 18.5–24.3 | 167 |
| Rust `let mut alias = &mut p; ...; alias = &mut q;` | 19.2 ms | 18.9–30.7 | 167 |

LLVM reduces all three to the same closed-form loop: an alias that switches between two known objects is free.

### Task mobility (`async/`)

A sync function `spin(n)` sums Collatz step counts for 1..1,500,000 and is called from spawned tasks. `movable_tasks` result and timing (9 runs):

| Parameter form | Callee movable | Caller movable | 1 task | 4 tasks |
| --- | --- | --- | ---: | ---: |
| `n: u64` + `var m = n;` | yes | yes | 162.9 ms | 183.9 ms |
| `n: u64` + `var n;` | **no** (`<promotion check>` view) | no | 1038.9 ms | 5552.8 ms |
| `var n: u64` | **no** (parameter view) | **no** (argument `<temporary>` view) | 1372.2 ms | 5514.6 ms |

A movable function runs as an offloaded worker phase (`Offload::new` in the generated code) on another core. A non-movable one runs inside the task's resume function on the scheduler thread; there the loop is also compiled less well, so even one task is 6–8× slower. The `var n;` result is an artifact of how the checker validates promotion, not of promotion itself.

In continuation frames a write-back parameter is stored as a pointer into the caller's frame (`v0: *mut u64`), so the caller's frame must stay at a stable address while the callee is suspended. A promoted or shadowed parameter is a plain `u64` slot.

### Compile time

`CLUST_COMPILER_TIMINGS`, contract pass 3:

| Program | Pass 3 |
| --- | ---: |
| `scalar_promote` | 4.35 ms |
| `scalar_shadow` | 4.29 ms |
| `scalar_writeback` | 5.76 ms |
| `array_sum_readonly` | 2.45 s |
| `array_sum_var` | 2.68 s |

The choice between the forms does not affect compile time noticeably. Unrelated finding: a 1,024-element array literal takes 2.5 s in contract pass 3 (10 s for two literals in `axpy`), so large literals scale poorly. Fixed later: pass 3 now takes 4.6 ms for `array_sum_readonly` and 7.4 ms for `axpy_var` (see the build-time section of the checkpoint plan).

Binary sizes: all LLVM-built Clust programs are 16,848 bytes except those where a large array is passed by value (50,208 bytes, the by-value copy code).

## Semantic and safety costs

- **COLI proofs.** Promotion of an owner needs: initialized on every path, no live exclusive loan, shared loans ended before the first write. A value-type parameter is an owner with no loans, so promotion needs nothing more. A class parameter is a shared loan of the caller's object; promotion would need either a write through a shared loan (unsound for the caller, who may rely on the object being unchanged and may hold other read aliases), a deep copy (classes are not copyable), or a move (changes the call contract).
- **Diagnostics.** `var d = c;` for a read-only class parameter is accepted and only the later write fails with a note at `c`. A direct message would be better: "`d` refers to the read-only parameter `c`; declare `var c: C` to change it".
- **`Cell<T>`.** Shared writes to `cell.val` make `noalias readonly` invalid for any parameter whose type contains a `Cell`, exactly as Rust excludes `UnsafeCell` from `noalias`. Exporting `noalias` must skip such types (and class types reachable from them).
- **Weak references.** Rebinding or promotion does not change object identity; `weak T` sees no difference. Replacement semantics for (a) would destroy objects that weak references observe, which is a reason to avoid it.
- **Task mobility.** Any pointer local pins the function to the scheduler thread today. Designs that keep parameters as values preserve mobility.

## Candidate designs and recommendation

### (a) Rebinding a `var` local that holds a class object

| Design | Performance | Semantics |
| --- | --- | --- |
| Forbid | No gain: rebinding was measured as free | Loses cursors, `current = next` traversal |
| Copy | Not possible: classes are not copyable | — |
| **Alias switches objects (current)** | Same as direct access and Rust (19 ms) | Matches reference-like classes, as in C#/TypeScript |
| Replace the target object | Destructor call per assignment; breaks weak identity | Surprising: `alias = b` would change `a` |
| SSA renaming | What LLVM already does for the current design | Not a language-level choice |

**Recommendation: keep "alias switches objects".** `alias = b` makes `alias` refer to `b`'s object and never changes `a`. It costs nothing and matches the class model. A later extension may let a borrowed alias take a newly created object (`alias = C.new(5)`, today `E0382`); that needs a drop flag when the binding owns the object on some paths only, and is not performance-sensitive.

Compiler work: none for the semantics. Optional: allow an owned value after a borrow with a drop flag; improve `E0382`'s text for that case.

### (b) Promoting a read-only parameter inside the callee

| Design | Value types | Classes |
| --- | --- | --- |
| Forbid | Costs users the `var n;` idiom, gains nothing | Keeps the caller's read guarantee |
| **Copy-on-promotion (callee-local copy)** | Free for scalars; one copy for large aggregates, only in functions that promote | Not possible without deep copy |
| Write through to the caller | Changes caller-visible semantics of a read-only parameter | Breaks the caller's read guarantee and `noalias readonly` |
| SSA renaming | Equivalent to the copy for scalars; LLVM already does it | — |

**Recommendation:**

1. **Value-type parameters: allow both `var x;` and `var x = x;` as a callee-local copy**, as today. The caller never sees the change. For scalars this is free (measured equal to Rust `mut n`).
2. **Class parameters: keep rejecting promotion** (`E0317`). The diagnostic should point to `var c: C` in the signature. This is the rule the original design introduced; it protects the read-only contract that lets read-only data be shared without a copy.
3. **Fix the mobility artifact:** a promoted owner with no possible loans (every by-value parameter, and any local with no live loan) must not create a `<promotion check>` view, or `movable_tasks` must ignore such checks. Measured effect: 1038.9 → 162.9 ms for one task.
4. **Change the ABI for large read-only values:** pass read-only value parameters larger than two machine words by pointer, marked `noalias readonly` when the type contains no `Cell`. Measured: 214.7 → 25 ms for an 8 KiB array. A function that promotes such a parameter copies it at the promotion point (or the compiler keeps the by-value ABI for that function); measured cost ≈ 83 ns per 8 KiB copy, the same as Rust.

### (c) Write-back `var` value parameters

| Design | Performance | Semantics |
| --- | --- | --- |
| Forbid (copy only) | Best mobility | Loses the decided feature |
| **Borrow of the caller's place (current)** | Pointer; no `noalias`; pins callee and caller to the scheduler thread | As decided |
| Copy-in/copy-out (value-result) | Values in registers; keeps mobility | Same observable result, because COLI guarantees no other access to the place during the call |
| Pointer with `noalias` | Matches Rust `&mut` (114 ms vs 130 ms) | Needs the `Cell<T>` exclusion |

**Recommendation: keep the write-back semantics and choose the lowering per type.**

1. **Scalars and small value types:** lower as copy-in/copy-out. The callee receives the value and returns the updated value with its result; the caller stores it back after the call. Because the place is exclusively borrowed for the call, no other code can observe the difference while the callee runs. The one difference is a fault inside the callee: with copy-out the caller's place keeps its old value. A fault unwinds the caller, so only cleanup code that reads the place could see it; the lowering must either prove that none does or also copy out on the fault path. This removes the view locals and restores task mobility (1372.2 → about 163 ms in the measured case).
2. **Large value types and classes:** keep the pointer and emit `noalias` on `var` parameters (exclusive loan) and `noalias readonly` on read-only class parameters, both omitted when the type can reach a `Cell`. Measured: 130.0 → 114.0 ms, equal to Rust.
3. Consider `noalias` on the hidden `%fault` pointer: it is valid (no Clust value aliases it) and costs nothing, although it made no difference in these loops.

## Implementation notes

- `check/blocks.rs`, `StatementKind::Promote`: skip the `<promotion check>` borrow when the local is a by-value parameter or has no live loans; keep it otherwise.
- `check/methods.rs`, `parameter_modes`, and `llvm.rs`: introduce a "by reference, read-only" mode for large copyable read-only parameters and emit `ptr noalias readonly` for it.
- `llvm.rs` function headers: add `noalias` to `var` view parameters and `noalias readonly` to read-only class parameters when the type contains no `Cell`.
- MIR lowering of calls: copy-in/copy-out for scalar `var` parameters; `mir::suspension::movable_tasks` then no longer sees a view.
- Diagnostics: `var d = c;` on a read-only class parameter, and promotion of a class parameter, should suggest `var c: C`.
- Tests: the existing `var_parameters` suite, plus mobility assertions for promoted and `var` scalar parameters and an IR test for `noalias`.

## Reproduction

```sh
cargo build --release --locked -p clust -p clust-runtime
cd performance/var-rebinding
python3 generate.py
python3 measure.py /tmp/var-rebinding 11
python3 ir_variants.py /tmp/var-rebinding-ir 11
```

The async programs are in `performance/var-rebinding/async` and are built with `clust build --release --overflow-checks=off`.

## After implementation

The recommendations landed in four commits on `compiler/strict-application-syntax`: the language rules (a)–(c) in SPEC 9.5 and the decision record; promotion of a copyable owner without the internal borrow; read-only values larger than 16 bytes passed as `ptr noalias readonly dereferenceable(N)` with a copy only in functions that promote; and copy-in/copy-out for `var` parameters of at most 16 bytes on direct calls, with `noalias` on the remaining borrowed parameters (`noalias readonly` for read-only classes) except types that reach `Cell<T>`, a weak target or a raw pointer. A copied-in value is not written back when the callee faults; tests cover this in both interpreters and both native backends.

Same machine and toolchain as above, release build, medians of 7 alternating runs. "Not inlined" is the `noinline` variant of `ir_variants.py`, which models a callee that is too large to inline; the compiler now emits the `noalias` attributes itself, so its `noalias` variant no longer differs. Rust is the closest hand-written equivalent from the same run.

| Benchmark | Before | After | Rust |
| --- | ---: | ---: | ---: |
| `array_sum_readonly`, not inlined | 214.7 ms | 24.2 ms | 25.1 ms (by value, `#[inline(never)]`) |
| `array_sum_readonly`, inlined | 58.3 ms | 56.9 ms | 58.3 ms (by value) |
| `axpy_readonly`, not inlined | 303.9 ms | 111.4 ms | 114.0 ms (by value) |
| `axpy_readonly`, inlined | 148.9 ms | 141.7 ms | 148.1 ms (by value) |
| `axpy_var`, not inlined | 130.0 ms | 113.0 ms | 112.8 ms (`&mut`, `&`) |
| `promote_param` (`xs: {..}` + `var xs;`), not inlined | 214.6 ms | 95.0 ms | 59.7 ms (`mut xs`) |
| `promote_param`, inlined | 82.0 ms | 60.0 ms | 59.0 ms |
| `scalar_writeback` (`var n: u64`) | 339.5 ms | 333.9 ms | 336.1 ms (`&mut u64`) |
| `class_alias_rebind` | 19.2 ms | 19.0 ms | 19.2 ms |
| Async, 1 task, `var n;` promotion | 1038.9 ms | 165.9 ms | — |
| Async, 1 task, `var n: u64` parameter | 1372.2 ms | 1321.2 ms | — |
| Async, 1 task, `var m = n;` shadowing | 162.9 ms | 163.6 ms | — |
| Async, 4 tasks, `var n;` promotion | 5552.8 ms | 180.2 ms | — |
| Async, 4 tasks, `var n: u64` parameter | 5514.6 ms | 1458.6 ms | — |
| Async, 4 tasks, `var m = n;` shadowing | 183.9 ms | 179.8 ms | — |

All variants keep their exit codes. With `CLUST_TASK_DIAGNOSTICS=1` every async variant now reports one worker submission per task.

Remaining gaps:

- **Promotion of a large parameter, not inlined (95 ms vs 60 ms).** Closed: a function that promotes a large read-only parameter now writes the caller's argument temporary in place (`ptr noalias dereferenceable(N)` without `readonly`), and an argument that is the last use of a local passes that local's memory without a copy. Measured 95.0 → 58.1 ms against Rust 57.6 ms. Functions reached through function values, tasks or storage calls keep the read-only ABI and the callee copy.
- **A `var` scalar parameter in an async program (1321 ms vs 164 ms).** The task is now movable and runs on a worker; four tasks run in parallel (5514.6 → 1458.6 ms). The loop itself is still slow because async programs use the Rust fallback, whose structured emitter accepts only functions without borrowed locals in HIR, so `spin` is emitted as a program-counter loop. The LLVM backend compiles the same function as fast as the other forms (`scalar_writeback`). This closes once async programs build through LLVM (checkpoint 6) or the structured emitter learns the copy-in/copy-out form.
- **The Rust fallback** passes large read-only values as Rust arrays by value; rustc already lowers them to a hidden pointer, so no separate change was made there.
