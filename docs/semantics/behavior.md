# Assignment, effects and shared state

## Default application behavior

Both the native compiler and the Rust fallback apply these rules in debug and release, with and without PURO. The [object example](../../examples/application_semantics/main.cl) and [task example](../../examples/linked_tasks/main.cl) use assertions and exit with code `0`. Run them from the repository root.

```sh
clust run examples/application_semantics/main.cl
clust run examples/linked_tasks/main.cl
```

| What you want | What to write | What happens |
| --- | --- | --- |
| Observe the same object | `let seen = project.current();` | After a completed update to the original task, `seen.done` sees the change. |
| Keep a snapshot | `let saved = items.clone();` | Later updates to ordinary elements in `items` leave the snapshot unchanged. |
| Copy on every assignment | Declare the type with `[Copy]` | Each binding is independent. A redundant `.clone()` produces `W0001`. |
| Update an array element | `items[i].finish();` | The method updates the stored element. The index is evaluated once. |
| Change which object a local names | `proposal = next;` | A field that already holds the previous object still refers to it. |
| Start work on related objects | `let work = spawn(review(project, item));` | The parent can read alongside a reader and work on independent data until `work.join()` or `work.cancel()`. |

COLI infers lifetimes and storage. Application code specifies which operations can change data. The [language specification](../../SPEC.md#94-semantics-of-t) defines the contract. See also [declarations](declarations.md). The [checkpoint record](../native-compiler-checkpoints.md#default-coli-application-semantics) lists current limits and measurements. Later sections also describe target features. Sections marked **Proposal** remain open.

## Assignment and authority

The concrete type's `Copy` contract determines the result of assignment. A type alias preserves that contract. Classes and structs follow the same rule.

| Operation | Copy | Without Copy |
| --- | --- | --- |
| Bind or assign another local | Independent logical copy | Same logical object, borrow or transfer inferred |
| Read parameter | Read-only value | Read-only access to the object |
| Writable parameter | Update caller's place | Mutate caller's object under exclusive access |
| Rebind a writable local | Replace local value | Redirect local alias without replacing the original object |

Two names can refer to the same object without a heap allocation. A name can keep an object alive between operations. It does not reserve uninterrupted access. A call that writes needs exclusive access for the duration of the call. For instance, `finish(task)` may precede a read through `seen`, while a call that takes both `task` for writing and `seen` for reading would conflict. COLI must preserve weak expiry and exactly one cleanup per owner.

A parameter without `var` stays read-only, including a scalar. To modify an independent copy, use a different local name. To modify the original, use a `var` parameter or `var self`. Read permission applies to ordinary fields as well. A new alias cannot grant write permission.

**Proposal — identity.** Omit a universal identity operator and address-based hashing. Equality requires an equality contract. Preserve logical identity wherever an alias, weak observer, destructor or trusted adapter can distinguish instances. A foreign address must remain stable only for its promised lifetime.

### Objects stored in fields

A field can keep a local object accessible through a factory and a getter. In the [runnable example](../../examples/application_semantics/main.cl), all three paths observe the completed update.

```clust
var task = Todo.new("Read");
let project = create_project(task);
let observed = select_task(project);
finish(task);
assert(observed.done && project.task.done);
```

The compiler selects the representation for each call. If construction takes the last use of an owner, the field can own it directly. When a later use needs the same object, a specialized entry can keep the owner in the caller and store a reference. A direct assignment into an existing owning field can instead keep the source name as a local alias of the installed object. The old field is cleaned up on replacement. None of these choices calls `.clone()`.

The same rule applies to a method that always installs its input and to a chain of direct calls forwarding that input. For example, with `fn replace(var self, item: Todo) { self.task = item; }` on `Project`, this code finishes the installed task.

```clust
var project = Project.new(Todo.new("Read"));
var item = Todo.new("Write");
project.replace(item);
let observed = select_task(project);
item.finish();
assert(same_identity(observed, item) && observed.done);
```

### Conditional storage and rebinding

A conditional setter can finish without installing the input. On that path the field retains its previous value and the local still owns the input. On the other path the local follows the installed object. The condition runs exactly once.

```clust
fn schedule(var project: Project, item: Todo, ready: bool, var changes: i32) {
    if ready {
        project.replace(item);
        changes += 1;
    }
}

fn check_schedule(ready: bool) {
    var project = Project.new(Todo.new("Draft"));
    var proposal = Todo.new("Publish");
    var changes = 0;
    schedule(project, proposal, ready, changes);
    assert((changes == 1) == ready);
    proposal.finish();
    assert(project.task.done == ready);
    if ready {
        var next = Todo.new("Follow up");
        proposal = next;
    }
    assert(proposal.done != ready && project.task.done == ready);
}
```

With `ready == true`, the project keeps the finished task and `proposal` now names the new task. Only the name `next` goes out of scope. With `ready == false`, the draft stays unfinished and `proposal` still names the finished task. Both the field write and the increment run exactly once on the selected path. A failed construction leaves the previous binding intact.

A choice such as `let selected = if ready { first } else { second };` retains the chosen object's identity. A call returning one of its arguments follows the same rule. Sequential updates to either candidate are legal. A call taking both `selected` and a writable candidate must be safe for every possible choice.

### Calls that suspend

```clust
fn later(item: Todo): async Todo {
    yield_now();
    return item;
}

fn complete(var task: Todo): async bool {
    let seen = later(task);
    yield_now();
    task.finish();
    return seen.done;
}
```

The suspended caller keeps the object alive. A direct call can return that object or a holder referring to it. A reference to a local destroyed when the callee returns cannot escape. A child task can use the same graph if its parent keeps the owners alive and waits before any conflicting access.

```clust
fn review(project: Project, item: Todo): async bool {
    yield_now();
    assert(same_identity(project.task, item));
    return item.done;
}

fn check_review(): async {
    var item = Todo.new("Review");
    let project = create_project(item);
    var draft = Todo.new("Write notes");
    let work = spawn(review(project, item));
    draft.finish();
    yield_now();
    assert(!project.task.done && draft.done);
    let finished = work.join();
    item.finish();
    assert(!finished && project.task.done);
}
```

The child sees the same task through two paths. The parent can finish the separate draft, suspend and read the review task before calling `work.join()`. Moving `item.finish()` before the wait would conflict with the child's read. If the child could change the task, even the parent's read of `project.task.done` would have to wait. Both `join()` and `cancel()` wait for the child's cleanup. Independent owned inputs retain their usual task semantics.

### Several children in one parent

A linked child uses an object that the parent keeps alive. The parent can start several children before waiting. In the [runnable example](../../examples/linked_tasks/main.cl), the parent finishes its own notes while both tasks are outstanding. It can read the first draft as soon as `first.join()` returns.

```clust
class Drafts {
    pub first: Todo
    pub second: Todo
    new(first: Todo, second: Todo) { self.first = first; self.second = second; }
}

fn finish_draft(var draft: Todo): async {
    yield_now();
    draft.finish();
}

fn finish_both(): async {
    var drafts = Drafts.new(Todo.new("Outline"), Todo.new("Summary"));
    var notes = Todo.new("Notes");
    let first = spawn(finish_draft(drafts.first));
    let second = spawn(finish_draft(drafts.second));

    notes.finish();
    first.join();
    assert(drafts.first.done);
    second.join();
    assert(drafts.second.done && notes.done);
}
```

Moving the read of `drafts.second.done` above `second.join();` produces `E0950`. The first wait only ends the first child's access. The same check applies when the parent starts another child.

| While a child is active | Parent or sibling access |
| --- | --- |
| It reads an object | Other reads are allowed. A write to the same object must wait for all readers. |
| It writes a field | Access to that field must wait. A different field is available if the two paths cannot reach the same data. |
| It may follow either of two references | An operation must be safe for both possible targets. |
| It passes a whole object to a helper with unknown field access | COLI protects the entire object. |

On every normal path, wait for each linked child with `join()` or `cancel()` before leaving its scope. If the parent fails or is cancelled, the runtime cancels and drains its live children before releasing their inputs. A child that takes independent ownership of its input follows the ordinary [task lifecycle](../native-continuations.md#current-limits).

The current implementation keeps linked tasks on the parent's scheduler. They can overlap waits without running on separate CPU cores. One linked call may take several read-only class inputs or one writable class input, plus scalars. A task may return plain data. These restrictions apply per call. There is no fixed limit on the number of active siblings.

A writable path through a field requires both permission on the holder and evidence of a writable source. Replacing the target while another path still needs it is invalid. The same applies to returning a holder that still depends on a local destroyed at function exit. Passing a writable object and a holder that refers to it in one call still conflicts.

## Automatic implementations

Use square brackets before class, struct, enum or fn declarations. Keep the bodyless struct wrapper syntax separate. Limit the initial attribute mechanism to checked interface derivation. No executable decorators or arbitrary code generation.

```clust
[Copy]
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

### Independent capabilities

| Declaration | Ordinary local binding | Explicit `.clone()` |
| --- | --- | --- |
| Ordinary class or struct | Same object | Independent value |
| `[Copy]` | Independent value | Independent value with warning `W0001` |
| Legacy `[Clone]` | Same object | Independent value |
| `[Clone, Copy]` | Independent value | Independent value with warning `W0001` |

When migrating older code, change `[Clone]` to `[Copy]` only where assignment should produce an independent value and the type qualifies. For a single intentional snapshot, call `.clone()` at that site. Replace `items.at_mut(i).finish()` with `items[i].finish()`. Follow the [snake_case naming convention](../language-transition.md#owners-and-ffi) for methods, fields and local variables.

Automatic copying checks every field and alternative and rejects observable destruction. Numeric values, booleans, characters and immutable text already have value semantics. Generic code can call `value.clone()` without a `Clone` bound. A `Copy` bound promises independence on assignment. The older `.copy()` API keeps its capability check.

A structural clone snapshots the receiver once, copies the active state and allocates an independent owner without replaying its constructor. Standard strings and vectors duplicate their contents through their own implementations. Cloning an observer preserves the observed identity. Never duplicate a unique join right or raw allocation by copying its bits.

A binding of `Array<T>` aliases the sequence. Use `items.clone()` for an independent sequence, including ordinary mutable models. An indexed call acts on the stored element. A separate local binding follows the element's assignment rule.

```clust
var items: Array<Todo> = [];
items.push(Todo.new("Read"));
var snapshot = items.clone();
items[0].finish();
assert(items[0].done);
assert(!snapshot[0].done);
```

### Equality and execution guarantees

Equality uses Eq. [Eq] derives field comparisons in declaration order with short circuit. Enum equality checks the variant first and compares only its active payload. Reject derivation without Eq for every participating component. Never substitute reference identity for equality.

Destruction is deterministic. Destroy local roots in reverse successful initialization order. Run user drop before fields in declaration order, arrays in index order and derived layers before the base. Track partial moves and unwind. A drop hook cannot suspend, including through indirect calls. Integer arithmetic checks overflow in every build unless a wrapping operation is explicitly requested. Preserve source-width checks after physical narrowing.

A base promising `Copy` requires each subtype to preserve the contract. Retain the complete runtime subtype and its state.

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

**Stable assignment across abstraction.** Preserve the concrete type's assignment behavior through generic and interface boundaries. A `Copy` bound guarantees independent assignment. An ordinary forwarded object still has one identity and one cleanup obligation. A completed write through a writable name is visible on the next read through any alias. Overlapping incompatible calls and owner replacement with outstanding aliases remain errors.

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

Compare reference, optimized and separately compiled execution. Require identical assignment behavior through direct, generic and erased calls. Test both a Copy and a reference-like subtype. Reject parameter promotion, escaping edit loans, indirect I/O inside edit, missing async and repeated consuming calls. Force each legal shared lowering. Test snapshot stability, overflow on the second field, cancellation and one-worker progress. Verify that async unit resumes, a never-returning call has no normal edge and scoped cancellation drains descendants.
