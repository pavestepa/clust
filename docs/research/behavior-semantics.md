# Clust as an executable specification

Research proposal, 12 December 2026. This document proposes a language profile for representation synthesis. It changes neither compiler behavior nor normative rules. [Foundation](../../SPEC.md), its [amendment](../language-transition.md) and the [checkpoint record](../native-compiler-checkpoints.md) remain authoritative. Examples below use proposed library APIs and syntax. The [syntax reference](../syntax.md) covers the existing grammar.

The later [behavior revision](../semantics/behavior.md) replaces the earlier assignment, promotion, closure, effect and cleanup proposals below.

## Recommendation

Keep imperative Clust with explicit sequencing, class and struct aggregates with identity preserved where observable and explicit communication through a small library. Infer effects from ordinary code. Give each operation a straightforward sequential meaning first. Optimize across calls, modules and suspension only under a checked contract. The unit of representation selection is a particular flow of values between producers and consumers. A type declaration alone gives too little information.

Consider an age used once for counting and also returned in an audit response. The count path can consume one predicate bit. The response still needs the exact age. They may share a decode, retain a slice or decode twice if the source is immutable and replayable. If the second use is on a rare branch, include reconstruction and retained input in its cost. Never discard information that a reachable branch can request without a valid recovery plan.

## Baseline and decisions

The left column summarizes source rules and accepted targets. Backend coverage varies. The right column is proposed wherever it adds or changes a rule.

| Existing Clust | Decision for synthesis |
| --- | --- |
| UTF-8 .cl files, ASCII identifiers, nested block comments, line comments, semicolons on statements, optional field separators at line breaks | Keep lexical rules, precedence and explicit returns. Reserve compiler-generated names beginning with $ only. |
| mod, use, dotted paths, renamed and grouped imports, private defaults and pub | Keep lexical visibility. Export semantic summaries alongside signatures. Private storage remains opaque. |
| Fixed-width integers through 128 bits, pointer-sized integers, f32/f64, bool, char, unit, contextual literals defaulting to i32, explicit as | Keep source widths and checked integer arithmetic in all builds. Physical narrowing never changes source arithmetic. |
| let, var, promotion via var x;, writable parameters without call-site markers | Preserve promotion of initialized owners and copied parameters. Reject promotion of borrowed class parameters. Give all writable parameters the same fault behavior. |
| Tuples, fixed arrays {T; N}, literals {a, b}, enums with payloads, type aliases | Use [square array literals and transparent aliases](../semantics/declarations.md). Composite copyability depends on contents. |
| Classes, single inheritance, interfaces, extend, default methods, generic bounds and defaults, const generics | Add struct with no class inheritance. Preserve nominal contracts. No implicit structural matching or public layout. |
| fn, methods without fn, self, var self, colon results, omitted unit, typed lambdas, mutable callables | Require fn in class, struct and interface methods. Preserve extend. Infer access, suspension and other effects independently. Keep call syntax uniform. |
| if/else, while, loop, for, break, continue, return, exhaustive match with guards, short-circuit booleans | Keep ordered evaluation and first matching arm. Preserve iterator calls with observable effects. |
| Option and Result, explicit match, no implicit null | Keep ordinary failures as values. Distinguish faults and cancellation. |
| str, String class, Vec, fixed arrays, byte iteration | Introduce value String and Array<T> in a versioned profile. Preserve legacy types in existing modules. |
| Class loans and transfers, weak T, deterministic drop, planned task-local Cell<T> | Keep identity observable only through specified operations. Add Shared<T> for synchronized state. |
| Direct async calls, deferred spawn, consuming join/cancel, scoped cleanup | Preserve logical tasks. Choose stack, frame, worker and driver independently. |
| C ABI, unsafe* scopes, trusted adapters, no application pointers or views | Materialize only the representation promised at a boundary. |

Evidence for the baseline includes [binding tests](../../compiler/rust/core/tests/var_parameters.rs), [effect fixtures](../../compiler/rust/core/tests/effects.rs), [cleanup](../../compiler/rust/core/src/llvm/cleanup.rs), [frames](../../compiler/rust/core/src/llvm/frame.rs) and [concurrent examples](../target-examples/clust_async.cl). Internal parser fixtures use forms retired from application syntax. A target example alone does not establish native support.

## Observable behavior

Define a reference execution over typed values, logical object identities, live owners, task trees and an ordered event log. Each expression yields a value, propagates a fault, suspends, observes cancellation or diverges. Result.Err is a normal value. Record public results, visible writes, I/O and foreign calls, synchronization, weak observations, user cleanup, error payloads and specified source locations. Include termination and progress under the same environment assumptions. Erase internal allocations, worker identifiers, queue traffic, physical copies and unobservable scheduling steps.

For deterministic code require the same observations. For concurrency every generated history must be allowed by the source for the same external inputs, respecting real-time precedence, blocking and progress. Preserve source guarantees even when removing possible interleavings. A serial schedule that deadlocks a producer and consumer fails this test. Treat clock reads and randomness as external inputs. Elapsed instruction time, internal stack depth and allocation counts are outside this model. Explicit deadlines, quotas and fallible allocation APIs remain observable. Unrecoverable host exhaustion is outside the equivalence claim.

