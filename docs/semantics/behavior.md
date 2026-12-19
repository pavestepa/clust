# Assignment, effects and shared state

Target revision, 14 December 2026. Sections marked **Proposal** are recommendations awaiting adoption. Examples describe the target grammar. See [declarations](declarations.md) and [coverage](../native-compiler-checkpoints.md).

## Assignment and authority

Clone determines the logical result of ordinary assignment. An alias declaration cannot change the decision. Class and struct follow exactly the same rule.

| Operation | Clone | Without Clone |
| --- | --- | --- |
| Bind or assign another local | Independent logical copy | Same logical object, borrow or transfer inferred |
| Read parameter | Read-only value | Read-only access to the object |
| Writable parameter | Update caller's place | Mutate caller's object under exclusive access |
| Rebind a writable local | Replace local value | Redirect local alias without replacing the original object |

A reference does not require heap allocation. Preserve legal mutations through aliases, outstanding loans, lifetime, weak expiry and exactly-once cleanup. A transfer ends the old owner's rights. Never use a borrow after its owner expires. Reject ambiguous ownership and overlapping exclusive access. An optimizer may reuse storage at last use only if all observations agree.

For a whole local object with one proven origin, COLI can distinguish an idle binding from an active access. For example, after `let reader = relay(counter);` a synchronous call `twice(counter);` may finish before `reader.value` is read. If `relay` returns the input and `twice` doubles 4, the read yields 8. Passing both names to the same call for overlapping read and write access remains illegal. The [current proof](../todo/coli-local-aliases.md) covers direct scalar fields and whole-object reborrows. It leaves interior storage, escaping captures and suspension under the existing rules.

A non-var parameter stays read-only even for scalars. Reject both in-place promotion and same-name mutable redeclaration of that parameter. A differently named independent copy may be mutable. A new alias cannot elevate read permission. Keep promotion of eligible local owners. Keep var self and writable parameters. Read permission applies transitively to ordinary fields. A shared handle carries its own edit capability.

**Proposal — identity.** Omit a universal identity operator and address-based hashing. Equality requires an equality contract. Preserve logical identity wherever an alias, weak observer, destructor or trusted adapter can distinguish instances. A foreign address must remain stable only for its promised lifetime.

## Automatic implementations

Use square brackets before class, struct, enum or fn declarations. Keep the bodyless struct wrapper syntax separate. Limit the initial attribute mechanism to checked interface derivation. No executable decorators or arbitrary code generation.

```clust
[Clone]
struct Point {
    pub x: i32
    pub y: i32
    new(x: i32, y: i32) { self.x = x; self.y = y; }
}

var a = Point.new(1, 2);
var b = a;
b.x = 9;
assert(a.x == 1);
```

**Clone contract.** User implementations must be pure, deterministic, guaranteed to terminate and free of observable effects, including faults and effects during cleanup. Verify callees transitively. Reject unverifiable implementations. A copy must preserve the logical value and isolate subsequent mutation. Purity alone does not establish that a function returning a constant is a valid copy.

### Independent capabilities

| Declared capability | Ordinary assignment | Explicit copy operation |
| --- | --- | --- |
| Neither | Alias or transfer | Unavailable |
| [Copy] | Alias or transfer | Available |
| [Clone] | Independent value | No Copy guarantee |
| Both | Independent value | Available |

Only Clone enables automatic copying. Only Copy satisfies a Copy bound. The two contracts are independent even if COLI shares their implementation. Explicit copying must preserve the logical value and isolate subsequent mutation. Built-in numeric types, bool, char and immutable `string` support both. Text literals have type `string`. Physical buffer sharing is legal while logical independence holds.

**Immutable text.** `string` stores valid UTF-8. `len()` counts bytes. `s[i]`, `at(i)` and `byte_at(i)` return a checked `u8`. `slice(start, end)` uses a half-open byte range and requires both offsets to be character boundaries. A reversed range, a split character or an out-of-bounds offset causes a bounds fault. Empty slices at valid boundaries are allowed. Equality, `starts_with` and `ends_with` compare exact bytes without normalization. `copy()` may share immutable storage. `is_empty()` tests for zero bytes.

**Array assignment.** `Array<T>` is always reference-like and never implements Clone. Assignment preserves the same sequence subject to access and lifetime rules. `items.copy()` requires a statically established `T: Copy`. A Clone-only element is insufficient. Neither current contents nor an empty array waive this check. Copy each element under its Copy contract in index order. COLI may avoid physical duplication if writes remain isolated. No dedicated Cell type or exception to exclusive access exists.

```clust
[Copy]
struct Row {
    pub id: u64
    new(id: u64) { self.id = id; }
}

var rows = [Row.new(1)];
var alias = rows;
alias[0].id = 2;
var snapshot = rows.copy();
snapshot[0].id = 3;
assert(rows[0].id == 2);
```

