# Language transition and delivery plan

This amendment defines the target language. It takes precedence over conflicting Foundation 1.0 provisions, including the Rust compatibility hierarchy and the Tokio concurrency model. Existing compiler behavior is recorded in [implementation status](implementation-status.md). The compiler may continue to be written in Rust. The current Rust emitter is a bootstrap backend. The production target is direct native compilation without generating Rust or invoking rustc to compile application code. Applications depend on Clust semantics and an explicit foreign ABI.

## Aggregate and literal revision

The [declaration rules](semantics/declarations.md) supersede earlier conflicting rules for type aliases, class and struct declarations, method prefixes and array literals. Only struct supports the bodyless wrapper form. Construction and payload access remain open.

The [behavior revision](semantics/behavior.md) supersedes earlier conflicting assignment, parameter promotion, callable, async and shared-state rules. Sections marked as proposals remain open.

## Native compiler direction

Clust uses **PURO (Pure Utility-Reshaping Optimization)** by default for native compilation. A program describes values, control flow and effects. The compiler derives a physical plan for producing what consumers need while preserving everything the program must observe. No new source annotations are required.

A consumer may need only a field, a predicate, a stream of bytes or a complete owned value. Demand can shrink while obligations remain. Reading only a user ID may remove storage for the name, but malformed input must still fail at the specified point. A transformation must preserve termination behavior, checked faults, effect order, cleanup, identity, synchronization, cancellation and foreign contracts. Unknown calls require conservative assumptions.

For example, a database encoder might consume a trimmed title immediately. An internal view can avoid a copy. If the driver retains the title across suspension, copying 20 bytes could release a 1 MiB request buffer earlier. COLI must prove the lifetime of the chosen storage and that copying preserves value semantics. Unknown foreign retention cannot justify early release.