For a program point, two states may share an encoding if every legal continuation under the same inputs has indistinguishable future observations, including permitted concurrent histories. A sufficient implementation test is a reconstruction relation from physical state to the demanded logical facts, preserved by each step and exit. Unknown separately compiled consumers demand the entire public contract. Losing proof removes a candidate. It never makes a valid program illegal.

### Evaluation, numbers and failures

- Evaluate receiver, arguments and operands once from left to right. Compute a writable destination including indices once before its right side. Commit the assignment after successful evaluation. Compound assignment reads the old value once. A failed bounds check precedes later argument effects.
- Require bool conditions. Evaluate only the chosen branch. Match evaluates its subject once and guards in order. Commit ownership transfers only after a guard succeeds. Iterate one source once in logical index order via len() and at(). Reject mutation invalidating a live iteration loan.
- Check integer overflow, zero divisors, signed minimum divided by minus one, invalid shift counts and out-of-range integer conversions. Provide explicit wrapping operations. Float arithmetic rounds at source precision with ties to even. Preserve signed zero, infinities and observable NaNs. No implicit reassociation or fused rounding. Float-to-integer casts truncate toward zero and fault for nonfinite or unrepresentable results. A char is a Unicode scalar.
- Evaluate const initializers at compile time with the same rules. Reject cycles and faults there. Permit immutable static data with constant initialization. Mutable global state requires synchronization. Speculative folding in ordinary code must preserve unreachable faults as unreachable.
- A fault unwinds initialized resources. A second fault during unwinding aborts. Never hoist a possibly failing operation ahead of an earlier observable event. Preserve error position and precedence even when processing in parallel.

### Identity, mutation and cleanup

Assignment of a value produces an independent logical copy. Physical sharing requires isolation on write. A class or struct assignment borrows or transfers the same object. Rebinding a mutable local changes its target. A writable class parameter mutates its object and cannot replace the caller's binding. A read loan excludes conflicting mutation through its last possible use. An exclusive loan excludes overlapping access. Distinct indices may use a runtime disjointness check before entering a call. Reject known overlap. Track loans through captures, returns, pending I/O and descendants. A returned borrow must have a proven live origin for every use. No implicit deep clone, raw address, ref pattern or dereference.

**Proposed breaking correction.** Every completed write through a var parameter is visible during subsequent cleanup, including on fault. The [current decision](../decisions/value-and-class-semantics.md#rebinding-and-promotion) exposes a copy-back difference for small values. In the Guard test, writing 5 over 1 then failing must expose 5 for direct and indirect calls at every size. Use direct access, flush on unwind or prove the difference invisible. Revise the existing fault test only upon adoption. This removes a dependency on representation size.

Keep [construction](../semantics/construction.md) and [inheritance](../semantics/inheritance.md). Require one public new, base initialization once before derived access, definite initialization, no escaping partial self, implicit compatible public overrides, lexical private access and nonvirtual construction and destruction. Preserve concrete dispatch through base values. Invalidate weak observers before user destruction. A typed weak T supports is_alive() and scoped with returning Option. No escaping loan or resurrection. Reject unprovable owning cycles. A weak edge can break a cycle.

Destroy live roots in reverse successful initialization order, inner scope first. Resolve derived cleanup before base cleanup. Within each layer run its drop then release live fields in reverse initialization order under this proposal. On partial failure release only initialized components and completed base layers. Moves retire the source obligation. On replacement evaluate the incoming owner first and release it if old cleanup fails. Physical reclamation may move independently of logical cleanup. Never coalesce distinct observable identities or remove an effectful destructor.

### Functions and effects

A plain interface parameter introduces a fresh constrained type. Use a named generic for a relationship between parameters. Prefer specialization where facts permit. Use checked runtime dispatch for heterogeneous values with eligible methods. Require coherent implementations, explicit resolution of ambiguous defaults and no stronger receiver or effect requirements on overrides. Retain the identity of a forwarded concrete value when provable.

A callable type (A) => B permits read invocation. A leading var permits mutable captures and requires writable invocation. A result async B allows suspension. A synchronous implementation may satisfy it. Infer read, exclusive and transferred captures from use. A capture consumed by invocation makes the closure single-use. Reject repeated calls or passing it to a reusable contract. A stored closure must own its captures or prove their full lifetime. A function, method or closure satisfying the same invocation contract can use the same call site.

Infer a conservative summary for every specialization and recursive group until stable.

| Fact | Consequence |
| --- | --- |
| Reads and writes by logical path, alias sets and returned origins | Reorder only independent operations. Include reachable state. |
| Possible fault, divergence, cleanup, weak observation | Dead results alone cannot justify removal. |
| I/O, clock, random, foreign retention, synchronization | Preserve ordered effects and external resource lifetimes. |
| Suspension, cancellation, spawn, affinity | Constrain frame storage, migration and safe points. |
| Ranges, cardinality, demanded fields, replayability | Enable narrower storage, fusion and recomputation. |

Union possible effects at joins and intersect proven guarantees. Widen unbounded facts to unknown. Include callbacks and implicit cleanup. Unknown code gets the broadest effects allowed by its published contract. Export checked summaries and invalidate dependents on changes. For separate compilation propose optional #[pure] for deterministic operations over inputs without external effects and #[total] for guaranteed termination without faults or cancellation. Check both promises, including callees. Pure alone permits faults. Total alone permits writes. Reject unverifiable promises in safe code. Neither annotation is needed for local inference.
