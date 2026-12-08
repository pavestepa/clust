# Decision: value and class semantics

**Date:** 8 December 2026. **Status:** accepted; the compiler change is pending (see [native compiler checkpoints](../native-compiler-checkpoints.md#tracked-language-surface-changes)).

Normative sources: [SPEC.md](../../SPEC.md) Sections 9.3–9.6 and invariant 39, refined by the [language transition](../language-transition.md#owners-and-ffi). This record explains the decision and its consequences.

## Decision

1. **No views or dereference in application source.** Application code has no `ref` or `ref var` patterns, no prefix `*` dereference and no view rebinding. The current compiler still accepts these forms; they are scheduled for removal.
2. **Value types copy.** Integers, floating-point numbers, `bool`, `char`, and tuples, fixed arrays and plain-data enums whose components are all value types are copied on assignment and argument passing.
3. **Classes are reference-like.** Assigning or passing a class value never copies the object. COLI infers whether each use borrows the object or transfers ownership. A tuple, array or enum that contains a class value is not implicitly copied; its class parts follow the class rule.
4. **`var` parameters update the caller.** A `var x: T` parameter lets the callee change the caller's value, for value types too. For a class this means mutating the object; replacing the caller's object through the parameter remains rejected. A `var self` receiver mutates the object. The call site needs no marker.
5. **Shared mutable state lives in a class.** State that must outlive a single call, or be reachable from several places, is held by a class. For the common case the standard library will provide the generic cell class `pub class Ref<T>(T);` (planned, not implemented; see [Cell classes](#cell-classes)). A class does not imply heap allocation: COLI may keep it on the stack, inline in its owner or in registers.

## Rationale

- **One rule.** As in C# and TypeScript, the type decides the behavior: values copy, objects are shared by reference. Users do not choose between a value, a view and a dereferenced view at each use.
- **No pointer-like constructs.** `ref`, `*view` and view rebinding were the remaining places where application code reasoned about addresses. Removing them completes the "no pointers in application source" rule.
- **Zero cost.** Because a class does not imply heap allocation, wrapping a value in a class (or in a cell class such as `Ref<T>`) costs nothing when COLI can prove the object stays local. The physical representation stays a compiler decision.

## Consequences

- Two simultaneous mutable aliases to elements of a value array are not expressible. Write `numbers[0] += numbers[1];` directly instead of binding views to both elements.
- To share a mutable value between places, put it in a class, a cell class or a `Ref<T>`.
- Today a `var` parameter of value type does not propagate its changes to the caller. Point 4 is therefore a behavior change, and it is tracked with the removal of views.
- Examples that use `ref` patterns or `*view` must be rewritten: `views`, `borrowed_classes`, `borrowed_results`, `borrowed_storage`, `borrowed_storage_write`, `enum_refinement` and `storage_modes`. The target [views](../target-examples/views.cl) example already follows this decision.
- Compiler-internal views remain: COLI still represents borrows, base-class views and closure captures internally. The decision concerns only source syntax and observable semantics.

## Cell classes

**Status:** accepted 8 December 2026, not implemented.

A *cell class*, or *cell*, is the short class form `class T(A);`. It wraps exactly one value of type `A`, and using the cell yields that value with all of its methods and operators.

1. **Declaration.** `class Counter(i32);` declares a cell. A body may add methods: `class Counter(i32) { pub reset(var self) { self = 0; } }`. Cells may be generic, as in `class Ref<T>(T);`, and visibility follows the class rules (`pub class Counter(i32);`).
2. **Construction.** A cell has an implicit, always-public constructor `Counter.new(value: i32)`. This is the one exception to the rule that every class declares exactly one explicit `new`. A cell cannot declare its own `new` or additional fields.
3. **Class semantics.** A cell is a class. Passing or assigning a cell shares the same cell and never copies the inner value. COLI still chooses its placement; a cell does not imply heap allocation.
4. **Transparent reads.** Wherever a value of type `A` is expected, or when an operator or method of `A` is applied, the cell yields its current inner value: `let c = Counter.new(1); let n: i32 = c + 1; c.abs();`.
5. **Writes.** Assigning a value of type `A` to a cell place writes the inner value: `c = 5; c += 1;`. The write uses a mutable path to the cell, as any mutation does: a `var` binding, `var self` or a `var` parameter. Assigning a value of the cell type to a `var` binding rebinds that binding, as for any class. Inside the cell's own methods, `self` denotes the inner value for reads, and `self = x` writes it.
6. **Type identity.** `Counter` is a distinct nominal type. It is not implicitly convertible from `A`; construct it with `new`. It converts to `A` only by reading.
7. **Standard library.** The planned `core.ref` module defines `pub class Ref<T>(T);`.
8. **Shared writes within a task** (decided 8 December 2026). A cell whose inner type is a value type may be written through any alias while other aliases to the same cell remain live, as with Rust's `Cell`. The write still needs a mutable path to its alias, but it does not need exclusive access to the cell. Two objects may therefore hold the same `Counter` and both increment it. This is sound because a read copies the inner value out, and no reference into the cell can be formed or escape. The exception covers only value-type cells within one task. Ordinary classes keep the exclusivity rules of SPEC Section 9.6, and cells of class type remain an open question.
9. **Concurrency.** Sharing a cell between tasks for concurrent writes requires an explicit synchronization boundary. Its design is open.

```clust
class Counter(i32) {
    pub reset(var self) { self = 0; }
}

fn bump(var counter: Counter) { counter += 1; }

fn main(): i32 {
    var counter = Counter.new(1);
    bump(counter);                  // the callee updates this cell
    let total: i32 = counter + 10;  // reads the inner i32
    return total;                   // 12
}
```

Shared writes through two holders:

```clust
class Counter(i32);

class Player {
    score: Counter
    new(score: Counter) { self.score = score; }
    pub win(var self) { self.score += 1; }
}

fn main(): i32 {
    let team = Counter.new(0);
    var first = Player.new(team);
    var second = Player.new(team);
    first.win();
    second.win();
    return team;   // 2
}
```

## Open questions

- **Base-type spelling.** The original proposal wrote `class I32: i32 (i32);`. It is undecided whether `: A` is an intended spelling (for example, to state the type the cell reads as) or a typo; `: Base` currently denotes inheritance. The canonical form is `class T(A);`.
- **Method-name conflicts.** Whether a cell method with the same name as a method of `A` is an error or takes precedence. Recommendation: an error.
- **Cells of class type.** Whether `class Slot(Animal);` is allowed, and whether the shared-write rule could extend to it. Recommendation: allow it; a write replaces the owned object, and the old object is cleaned up exactly once.
- **Concurrent cells.** The synchronization boundary for cells shared between tasks.
