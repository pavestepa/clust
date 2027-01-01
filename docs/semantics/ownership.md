# Ownership, Access, and Lifetimes

Normative sources, in order of precedence: [SPEC.md](../../SPEC.md), the [language transition](../language-transition.md); current plan and status: [native compiler checkpoints](../native-compiler-checkpoints.md). This document refines them for its topic.

## Target owner promotion and placement

The new `var owner;` statement requires initialized ownership and compatible live loans at the promotion point. At suspension, COLI also determines which captures may migrate and which storage must remain stable. See the [access rules](../language-transition.md#owners-and-ffi) and [placement criteria](../language-transition.md#placement-and-coli-scheduling-contract).

In the target planner, ownership and effect analysis establish which representations are legal. A cost model may rank those choices. Borrowing a slice across suspension retains its backing storage, so the planner must account for the full buffer and the foreign call’s retention contract. [Representation planning example](../language-transition.md#native-compiler-direction)

**Status:** partial COLI semantic model. This document defines obligations and an initial vocabulary, not a complete inference algorithm.

The architectural guarantees come from foundation Section 9 in [SPEC.md](../../SPEC.md). [Construction](construction.md) and [class polymorphism](inheritance.md) add requirements that COLI must preserve.

## Approved MVP Boundary

The [approved decisions](../mvp-decisions.md) select one inferred owner with safe aliases, conservative rejection of unprovable ownership, and no strong ownership cycles or independently shared owning graphs. Closures and weak references remain required: weak references do not own their targets, and closure capture must preserve the same ownership and access rules.

Mutable parameters permit object mutation without replacement of the caller's binding; for value types they update the caller's value (see below). Owners are destroyed at ownership-scope exit, with local resources cleaned up in reverse initialization order; replacement cleans up the old value, and partial construction unwinds successfully initialized values in reverse order. Last use may end a borrow without triggering owner destruction. Complete-object field/base order remains as defined in SPEC.md.

The rules below still need an inference algorithm and formal judgments; these accepted observable choices are no longer open product questions.

## Value and class semantics

Value types include integers, floating-point numbers, `bool`, `char` and tuples, fixed arrays and plain-data enums made of value types. Assignment copies their values. Ordinary classes and structs preserve identity on assignment. `[Copy]` requests independent assignment for an eligible aggregate. Explicit `.clone()` requests a separate value. See [assignment and cloning](behavior.md#independent-capabilities).

`var x: T` lets the callee update the caller's value. For a class it permits mutation of the object. Assigning a different object to a local name rebinds that name. A `var` argument must be a mutable place. Passing an immutable binding or a temporary such as `bump(4)` produces `E0317`. An initialized local owner may be promoted with `var x;` when its access permits it. A read-only parameter cannot be promoted or redeclared mutable under the same name.

COLI infers borrows, base-class views and captures internally. The CLI and language server reject explicit `ref` patterns. Raw addresses inside `unsafe*` carry the separate obligations in [SPEC §12.2](../../SPEC.md#122-system-operations-in-unsafe).

## 1. Values, Places, and Responsibility

A logical value is distinct from its current storage representation. A place identifies storage or an access path, such as an own field, an inherited field, or an element of a container.

For every owned resource, COLI must determine responsibility for destruction along every permitted execution path. Source variable names do not by themselves establish separate copies or owners.

For non-Copy types, ordinary use is reference-like. The compiler may realize that use as a Rust owned value or a borrow when the complete lifetime and ownership constraints permit it. It must not repair an invalid program by implicitly invoking arbitrary Clone, leaking the owner, or introducing unsafe aliasing.

The general rules for transferring destruction responsibility between aliases, fields, calls, and escaping results are still open. The phrase "last owner" is an obligation to identify a valid owner, not an algorithm based on the last textual variable use.

## 2. Access Capabilities

The following notation describes analysis state, not source-language types:

| Capability | Meaning |
| --- | --- |
| Ownership responsibility | The resource must eventually be released by this ownership path. It does not automatically grant mutation. |
| Read access | The holder may inspect valid initialized data. Compatible read accesses may coexist. |
| Unique mutable access | The holder may perform permitted mutations; conflicting accesses outside its valid reborrow chain must not coexist. |
| Initialization access | The constructor may initialize its own not-yet-complete object under the separate construction rules. |

Ordinary source `T` provides readable access. `var` requests mutable access under uniqueness requirements; on a method receiver or parameter it does not itself request ownership transfer.

The compiler must prove both permission and non-conflict. Proving that a read-only reference happens to be unique does not authorize converting it into mutable access by assignment or rebinding.

## 3. Core Operation Obligations

| Operation | Required proof |
| --- | --- |
| Read a place. | The value is live and initialized, the access is permitted, and it does not conflict with an exclusive access. |
| Initialize a field. | The constructor's initialization state permits the write and the value has an assignable type. |
| Mutate or replace an initialized value. | Mutable access is permitted and exclusive, and any replaced resource retains correct destruction behavior. |
| Pass a value to a call. | The callee's read, write, consume, retain, capture, and result-dependency effects are satisfied. |
| Transfer ownership responsibility. | The new ownership path is valid and all remaining uses and borrows remain safe under the selected representation. |
| Return or retain a borrow. | Its complete owner and required storage remain valid for every use of the borrow. |
| End ownership. | No valid use requires the resource to remain live; the complete concrete value is released according to its destruction contract. |

These are proof obligations. A complete Stage 1 model still needs inference judgments and rules for solving them across control flow and function boundaries.

## 4. Aliasing and Places

Read access may be shared. A unique mutable access excludes conflicting reads and writes to overlapping data, except for valid accesses performed through that capability and its reborrows.

The compiler must reason about places rather than only names. Two names may denote the same logical object; fields can overlap through a whole-object access even when their source names differ.

A concrete projection to a known field may be disjoint from another field when the compiler can prove it. A polymorphic method call through `var Animal` may access the complete `Cat` or `Dog`, so its footprint is not restricted to the base fields.

Under the [default application rules](behavior.md#default-application-behavior), a local name may observe an object after a separate update on the same task. A call such as `let seen = relay(item)` can preserve that identity across several forwarding calls. A later `finish(item)` completes its write before `seen.done` reads the result. Prove a single live owner and preserve its cleanup. Keep the write exclusive throughout the call. Reject a replacement that would invalidate `seen`, as well as read and write arguments that overlap within the same call.

A choice can have several possible origins. Each execution still has one selected object and one cleanup per owner. Check each potential collision independently. A skipped field store retains the original owner. When a later binding needs fresh storage, keep the old slot alive for its observers. Commit the new binding only on success. A suspended direct caller keeps those slots stable until its child finishes or unwinds. An outer name can also retain an object created inside a branch. Keep the initialized storage through the last proven use of the outer name, including loop exits, without widening the inner name's scope.

A spawned child needs a separate transfer proof. For a linked graph, follow the handle from publication to the matching wait on each normal path. Include the possible origins of each argument and its stored fields. At each new publication, compare the child's access with every still active child. Readers may overlap. Reject an overlap involving an exclusive access, including on one branch or through a different holder. Independent paths can include distinct fields of the same object. If a field holds a reference, include the possible targets before deciding that two paths are independent. Treat a whole-object operation as covering all its fields.

Check parent operations against the same live set. A join or cancellation ends only its own child's access after cleanup completes. Keep a shared owner alive until the last child using it has finished.

Handle publication and later suspensions are cancellation points. If the parent fails or is cancelled, cancel every live linked child and wait for their cleanup before unwinding the parent. Do not execute intervening user code on this path. An abandoned handle alone cannot establish this ordering.

The complete rules for reborrowing, field-sensitive access, indices, interprocedural aliasing, and conservative fallback diagnostics remain open.

## 5. Lifetime Relationships

A borrowed view must remain valid for its entire use. In the notation of the lifetime model, a necessary condition is:

```text
lifetime(borrowed view) <= lifetime(complete owner)
```

This is necessary but not sufficient: mutation, movement, replacement, destruction, or address changes must not invalidate the view either. The compiler must preserve any relevant Rust lifetime and Pin constraints.

An owning `Animal` value containing a `Cat` retains the complete `Cat`. A borrowed `Animal` view must not outlive that complete owner. A copied or erased base representation that forgets the derived owner is not a valid solution.

Stack escape does not automatically imply heap allocation. Returning an owned value may transfer it directly; retaining a borrow requires a representation and lifetime relationship that remain valid.

## 6. Control Flow and Effects

COLI must account for all permitted paths, including branches, loops, early exits, returned borrows, and values stored in fields or captured by closures.

The preliminary effect vocabulary is:

```text
Read(place)
Write(place)
Consume(value)
Retain(value)
Capture(value)
ReturnDependency(result, input)
```

These labels do not define an effect inference algorithm or a stable metadata format. Stage 1 must formalize their composition, substitution at calls, control-flow joins, and treatment of unavailable bodies.

A function's source signature alone must not be assumed to prove all of its ownership effects. Foreign calls and separate compilation require trustworthy contracts. If a required ordinary ownership or lifetime proof is unavailable, the compiler must report an unsupported or unsafe operation rather than silently clone or leak data. Foreign calls follow the external-contract rule in SPEC.md Section 12: their unverified foreign safety preconditions remain the caller's responsibility. This exception does not authorize bypassing Clust type, access, or lifetime checks.

## 7. Destruction and Basic Placement

Every initialized resource must have correct exactly-once cleanup on paths where destructors run. Complete derived values follow the foundation's derived-to-base destruction order; incomplete construction follows its distinct cleanup obligations.

COLI must select the simplest valid representation: a direct value, inline field, borrow, owning container, or shared owner where semantically justified. It must prefer safe and efficient stack or inline storage when available, without promising stack placement for every local variable.

Class polymorphism may require borrowed or owning dispatch representations. It does not justify using reference counting for every class, and it does not permit slicing a subclass to fit a base layout.

The exact placement decision procedure, shared ownership boundaries, weak-reference identity, partial cleanup order, and interactions with panic and cancellation remain to be formalized. More advanced analysis and optimization can be implemented in later stages after the core contracts are fixed.

## 8. Required Validation Cases

| Case | Expected result |
| --- | --- |
| Multiple compatible read accesses. | Accept while their complete owner remains valid. |
| Conflicting independent accesses during unique mutable access. | Reject the conflict. |
| Attempt to obtain mutation only by rebinding a read-only reference. | Reject missing mutable access permission. |
| Return a borrow of a value whose owner is destroyed on return. | Reject the invalid lifetime. |
| Store a `Cat` in an owning `Animal` result. | Preserve complete ownership, class dispatch, and derived destruction. |
| Use a consumed non-Copy value without a remaining valid ownership path. | Reject; do not insert Clone automatically. |
| Retain a polymorphic view after destroying its complete owner. | Reject the invalid lifetime. |
| Treat a mutable virtual call as accessing only base fields. | Reject any resulting unsafe aliasing proof. |
| Move a value with address-sensitive obligations. | Require a representation and operation valid under its Pin contract. |
| Erase a non-Send actual object behind a class contract and transfer it between threads. | Reject unless the full concrete transfer contract is valid. |