The application target remains `string` and `Array<T>`. A logical collection can become fixed storage, a growing buffer, a sequence of scalar operations or no intermediate storage at all. The [planner design](architecture.md#puro-planner-design) separates legality from cost. A deterministic planner comes first. Learned ranking is an optional experiment.

LLVM is the selected production backend. Clust lowers the verified plan to LLVM IR, runs LLVM optimization passes and uses LLVM target code generation to emit native objects. The current implementation emits textual IR and invokes an external Clang (`CLUST_CLANG`); embedding LLVM as a library is a later goal. COLI owns decisions that depend on Clust semantics, including buffer retention across suspension. LLVM handles optimizations on the resulting operations, including inlining, scalar replacement and loop vectorization where legal.

## Application performance experiment

Start with strings, arrays, one driver behind a C ABI and one async HTTP → JSON → PostgreSQL → JSON route. Run equivalent Clust and hand-optimized Rust handlers with the same validation, responses, database, query, workload, concurrency and hardware. Measure clean release builds and incremental rebuilds after changing one handler. Record allocations per request, retained bytes with a delayed database response, throughput and p99 latency.

Within Clust, hold the LLVM version, target CPU, optimization pipeline and runtime fixed. Compare the default PURO plan, the same compiler with planning disabled and any learned ranking with identical safety checks. Repeat after extracting parsing and formatting into helpers. Report whether gains survive refactoring and whether each variant meets the [+50% build limit](native-compiler-checkpoints.md#build-time-and-code-size-budget). The route is a final experiment. Begin with isolated producers and consumers that already lower to LLVM.

## Function and callable contracts

| Declaration or type | Meaning |
| --- | --- |
| `fn size(value: T): usize` | Synchronous named function |
| `fn fetch(key: Key): async Value` | May suspend, returns a Value to its caller |
| `fn main(): async` | May suspend, returns unit |
| `(Key) => async Value` | Callable with inferred capture access |

Use the same result position on free functions, methods, interface members and implementations. Use `: ()` for an explicit synchronous unit result. Construction and destruction retain their special forms. Lambda expressions use `(arg: T) => T { ... }` with inferred capture access and mandatory async for suspension. Override and callable assignment checks must preserve caller promises. A synchronous callable can satisfy a may-suspend contract.

Calls execute in source order. An async call returns its logical result directly. There is no await operator and no implicit spawn. The checker propagates suspension through recursive call groups, specializations, interface dispatch and callable types. An omitted async declares a synchronous implementation. Diagnose suspension at its call site. An explicitly synchronous interface or externally published synchronous contract cannot acquire a suspending implementation silently. Export inferred effects in module metadata and check dependent callers on change.

```clust
use core.time.{yield_now};

fn tick(value: i32): async i32 {
    yield_now();
    return value + 1;
}
fn main(): async {
    let value = tick(4);
    var value;
    let next: (i32) => async i32 = (step: i32) => async i32 {
        yield_now();
        value += step;
        return value;
    };
    assert(next(2) == 7);
}
```

A structured spawn operation must receive deferred work. In target examples, `spawn(produce(...))` is a language-recognized task submission: it evaluates and checks captures in the parent, then starts the call in the child. Ordinary function argument evaluation would run the producer in the parent and can deadlock a bounded channel. Require a regression with a full channel, concurrent consumer, child failure and scope exit.

Task scopes form a tree. A completing task cancels remaining descendants and waits for their terminal cleanup before publishing its result. `join()` consumes the handle and observes that drained completion; `cancel()` consumes the handle, requests subtree cancellation and waits. An abandoned handle requests cancellation, and the root drains pending cleanup. Per-request I/O cancellation follows the same scope tree, preserving unrelated requests and all kernel-visible resources until terminal completion. A completed write is not rolled back.

## Owners and FFI

Both compilers apply the following [object and task rules](semantics/behavior.md#assignment-and-authority) by default. They apply with or without PURO. See the [adoption record and remaining limits](native-compiler-checkpoints.md#default-coli-application-semantics).

`var value;` upgrades the existing read binding in place. Require a live, initialized owner on every incoming path. Reject a borrowed parameter, moved value or overlapping live exclusive loan. No read-only parameter may be promoted. A live shared loan must retain its read guarantee: end it at its proven last use or reject the conflicting write. A capture, child task or pending I/O request can extend a loan. Report the owner, the conflicting use and the point at which access becomes available. Promotion neither clones nor moves the value.

Application code uses ordinary local names. Sequential updates to a single live object remain visible through fields and aliases returned by forwarding calls. Passing an object for mutation together with a holder that refers to it conflicts in either argument order. A `var x: T` parameter updates the caller's place. COLI proves that the object survives each access and rejects conflicting arguments, invalidation and writes through read-only names. Application code needs no view syntax.

After a conditional field assignment, both the selected and unselected local names remain available when their objects are still live. The selected name observes updates through the field. Rebinding it to a new object leaves the field unchanged. For a result selected from multiple inputs, check each possible overlap at the operation that may conflict. A direct async call can carry a class object through suspension and return it through a chain of calls in the same task. The caller must keep the original object live. An assignment in an inner block may change a mutable outer binding. The object can outlive the inner name. A skipped branch or zero loop iterations preserve the original binding. A conditional setter must keep the original order of observable work, including any calls around the field write.

For a linked class graph passed to `spawn`, the parent keeps the owners in its pinned frame until the corresponding `join()` or `cancel()` completes. It may compute, update independent objects, make direct calls and suspend before that wait. Several children may be active at once. The parent and its children may share reads, or update independent objects and provably separate fields of one object. Access through a second name or a stored field counts as access to the underlying object. Each normal path must call `join()` or `cancel()` on every linked child before scope exit and before any access that conflicts with that child. A wait on one handle leaves the other children active. If the parent fails or is cancelled after publication, cancel and wait for all live linked children before releasing their inputs. Skip the remaining parent work on that path.

Only `[Copy]` opts a user aggregate into automatic independent assignment. Use `.clone()` for an explicit independent value, including a deep copy of a growable array. The legacy `[Clone]` marker has no assignment effect. Replace previous automatic uses with `[Copy]`. A redundant `.clone()` on a marked type produces `W0001`. Call mutating methods directly on a writable index, for example `items[i].finish()`.

The default style uses `snake_case` for modules, functions, methods, parameters, locals and fields. Keep types and variants in `UpperCamelCase`. External protocol keys follow their owning protocol. Existing applications should migrate calls such as `yieldNow()` to `yield_now()`, `sleepMillis(n)` to `sleep_millis(n)` and `bytes.appendRange(...)` to `bytes.append_range(...)`. The style is a convention, not a syntax restriction.

[SPEC §12.2](../SPEC.md#122-system-operations-in-unsafe) defines the system subset. The native compiler permits opaque `*T` and `var *T` values in signatures and storage. Raw address formation, access, offsets, comparisons, pointer casts and foreign calls require `unsafe* { ... }`. Prefix `*` dereferences a raw pointer only. Keep the public interface safe by validating inputs and retaining owners through the last access. A synchronous free function can declare caller obligations with `unsafe fn`. Its body still needs explicit blocks, and taking its address preserves the unsafe callable type. The caller of a foreign function upholds its contract. A nullable [C callback](ffi.md#c-callbacks) uses an explicit `extern "C" (T) => R` type and requires the platform calling convention. A Clust closure cannot supply this entry. [Borrowed registrations](ffi.md#borrowed-callback-lifetime) require an explicit completion boundary. For concurrent access to integer words, [atomic operations](../SPEC.md#atomic-memory-operations) require a lexical unsafe block and literal memory orders. Prefer a bounded buffer when the C API borrows a byte span.

```clust
#[link("device")]
extern "C" fn device_probe(): i32;

fn probe(): i32 {
    unsafe* {
        let status = device_probe();
        if status >= 0 { return status; }
    }
    return -1;
}
```

Start with the platform C ABI, fixed-width scalars, explicit layout records, opaque handles and pointer/length buffers on the C side of trusted adapters. Require signatures to document nullable arguments, ownership transfer, buffer validity, callback lifetime/thread and the matching release function. Keep unwinding inside its originating language and translate failures to status/results. Keep generic classes, closures and Clust task frames internal. A Rust library can export this same ABI. During bootstrap, restrict existing Rust adapters to compiler-selected bundled std sources; a package name, path alias or re-export must not grant this privilege.

## Implementation sequence (historical)

The delivery plan and current status are maintained in a single document: [native compiler checkpoints](native-compiler-checkpoints.md). The phase tables below record the original sequence and are kept for history; they are not updated.

| Phase | Work and dependencies | Demonstration required to close the phase |
| --- | --- | --- |
| 1. Freeze application Rust integration | Inventory mixed-source discovery, Cargo manifests, macros, explicit imports, generated adapters and std intrinsics. Classify each dependency by consumer. Disable direct application imports at check, build, run and editor entry points. Keep only std bootstrap allowances. | An application import, local Rust module and transitive Rust re-export each receive a migration diagnostic. Bundled std still builds. Keep historical tests isolated from default application resolution. |
| 2. Syntax and effects | Update lexer, parser, AST, type printer, formatter and LSP together. Carry callable receiver mutability and async through checking, MIR, continuation lowering and module summaries. Migrate Tokio examples to ordinary calls. | Parse/format round trips for all signature forms; nested, recursive, indirect and virtual calls suspend correctly; synchronous contracts reject effect mismatches. Compile target examples through the regular CLI. |
| 3. Access and FFI | Add owner promotion and last-use loan analysis, raw pointer types, unsafe scopes and C import/export lowering. Specify target layout and link declarations. Give std safe wrappers over audited boundaries. | Pass round trips with a small C library in both directions. Reject out-of-scope dereferences, writes through read pointers, invalid promotions and escaping callback loans. Verify layout and exactly-once release on failure. |
| 4. Placement | Extend COLI with escape, alias, identity, lifetime, size, suspension and cross-worker summaries. Enumerate legal placements before costing them. | Force every placement in validation builds; compare values, identity and destruction order with reference execution, including early returns, panic and cancellation. |
| 5. Task scheduling and I/O | Consume phase 2 effects and phase 4 mobility facts. Add structured task lifetime, work stealing, cancellation and platform driver selection. | Exercise stealing under contention, pinned loans, partial I/O, cancellation/completion races, descriptor reuse and shutdown on native hosts. |
| 6. Standard library | Implement portable APIs, safe wrappers and conformance projects against phases 2–5. Inventory remaining Rust implementations by module. | Run the same application corpus across supported platforms and drivers; publish coverage, portability limits and performance results. |
| 7. Remove bootstrap integrations | After std passes phase 6, port each Rust-backed std algorithm, container, async primitive and adapter to Clust. Keep necessary OS/library calls behind explicit FFI. Remove mixed application mode, importer and bridge dependencies once their last consumers migrate. | Clean build and run of std and the application corpus with Rust source interoperability disabled. Audit the dependency graph for residual adapters and require a documented ABI for every external symbol. |

## Delivery status (historical)

| Phase | Current implementation | Remaining gate |
| --- | --- | --- |
| 1 | Application entry points reject Rust integration; historical importer and dependencies are excluded from default builds. Bootstrap consumers are inventoried. | Continue regression and dependency audits as new std modules are added. |
| 2 | Colon returns, typed closures, receiver mutability and native direct/indirect async effects. | Complete callable adaptation, virtual effects and target corpus coverage. |
| 3 | Raw pointers, unsafe free functions, C record layout and field projection, lexical owner promotion, scalar and pointer C imports, nullable C callbacks and synchronous static-library exports. | By-value aggregate ABI, unbounded callback retention and general foreign failure translation. |
| 4 | Independent stack allocations, bounded frame arenas and stable heap fallback. | General regions, task stacks, cost calibration and placement equivalence validation. |
| 5 | Owner-local tasks, descendant draining, selective I/O cancellation, scalar work stealing and platform driver selection. | Resource results, explicit lexical task groups, phase mobility, IOCP and native ring validation. |
| 6 | Existing core types plus bounded file reads/writes, IPv4 TCP sockets, integer math and timer wrappers. | Complete portable std APIs and application conformance projects. |
| 7 | Application Rust examples migrated to Clust and C FFI. | Remove remaining bootstrap adapters only after the std release gate passes. |

See [implementation status](implementation-status.md) for executable coverage and conservative restrictions. No phase is closed solely by compilation of its initial subset.

## Placement and COLI scheduling contract

Use an ordinary stack slot for bounded, nonescaping locals. Consider a newly allocated task stack for groups with nested synchronous lifetimes; account for stack creation, guard space and peak depth. Use an arena for many objects sharing a teardown point, a lexical or task region for a proven lifetime domain, and the heap for escaping or independently freed objects. A region may use arena storage. A suspended frame requires stable storage until resumption or cancellation. Retain destructor obligations even for bulk reclamation. Unknown foreign retention, recursion without a bound, observable address identity and cross-task loans constrain placement. Use a conservative stable heap allocation when a cheaper choice cannot be proved safe.

Compare legal choices using estimated allocation count, bytes retained, residency, stack depth, cache locality and migration cost. Calibrate on collection growth, short-lived trees, recursive tasks and long-lived I/O buffers. Record throughput, peak memory, allocations and tail latency against a fixed baseline with identical inputs; publish distributions and hardware. Select a faster placement only with reproducible gains and equivalent cleanup.

At every suspension point emit live captures, owner affinity, outstanding loans, drop obligations and mobility. A thief may claim a ready task only when its whole frame and reachable captures may move. Keep borrowed frames and driver-owned buffers with their owner until the corresponding loan/completion ends. Transfer queue ownership atomically and arrange exactly one resume or cancellation cleanup. Measure steal success, migrations, wake latency and queue contention with both CPU-bound and I/O-bound tasks.

## Async driver selection

Default Linux async I/O to io_uring after probing required operations and kernel permissions. Select epoll when unavailable or restricted. Use kqueue on supported BSD/macOS systems and IOCP on Windows. Provide explicit backend selection for tests and diagnostics. Expose the selected driver and fallback reason. Normalize completion and readiness behind one request contract; readiness must retry short operations and handle would-block. Use bounded worker dispatch for blocking file operations on readiness platforms. Keep buffers and descriptors live until the final completion, including cancellation. Validate each backend on its native OS, and exercise Linux with io_uring both available and denied.

## Standard library release gate

Track core types, strings/Unicode, collections and iteration, allocation, errors, formatting, time, filesystem and streams, networking, processes, synchronization, tasks, cancellation, testing and FFI wrappers. For each module publish its public Clust API, ownership/effect contracts, error semantics, portability matrix, tests and bootstrap dependency. The [migration inventory](stdlib-migration.md) records current consumers and removal gates. Build a command-line text processor, concurrent TCP service and filesystem pipeline using only public std APIs. Exercise EOF, invalid input, timeout, cancellation, resource exhaustion and cleanup. Replace bootstrap modules individually behind these tests and compare release performance before removing each adapter.
