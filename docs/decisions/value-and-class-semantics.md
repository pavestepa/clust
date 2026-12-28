# Decision: value and class semantics

Historical record. [SPEC §12.2](../../SPEC.md#122-system-operations-in-unsafe) supersedes the pointer prohibition for raw operations inside `unsafe*`. Explicit COLI views remain unavailable. The [behavior revision](../semantics/behavior.md) supersedes assignment and parameter promotion and withdraws the Cell proposal.

**Date:** 8 December 2026. **Status:** accepted; the compiler change is pending (see [native compiler checkpoints](../native-compiler-checkpoints.md#tracked-language-surface-changes)).

Normative sources: [SPEC.md](../../SPEC.md) Sections 9.3–9.6 and invariant 39, refined by the [language transition](../language-transition.md#owners-and-ffi). This record explains the decision and its consequences.

## Decision

1. **No views or dereference in application source.** Application code has no `ref` or `ref var` patterns, no prefix `*` dereference and no view rebinding. The CLI and the language server reject these forms with `E0109`.
2. **Value types copy.** Integers, floating-point numbers, `bool`, `char`, and tuples, fixed arrays and plain-data enums whose components are all value types are copied on assignment and argument passing.
3. **Classes are reference-like.** Assigning or passing a class value never copies the object. COLI infers whether each use borrows the object or transfers ownership. A tuple, array or enum that contains a class value is not implicitly copied; its class parts follow the class rule.
4. **`var` parameters update the caller.** A `var x: T` parameter lets the callee change the caller's value, for value types too. For a class this means mutating the object; replacing the caller's object through the parameter remains rejected. A `var self` receiver mutates the object. The call site needs no marker.
5. **Shared mutable state lives in a class.** State that must outlive a single call, or be reachable from several places, is held by a class. For the common case the standard library will provide the generic class `Cell<T>` with one public field `val: T` (planned, not implemented; see [Cell<T>](#cellt)). A class does not imply heap allocation: COLI may keep it on the stack, inline in its owner or in registers.

## Rationale

- **One rule.** As in C# and TypeScript, the type decides the behavior: values copy, objects are shared by reference. Users do not choose between a value, a view and a dereferenced view at each use.
- **No pointer-like constructs.** `ref`, `*view` and view rebinding were the remaining places where application code reasoned about addresses. Removing them completes the "no pointers in application source" rule.
- **Zero cost.** Because a class does not imply heap allocation, wrapping a value in a class (or in a `Cell<T>`) costs nothing when COLI can prove the object stays local. The physical representation stays a compiler decision.

## Consequences

- Two simultaneous mutable aliases to elements of a value array are not expressible. Write `numbers[0] += numbers[1];` directly instead of binding views to both elements.
- To share a mutable value between places, put it in a class or a `Cell<T>`.
- Point 4 changed earlier behavior, in which a value-type `var` parameter updated only the callee's copy. The compiler now passes such an argument as a mutable borrow of the caller's place, in both native backends and both reference interpreters. The argument must be a mutable place. An immutable binding and a temporary, such as `bump(4)` or `bump(compute())`, are rejected with `E0317`, because the update would be lost; store the value first, as in `var t = compute(); bump(t);`. The same applies to a `var self` receiver.
- Examples that use `ref` patterns or `*view` must be rewritten: `views`, `borrowed_classes`, `borrowed_results`, `borrowed_storage`, `borrowed_storage_write`, `enum_refinement` and `storage_modes`. The target [views](../target-examples/views.cl) example already follows this decision.
- Compiler-internal views remain: COLI still represents borrows, base-class views and closure captures internally. The decision concerns only source syntax and observable semantics.

## Rebinding and promotion

**Status:** accepted 9 December 2026. Evidence: [research record](../research/var-rebinding.md).

1. **Class alias rebinding.** `var alias = a; alias = b;` makes `alias` refer to `b`'s object. It never changes or replaces `a`'s object. The measured cost is zero.
2. **Promoting a read-only value parameter.** `fn f(x: T) { var x; ... }` and `var x = x;` create the callee's own copy for a value type `T`; the caller never sees the change.
3. **Promoting a read-only class parameter** is rejected with `E0317`; the caller keeps read access to the object. Declare the parameter as `var c: C` instead.
4. **`var` parameters keep write-back semantics** (point 4 above). The compiler chooses the lowering: on direct calls, values of at most 16 bytes are copied in and copied back after the call; larger values, classes and calls through a function value pass the place by address, marked as not aliased where the type has no shared interior mutability (`Cell<T>`, weak targets). If the callee fails with a runtime fault, a value copied in is not written back, so cleanup code that runs while the fault propagates sees the caller's place with the value it had before the call; a value passed by address keeps the writes made before the fault. Only cleanup code can observe this, because the caller does not continue after the fault.

## Cell<T>

**Status:** accepted 8 December 2026, not implemented.

`Cell<T>` is an ordinary generic class in the planned `core.cell` module. It holds one public field `val`:

```clust
pub class Cell<T> {
    pub val: T
    new(val: T) { self.val = val; }
}
```

1. **Explicit access.** The inner value and its methods are reached through `val`: `cell.val`, `cell.val += 1`, `cell.val.abs()`. A `Cell<T>` is not implicitly converted to or from `T`.
2. **Class semantics.** Passing or assigning a `Cell<T>` shares the same cell and never copies the inner value. COLI chooses its placement; a cell does not imply heap allocation.
3. **Shared writes within a task** (decided 8 December 2026). `cell.val` may be written through any alias while other aliases to the same cell remain live, as with Rust's `Cell`. The writer still needs a `var` path to its own reference (a `var` binding, `var self` or a `var` parameter), but it does not need exclusive access to the cell. Two objects may therefore hold the same `Cell<i32>` and both increment it. For a value-type `T` this is sound because reading `val` copies the value out, and no reference into the cell can be formed or escape. Ordinary classes keep the exclusivity rules of SPEC Section 9.6.
4. **Class-type values** (decided 8 December 2026). The shared-write rule also applies when `T` is a class, as in `Cell<Animal>`. Writing `cell.val = Dog.new();` through any live alias replaces the held object, and the old object is destroyed exactly once. Reading a class-typed `val` follows the ordinary class borrow rules. Such a borrow must not outlive a replacement: COLI rejects a borrow of `cell.val` that is still used after a write to `val` through another alias.
5. **Task-local.** A `Cell<T>` belongs to one task. Sharing a cell between tasks for writing is rejected, and the diagnostic points to a separate standard-library type for synchronized writes from several tasks. That type's name and design are still open.

Replacing a class-typed value, where `Cat` and `Dog` derive from `Animal` and `read()` returns a `u32`:

```clust
use core.cell.Cell;

fn main(): i32 {
    let slot = Cell<Animal>.new(Cat.new(1));
    var owner = slot;
    let age = slot.val.read();   // the borrow ends here
    owner.val = Dog.new();       // destroys the Cat exactly once
    return age as i32;
}
```

Shared writes through two holders:

```clust
use core.cell.Cell;

class Player {
    score: Cell<i32>
    new(score: Cell<i32>) { self.score = score; }
    pub win(var self) { self.score.val += 1; }
}

fn main(): i32 {
    let team = Cell<i32>.new(0);
    var first = Player.new(team);
    var second = Player.new(team);
    first.win();
    second.win();
    return team.val;   // 2
}
```

## Revision

**8 December 2026.** An earlier revision of this record specified a short *cell class* form, `class T(A);`, with an implicit constructor and transparent reads of the wrapped value. That syntax is withdrawn. It is replaced by the ordinary generic class `Cell<T>` with an explicit `val` field, which also replaces the planned `Ref<T>` and `core.ref`. Every class again declares exactly one explicit `new`.

## Open questions

- **Synchronized shared state.** The name and design of the separate standard-library type for writes from several tasks. `Cell<T>` stays task-local.