**Proposal — nested arrays.** Provide conditional Copy for Array<T> when T implements Copy. This allows an explicit recursive copy of nested arrays while assignment always aliases. Deriving Clone for a record containing an Array remains unavailable.

### Equality and execution guarantees

Equality uses Eq. [Eq] derives field comparisons in declaration order with short circuit. Enum equality checks the variant first and compares only its active payload. Reject derivation without Eq for every participating component. Never substitute reference identity for equality.

Destruction is deterministic. Destroy local roots in reverse successful initialization order. Run user drop before fields in declaration order, arrays in index order and derived layers before the base. Track partial moves and unwind. A drop hook cannot suspend, including through indirect calls. Integer arithmetic checks overflow in every build unless a wrapping operation is explicitly requested. Preserve source-width checks after physical narrowing.

**Proposal — derivation.** Derive recursively for all fields, base state and enum alternatives. Reject unsupported fields, observable destruction and duplicated resource ownership. Scalars and immutable string qualify. Tuples and standard Option and Result qualify conditionally. User aggregates opt in. A shared handle always aliases the same cell. Reject automatic independent cloning of aggregates containing such handles. Named functions already have copyable function values. Accept [Clone] on fn as a checked assertion about that value, never about its result. Reject unsupported derivations. Changing Clone conformance changes assignment semantics and requires rechecking clients.

For an extensible Clone base require every subtype to preserve the contract and copy the full runtime subtype. Never slice derived state. A read-only parameter can use a physical loan when its logical copy remains indistinguishable.

## Interfaces and generics

Write an interface directly in parameters, fields, results and Array elements. A field accepts any conforming implementation, including a constrained generic argument or an already erased interface argument. Preserve relationships expressed by repeated named type parameters. No dyn marker or dispatch hint is required.

```clust
interface Named {
    fn name(self): string;
}

class Entry {
    item: Named
    new(item: Named) { self.item = item; }
    pub fn title(self): string { return self.item.name(); }
}

fn wrap<T: Named>(value: T): Entry {
    return Entry.new(value);
}
```

**Stable assignment across abstraction.** Carry the concrete type's Clone capability through generic and interface boundaries. At ordinary assignment, copy a cloneable payload and alias a noncloneable payload, exactly as with the direct concrete type. When unknown, dispatch through a verified copy-or-alias operation. The checker must assume possible aliasing unless Clone is guaranteed. Require a Clone bound to promise independent writable copies. A borrowed noncloneable argument stored in Entry must outlive the entry or transfer legally. Reject escaping invalid loans.

For example, an Animal interface can hold a Clone Cat or a Copy-only Dog. Assignment through Animal copies the complete Cat and aliases the Dog. A concrete base without Clone can also have a Clone subtype. A base promising Clone cannot accept a subtype that drops that guarantee. Upcasting alone never triggers an extra copy. At an open boundary carry the concrete assignment operation with the dispatch metadata. Its result must preserve the concrete type, ownership and cleanup obligations. An unknown alias cannot escape a borrowed parameter. If an operation requires independence on every path, require Clone or reject it. Optimizer specialization cannot change source acceptance.

Propagate concrete alternatives through constructors, fields, aliases, calls and branch joins. Prefer direct calls for one target, guarded branches for small known sets and runtime dispatch for open sets. Heterogeneous arrays may use tags, columns, specialized loops or a table. Retain logical element order, replacement, subtype state and cleanup. Bound specialization by code size and compile time. Never use a profile as proof of a unique target.

## Closures and effects

Omit var from lambda literals and callable types. Infer read, exclusive mutation and consumption from the body. Permit contextual single-argument shorthand such as s => s.errors. A writable capture requires a writable source binding. A let binding protects the callable binding from reassignment while inferred invocation rights govern captured state. Keep exclusive access across suspension. Reject concurrent use of an exclusive capture and repeated use of a consumed capture.

**Proposal — higher-order calls.** Export invocation count, escape, capture access and concurrency summaries. A callback that can run twice cannot consume a capture. Unknown callback use requires a conservative contract. Invalidate dependent modules on summary changes.

Infer reads, writes, faults, divergence, cleanup, I/O, synchronization, external retention and task effects, including indirect calls. Require explicit async on every suspending declaration, lambda and callable contract. Missing async is an error even when optimization removes all physical suspension. A synchronous implementation may fulfill an async contract. Calls through that contract still require async context. Constructors, drop, read and edit callbacks are synchronous.

## Direct async calls

Calls start immediately in the current task. A suspension parks the continuation until completion. Ignoring the result does not detach work. Only spawn defers the target call into a child. Preserve structured cancellation and draining.

**No normal return.**

| Signature | Continuation |
| --- | --- |
| fn flush(): async | Resumes with unit on normal completion |
| fn fetch(): async string | Resumes with a string on success, possibly waits forever |
| fn serve(): async ! | No normal return, may suspend, fault or be cancelled |

