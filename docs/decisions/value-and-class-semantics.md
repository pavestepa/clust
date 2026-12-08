# Decision: value and class semantics

**Date:** 8 December 2026. **Status:** accepted; the compiler change is pending (see [native compiler checkpoints](../native-compiler-checkpoints.md#tracked-language-surface-changes)).

Normative sources: [SPEC.md](../../SPEC.md) Sections 9.3–9.6 and invariant 39, refined by the [language transition](../language-transition.md#owners-and-ffi). This record explains the decision and its consequences.

## Decision

1. **No views or dereference in application source.** Application code has no `ref` or `ref var` patterns, no prefix `*` dereference and no view rebinding. The current compiler still accepts these forms; they are scheduled for removal.
2. **Value types copy.** Integers, floating-point numbers, `bool`, `char`, and tuples, fixed arrays and plain-data enums whose components are all value types are copied on assignment and argument passing.
3. **Classes are reference-like.** Assigning or passing a class value never copies the object. COLI infers whether each use borrows the object or transfers ownership. A tuple, array or enum that contains a class value is not implicitly copied; its class parts follow the class rule.
4. **`var` parameters update the caller.** A `var x: T` parameter lets the callee change the caller's value, for value types too. For a class this means mutating the object; replacing the caller's object through the parameter remains rejected. A `var self` receiver mutates the object. The call site needs no marker.
5. **Shared mutable state lives in a class.** State that must outlive a single call, or be reachable from several places, is held by a class. For the common case the standard library will provide a generic container `Ref<T>` with a single field `value: T` (planned, not implemented). A class does not imply heap allocation: COLI may keep it on the stack, inline in its owner or in registers.

## Rationale

- **One rule.** As in C# and TypeScript, the type decides the behavior: values copy, objects are shared by reference. Users do not choose between a value, a view and a dereferenced view at each use.
- **No pointer-like constructs.** `ref`, `*view` and view rebinding were the remaining places where application code reasoned about addresses. Removing them completes the "no pointers in application source" rule.
- **Zero cost.** Because a class does not imply heap allocation, wrapping a value in a class (or in `Ref<T>`) costs nothing when COLI can prove the object stays local. The physical representation stays a compiler decision.

## Consequences

- Two simultaneous mutable aliases to elements of a value array are not expressible. Write `numbers[0] += numbers[1];` directly instead of binding views to both elements.
- To share a mutable value between places, put it in a class or a `Ref<T>`.
- Today a `var` parameter of value type does not propagate its changes to the caller. Point 4 is therefore a behavior change, and it is tracked with the removal of views.
- Examples that use `ref` patterns or `*view` must be rewritten: `views`, `borrowed_classes`, `borrowed_results`, `borrowed_storage`, `borrowed_storage_write`, `enum_refinement` and `storage_modes`. The target [views](../target-examples/views.cl) example already follows this decision.
- Compiler-internal views remain: COLI still represents borrows, base-class views and closure captures internally. The decision concerns only source syntax and observable semantics.

## Open questions

- **`Cell`.** The name is reserved for a future shared-state abstraction whose synchronization form the compiler selects from its usage. It will be designed separately; this record does not specify it.
- **Short class syntax.** A short form such as `class Number(i32)` is a separate syntax question and is undecided.
