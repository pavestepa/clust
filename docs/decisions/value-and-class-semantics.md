# Decision: value and class semantics

**Date:** 8 December 2026. **Status:** accepted; the compiler change is pending (see [native compiler checkpoints](../native-compiler-checkpoints.md#tracked-language-surface-changes)).

Normative sources: [SPEC.md](../../SPEC.md) Sections 9.3–9.6 and invariant 39, refined by the [language transition](../language-transition.md#owners-and-ffi). This record explains the decision and its consequences.

## Decision

1. **No views or dereference in application source.** Application code has no `ref` or `ref var` patterns, no prefix `*` dereference and no view rebinding. The current compiler still accepts these forms; they are scheduled for removal.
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
- Today a `var` parameter of value type does not propagate its changes to the caller. Point 4 is therefore a behavior change, and it is tracked with the removal of views.
- Examples that use `ref` patterns or `*view` must be rewritten: `views`, `borrowed_classes`, `borrowed_results`, `borrowed_storage`, `borrowed_storage_write`, `enum_refinement` and `storage_modes`. The target [views](../target-examples/views.cl) example already follows this decision.
- Compiler-internal views remain: COLI still represents borrows, base-class views and closure captures internally. The decision concerns only source syntax and observable semantics.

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
3. **Shared writes within a task** (decided 8 December 2026). When `T` is a value type, `cell.val` may be written through any alias while other aliases to the same cell remain live, as with Rust's `Cell`. The writer still needs a `var` path to its own reference (a `var` binding, `var self` or a `var` parameter), but it does not need exclusive access to the cell. Two objects may therefore hold the same `Cell<i32>` and both increment it. This is sound because reading `val` copies the value out, and no reference into the cell can be formed or escape. Ordinary classes keep the exclusivity rules of SPEC Section 9.6.
4. **Concurrency.** Writing one cell from several tasks requires an explicit synchronization boundary. Its design is open.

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

- **Cells of class type.** Whether the shared-write rule (point 3 of `Cell<T>`) extends to a `Cell<T>` whose `T` is a class. A write would replace the owned object and clean up the old object exactly once.
- **Concurrent cells.** The synchronization boundary for one cell written from several tasks.