Use ! only when normal return is impossible. Reject reachable fallthrough and normal returns. Check calls to serve even when subsequent statements are unreachable. A spawned serve yields Task<!>. Joining it cannot succeed normally. Its cancellation operation can complete after cleanup. For a service that can shut down successfully use async unit or Result. A timeout requests cancellation and drains resources. Cooperative cancellation cannot guarantee termination of a nonyielding loop.

## shared T

```clust
fn record(failed: bool): u64 {
    let stats = shared { requests: 0u64, errors: 0u64 };
    stats.edit(s => {
        s.requests += 1;
        if failed { s.errors += 1; }
    });
    return stats.read(s => s.errors);
}
```

Pass a handle to an asynchronous function using a shared parameter. Field order, nesting and scalar types must match the initializer at every level. Each read observes one snapshot.

```clust
fn update(count: shared i32, stats: shared {requests: u64, errors: u64}): async i32 {
    count.edit(n => { n += 1; });
    stats.edit(s => { s.requests += 1; s.errors += 1; });
    return 0;
}

fn main(): async i32 {
    let count = shared 0;
    let stats = shared {requests: 0u64, errors: 0u64};
    let a = spawn(update(count, stats));
    let b = spawn(update(count, stats));
    a.join();
    b.join();
    assert(stats.read(s => s.requests == s.errors));
    return count.read(n => n);
}
```

A shared initializer creates one cell. The anonymous field list is local to this initializer. Named payloads remain a proposal. Nested anonymous records can use the same leaf name on different paths, such as `s.a.n` and `s.b.n`. Direct helper calls are checked transitively before lowering. Recursive or effectful helpers are rejected. All handle copies and task captures designate the same cell. Expose only read and edit. The parameter receives scoped read or exclusive access respectively. No mutable reference may escape through a result, capture, field, task or foreign call.

Each successful operation appears at one instant between invocation and response. Respect nonoverlapping calls and task order. A reader sees an entire version. Separate reads can see different versions. Use one read for correlated fields. Two independent atomic writes are invalid if an intermediate state can be observed.

**Proposal — initial restrictions.** Both operations are synchronous. Contention may block briefly but must never require another suspended task to resume while holding exclusion. Require finite callbacks with no suspension, I/O, spawn, external mutation, nondeterminism, observable cleanup or access to any shared cell, including the same one. Allow read-only stable captures. Verify transitively. Admit only isolated payloads without externally writable aliases. A read returns an independent result or an immutable snapshot that survives future edits. Reject a result that cannot be isolated. An edit returns unit.

On checked failure leave state unchanged, release exclusion and propagate the fault. Unpublished candidates may be discarded. For in-place mutation prove no failure after the first write, precheck failures in source order or keep an undo log. A mutex alone does not provide rollback. Cancellation may win before entry or be observed after the operation. Never cancel halfway through publication. Retry only after proving discarded attempts unobservable, including stale faults.

| Verified condition | Initial lowering before LLVM |
| --- | --- |
| Confined to one task | Plain storage, possibly registers |
| Frozen after publication | Direct immutable reads with publication ordering |
| Entire observable transition fits one supported atomic word | Atomic load or checked compare-and-exchange. Use fetch_add only if overflow is impossible or wrapping is specified. |
| Other cases | One mutex per cell covering the full operation, with failure handling as needed |

Do not pack two full u64 ranges into 64 bits. Preserve ordering, ranges and snapshot lifetime. Actor or channel lowering remains a later option only when it preserves synchronous progress and commit acknowledgement.

## Proposal — remaining defaults

| Topic | Reference behavior and optimization boundary |
| --- | --- |
| Errors | Keep Result and Option plus exhaustive match. Defer propagation sugar and recovery syntax. Preserve first fault and cleanup. Model early exits explicitly so COLI can remove unused result storage. |
| Collections | Ordered eager map and filter, short-circuit any and all, stable sorting, insertion-ordered maps. Fuse only when callback effects, faults and element destruction permit it. |
| Reflection | Expose logical schema only by opt-in. No address, physical size, offsets or storage inspection in application code. |
| Compile time | Evaluate proven deterministic terminating computations under a fixed budget. Fall back to runtime for optional folding. Diagnose failure in required constants. |
| FFI | Preserve typed adapter ownership, retention, layout and release obligations. Materialize ABI data at the boundary. |
| Scheduling | Compare direct calls, stackless frames and private stacks under identical cancellation, affinity and lifetime rules. Never move a pinned loan. |

## Conformance cases

Compare reference, optimized and separately compiled execution. Require identical assignment behavior through direct, generic and erased calls. Test both a cloneable and a noncloneable subtype. Reject parameter promotion, escaping edit loans, indirect I/O inside edit, missing async and repeated consuming calls. Force each legal shared lowering. Test snapshot stability, overflow on the second field, cancellation and one-worker progress. Verify that async unit resumes, a never-returning call has no normal edge and scoped cancellation drains descendants.
