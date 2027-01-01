# Native compiler migration checkpoints

**This is the single current delivery plan and status record.** SPEC.md and the [language transition](language-transition.md) define the target language; the earlier [native compiler plan](native-compiler-plan.md) and the phase tables in the language transition are historical.

## STD5 · Extended standard library

The [extended library](stdlib-extended.md) adds POSIX regular expressions, gzip, zlib, raw DEFLATE, CSV records, XML events, Gregorian dates with IANA time zones, JSON-backed text and HTML templates, OpenSSL 3 cryptography, SQLite prepared statements and transactions, and process profiling. The [report application](../examples/data_report/report.cl) processes a CSV file into a compressed HTML summary and emits a JSON performance report.

The [integration suite](../cli/tests/commands/stdlib_extended.rs) drives both compilers in debug and release. It covers external compressed data and authenticated messages, malformed records and documents, gaps and folds in local time, post-2038 zone rules, statement lifetimes, transaction rollback, process counters and the report example. Six new archive members bring the [runtime audit](../runtime/clust/build_runtime.py) to 61 symbols. The [runtime replay](../runtime/clust/check_runtime.py) compares both archives under PURO and COLI-only.

```sh
cargo build --locked --release -p clust -p clust-runtime
cargo test --locked --release -p clust --test commands stdlib_extended::
python3 -B runtime/clust/build_runtime.py
CLUST_RUNTIME_LIB="$PWD/target/release/libclust_native_runtime.a" cargo test --locked --release -p clust --test commands stdlib_extended::
python3 -B runtime/clust/check_zones.py
python3 -B runtime/clust/check_runtime.py
```

On macOS arm64, 73 selected standard library and continuation tests passed. All seven STD5 test groups also passed with the independent archive. The [zone comparison](../runtime/clust/check_zones.py) matched Python on 5,382 offsets across 598 installed zones. ASan and UBSan covered the six new adapters. Zig compiled all six for Linux arm64 and x86-64, and the objects passed the symbol audit. Linux execution remains unverified locally.

The current SQL provider is SQLite. Profiles measure instrumented intervals and process counters. The [scope and dependencies](stdlib-extended.md) describe the supported XML event model, time zone rules and synchronous codec interfaces.

## STD4 · Network services

The [network library](stdlib-network.md) covers numeric IPv4 and IPv6 addresses, system DNS, TCP streams, UDP, filesystem Unix stream and datagram sockets, TLS client and server upgrades through OpenSSL 3, HTTP/1.1 clients and servers, streamed bodies, URL and query handling and JSON encoding and decoding. The [REST example](../examples/rest_api/server.cl) shares an atomic counter across four handlers, limits request sizes and deadlines, stops accepting work and drains accepted requests.

The [integration suite](../cli/tests/commands/stdlib_network.rs) covers both compilers in debug and release. It checks socket cancellation and reuse, partial transfers, datagram boundaries, certificate identity, invalid documents, HTTP framing, concurrent requests, timeout responses and shutdown. HTTPS checks require OpenSSL 3 development files, pkg-config and the openssl command. At STD4 the independent archive audit covered 45 symbols, including 13 [network adapter](../runtime/clust/network.c) exports. The [differential replay](../runtime/clust/check_runtime.py) runs the socket, document and HTTP fixtures with both providers under PURO and COLI-only.

```sh
cargo build --locked --release -p clust -p clust-runtime
cargo test --locked --release -p clust --test commands stdlib_network::
python3 -B runtime/clust/build_runtime.py
CLUST_RUNTIME_LIB="$PWD/target/release/libclust_native_runtime.a" cargo test --locked --release -p clust --test commands stdlib_network::
python3 -B runtime/clust/check_runtime.py
```

On macOS arm64, 66 selected standard library and continuation tests passed. The four STD4 groups also passed with the independent runtime. A separate Python HTTPS client verified 34 responses from a TLS-enabled build of the counter example. The network adapter passed the socket and HTTP fixtures with ASan and UBSan instrumentation. Zig compiled the adapter for Linux x86-64 and arm64 with and without OpenSSL headers. Linux execution remains unverified locally.

Socket waits currently use cooperative one-millisecond retries. HTTP/1.1 uses one exchange per connection. The [platform coverage task](todo/networking-library.md) tracks further readiness integration and platform checks.

## STD3 · Concurrency

The [concurrency library](stdlib-concurrency.md) provides bounded FIFO channels, directional endpoints, selection without consuming the other queue, scoped mutex and reader-writer access, sequentially consistent integer and Boolean atomics, single-use task groups with a concurrency limit, relative and absolute timed waits and two-task selection. The [executable cases](../cli/tests/commands/stdlib_sync.rs) exercise both compilers in debug and release.

Both compilers treat `Task.is_finished()` as a read of a live handle. COLI retains the linked loan through readiness checks and recognizes the three bundled consuming waits. The [synchronization adapter](../runtime/clust/sync.c) moves owned vector descriptors without exposing generic storage through the public FFI. Clust owns the payload cleanup policy. At STD3 the complete native runtime audit covered 32 symbols, including five synchronization exports and one task readiness query.

The [channel probe](../performance/task-scope/README.md#bounded-channel-probe) validates delivery counts and producer ordering and reports elapsed time and p99 latency. The [runtime replay](../runtime/clust/check_runtime.py) checks matching output with both providers under PURO and COLI-only builds. Cases include a cancelled send on a full queue, resource cleanup, linked timeouts, group failure with a blocked producer and a grandchild that must finish cleanup before its parent returns.

```sh
cargo build --locked --release -p clust -p clust-runtime
cargo test --locked --release -p clust --test commands -- stdlib_sync:: native_continuations::
python3 -B runtime/clust/build_runtime.py
CLUST_RUNTIME_LIB="$PWD/target/release/libclust_native_runtime.a" cargo test --locked --release -p clust --test commands stdlib_sync::
python3 -B runtime/clust/check_runtime.py
```

Pending waits use cooperative timer retries. The public contract includes positive channel capacities, synchronous lock callbacks and copyable task results for the wait helpers. Resource payloads travel through channels. Direct scheduler notifications, unbuffered rendezvous, language-level group syntax and historical throughput comparisons remain separate work.

## STD2 · Console applications

The [console library](stdlib-console.md) adds synchronous standard streams, owned file streams, buffered input and output, whole files, directory operations, metadata, lexical paths, checked UTF-8 conversion, arguments, environment lookup, child processes, clocks, durations, test suites and logging. The [examples](../examples/README.md#console-programs) implement binary cat, a byte and word counter, literal line search and directory listing in Clust using only public APIs.

Both LLVM drivers request the runtime archive for reachable console imports. Generated executable entry points pass the OS arguments when needed. The Rust source fallback also supports the bundled imports alongside positional file requests. Both complete runtime archives share the [POSIX adapter](../runtime/clust/system.c) on Linux and macOS. The independent archive audit checks its 15 exports separately from synchronization, scheduler and leaf symbols.

The [console tests](../cli/tests/commands/stdlib_system.rs) run the same public programs through both compilers in debug and release. Cases include EOF, invalid input, directory growth, descriptor exhaustion, failing consumers, a partial nonblocking write followed by a successful retry, child launch failure, exit status, timer cancellation and a mixed positional and sequential file application. The [native runtime replay](../runtime/clust/check_runtime.py) also runs the grep example in both optimization modes.

```sh
cargo build --locked --release -p clust -p clust-runtime
cargo test --locked --release -p clust --test commands -- stdlib:: stdlib_system:: native_continuations::standard_file
python3 -B runtime/clust/build_runtime.py
CLUST_RUNTIME_LIB="$PWD/target/release/libclust_native_runtime.a" cargo test --locked --release -p clust --test commands stdlib_system::
```

Synchronous calls block their caller. The existing positional file and timer APIs retain their cancellation semantics. The wider [standard library release gate](language-transition.md#standard-library-release-gate) still includes concurrent applications, a cancellable filesystem pipeline, cross-platform comparisons and performance measurements.

## STD1 · Standard library foundations

The [bundled API](../stdlib/README.md#standard-library-foundations) includes Option and Result operations, errors, UTF-8 text processing, decimal integer conversions, formatting, math, array operations, comparison and hashing contracts, ordered maps and sets, stable sorting and binary search. The [migration inventory](stdlib-migration.md) records the remaining compiler and platform dependencies. Collection order and callback behavior apply to these APIs. They do not establish new syntax or optimizer permissions.

The [public API tests](../cli/tests/commands/stdlib.rs) run five programs in both drivers and both application profiles. They also check overflow modes, cleanup after callback and bounds faults, and four portable programs in the reference interpreter. The math program uses system libm and requires native execution. Build the runtime beside the CLI for immutable text concatenation.

```sh
cargo build --locked --release -p clust-runtime
cargo test --locked --release -p clust --test commands stdlib::
```

The expanded library bundle changes the bootstrap IR. The [bootstrap guard](../compiler/bootstrap/README.md#optimizations-applied-to-the-compiler) keeps P8 and P9 while rounded reservations, P10 and P11 await a fresh layout and ownership review. Application PURO settings are unchanged.

This checkpoint covers synchronous primitives. [STD2](#std2--console-applications) extends them to console applications. Map entries, set members and sort inputs currently require copyable elements. Text patterns match literal UTF-8 and trimming uses ASCII whitespace.

## Default COLI application semantics

**Adopted on 2 January 2027.** Both compilers apply steps 1–13 by default. [Assignment and lifetime rules](../SPEC.md#94-semantics-of-t), [copying](../SPEC.md#918-copy-and-clone) and [task access](../SPEC.md#156-threads-and-tasks) are language requirements. They apply in debug and release. `--by-rust-compile` selects the fallback compiler. `--coli-only` skips application planning. Neither changes these rules. Native builds still use A8.4 and PURO with U13 by default.

- Ordinary class bindings preserve identity through fields, forwarding, conditional stores, rebinding and direct suspension. A completed write is visible through every live name. Overlapping conflicting arguments and invalidation remain errors.
- Use `[Copy]` for automatic independent assignment and `.clone()` for an explicit snapshot. See the [migration notes](semantics/behavior.md#independent-capabilities) for legacy `[Clone]`, warning `W0001` and direct indexed mutation.
- A parent may run independent work and start several linked children. COLI checks all possible targets against each active child. Each `join()` or `cancel()` releases only its own access. See [concurrent children](#concurrent-linked-children-in-one-parent-frame) for cleanup, limits and [measurements](../performance/results/2027-01-02/coli-multi/results.md).

The [CLI regression](../cli/tests/commands/published_examples_and_benchmarks.rs) checks the [object](../examples/application_semantics/main.cl) and [task](../examples/linked_tasks/main.cl) examples against their published sources. It checks, emits LLVM, builds and runs both with default settings. The [COLI suite](../cli/tests/local_aliases.rs) tests accepted and rejected cases across both compilers and both planning modes.

```sh
clust run examples/application_semantics/main.cl
clust run examples/linked_tasks/main.cl
cargo test --locked -p clust --test commands application_semantics_examples_run_with_default_settings
cargo test --locked -p clust --test local_aliases
```

**Default behavior verification on Darwin arm64.** All 67 COLI tests passed. Both examples passed `check`, `emit-llvm`, `build` and `run` in all eight combinations of compiler, debug or release profile and PURO on or off. Each built executable exited with code `0`. Adding `assert(drafts.second.done);` immediately before `second.join();` produced `E0950` for every command in every configuration. The synchronous example also passed both reference interpreters. The linked example runs through the CLI because the interpreters do not schedule children.

### Object fields and call chains

| Step | Scope | Evidence |
| --- | --- | --- |
| 1. Follow fields | Trace a unique path of named fields through method and function results. Separate sequential updates from overlapping access. | An earlier result observes a later write. Reject replacing its owner before the final read. |
| 2. Choose storage | Keep the local owner when another access needs it. Transfer last uses directly. For assignment to an existing owning field, follow the installed object through the original name. | Verify identity, mutation through both writable paths, cleanup order, one destruction per object and cleanup on failure. |
| 3. Compose calls | Propagate field requirements through factories, nested holders and forwarded parameters. Keep stronger ownership requirements for other uses. | Exercise generic construction, repeated calls with different storage, a pre-existing observer, and nested aliases. Reject escaping locals and overlapping arguments in either order. |
| 4. Follow setters | Infer which input occupies a field on normal return from a single unconditional store or a chain of direct forwarding calls. Map receiver and input positions at each call. | Exercise a method, a chain with reordered arguments and a replacement after the last read. |
| 5. Conditional stores | Join the original owner or the installed field on every continuing branch. Recognize transparent setters with a boolean parameter and direct forwarding calls. | Exercise skipped stores, both possible inputs, nested conditions, early exits and a guard with a counted side effect. Compare direct assignment, an `if` expression and a setter. |
| 6. Multiple origins | Check every overlapping pair of possible origins for the current access. Only stable named paths qualify. | Mutate either candidate after selection. Reject overlapping arguments for both candidates and any gain of write permission. |
| 7. Rebinding | Allocate a fresh local slot after a successful construction or a zero-argument factory call in the same lexical block. Preserve previously observed objects. | Check a saved field, getter, forwarded result and two rebound candidates. Verify cleanup order and identity on both outcomes. |
| 8. Async chains | Keep class handles in pinned frames across direct calls in the current task. Verify each returned origin against the caller's lifetime and store the result in its frame slot. | Exercise nested calls, class and holder results, a setter after suspension, parameter mutation, rebinding and panic cleanup. Reject escaping locals and cross-task retention. |
| 9. Nested scopes | Prepare a common writable binding before a branch or loop. Anchor replacement storage in the scope that needs the object. | Exercise shadowing, inner owners, zero iterations, repeated assignment, early exits and failed construction. |
| 10. Setter effects | Summarize the guard, field, inputs and ordered scalar effects around a conditional write. Map parameter positions through direct forwarding calls. | Check output order around cleanup, skipped writes, counters, calls, failure and two possible sources. |
| 11. Linked task inputs | Select an ordinary class entry when an owner remains live. Verify the wait in MIR and preserve it on cancellation at publication. | Check identity, exclusive mutation, nested delegation, failure, cancellation and parent access after the wait. |
| 12. Independent parent work | Follow the live task handle and its input graph through branches, loops, calls and suspension. Wait before any conflicting access or owner cleanup. | Check compatible reads, disjoint writes, mixed joins and cancellations, parent failure and cancellation during work. |
| 13. Concurrent linked children | Track each handle separately. Compare the reachable paths at publication and at every later parent access. | Share reads, update separate objects and fields, vary wait order and drain remaining children during failure or cancellation. |

Both checkers propagate proven stores along reverse call edges. A checked field assignment or a verified conditional setter seeds a chain. A cycle of calls alone proves nothing. Before this change, 96 forwarders exhausted the 64-pass limit in both compilers. The same test now returns 5 and drops the displaced object (2) before the installed object (5). The pass limit is unchanged.

A second test combines 24 forwarding calls for each of construction, reading and replacement. Both compilers return 13 and drop values 2, 8 and 5 in order. A three-module project also checks that a weak handle to the previous field expires on replacement. Return layout inference still has a separate convergence budget.

The branch proof uses a common local slot filled by each reachable predecessor. It adds no runtime tag or implicit clone. A setter that always stores the same input retains its ordinary call. A transparent conditional setter can lower to a guarded store at the caller when a source remains live. This preserves the skipped input and evaluates the guard once. An incomplete effect summary or an early return prevents this expansion. Overlapping call arguments, invalidated fields and task transfer still have independent checks.

**Verification for steps 5–8, Darwin arm64.** The previous compiler at `1ce9224` rejected all 50 positive programs in a focused comparison. Both updated checkers accepted the 16 conditional stores, eight selections, 12 rebindings and 14 async cases. All 100 executions matched the expected exit codes. The two compilers produced identical standard output for each input, including destructor traces. Both rejected 12 additional cases with matching diagnostic codes. The sample targets these specific changes and does not measure general program acceptance.

The combined [frame cleanup test](../cli/tests/local_aliases.rs) selects alternating objects, suspends, mutates both candidates and rebinds both names. It checks the entire trace of 5,120 destructor calls over 1,024 iterations. A separate 48-hop chain returns the caller's object. Additional checks cover a promoted owner, weak expiry, cancellation and factory failure. The [editor test](../lsp/vscode/test/server.js) switches the same document between accepted updates and rejected accesses.

AddressSanitizer checked ten emitted application modules from each compiler, including the combined loop, the deep chain and both failure paths. All 20 runs passed. The linked runtime archive was uninstrumented. The self-built compiler repeated all 62 decisions and emitted identical LLVM IR for 11 application modules.

The regression run passed 670 distinct tests after rerunning updated expectations. The total includes 321 core and frontend tests with the opt-in arithmetic comparison, 297 CLI command tests, 14 compiler mode tests and 38 application semantics tests. Two additional TCP tests failed at listener setup. An independent bind to `127.0.0.1` returned `Operation not permitted`. The LSP integration and the runnable example passed. The example ran with both compilers, each with and without PURO.

### Nested scopes, setter effects and linked task inputs

The checker evaluates each right-hand side at the original assignment. A branch can redirect an outer name to a constructor result, a zero-argument factory result or an existing writable object. Storage for a named inner owner can move to an enclosing scope. The name itself remains local. The normal initialization and cleanup checks still apply to skipped paths, repeated visits to a slot and exceptional exits. COLI rejects reuse of a loop slot while an observer still needs its previous occupant.

The setter summary records a prefix, the effects before and after each possible write, and a suffix. The caller evaluates the boolean argument once. Only the selected branch executes its effects. The normal field assignment retains responsibility for the old object's cleanup. Checked integer and boolean operations, updates of scalar fields and mutable scalar parameters, printing, assertions and direct scalar helper calls with stable declaration IDs are supported. Computed owner paths, extra ownership operations, early returns, generic setters, indirect calls and suspension keep the ordinary call and its ownership requirements.

A linked spawn starts a real child on the owner-local scheduler. The child may read several named class inputs or update one writable object exclusively. At step 11, the proof allowed only staging moves and storage ends before an immediate join or cancellation. On cancellation after publication, both LLVM emitters resumed at that wait. Step 12 extends this rule and replaces that failure path.

**Verification for steps 9–11, Darwin arm64.** In a focused sample, both compilers at `c3b7bc6` accepted only the shadowing control out of 48 positive programs. Both updated compilers accepted all 21 scope cases, 12 setters, 14 task cases and one combined workload. Each pair of executions agreed on exit status and output, including three intentional failures. Both checkers rejected the same 11 negative cases with matching codes.

The [combined regression](../cli/tests/local_aliases.rs) checks the selected field, scalar updates, child result and all 2,560 destructor calls over 1,024 iterations. Separate tests check the order of child and parent destruction on cancellation and the transfer of a fully owned parameter to an independent child. AddressSanitizer reported no errors in 20 generated application modules per compiler. The runtime archive was uninstrumented.

The release compiler checked its own source. The MIR probe passed with and without PURO, including the distinction between a direct call returning a proven view and a task wait trying to install a view. The language server integration passed. The application example ran under both compilers with PURO enabled and disabled.

Across the regression runs, 681 distinct tests passed. These include 321 core and frontend tests with the opt-in performance test, 297 CLI commands, 14 compiler mode tests and 49 application semantics tests. The two remaining TCP tests failed at listener setup. A separate bind to `127.0.0.1` failed with `Operation not permitted`. The offline test of forwarding an owned object to a child passed even when the parent suspended before joining.

**Performance.** The [comparison script](../performance/var-rebinding/linked_objects.py) uses a separate control for each workload. The previous native compiler rejected the three new programs with `E0381`, `E0384` and `E0950` respectively. The two control columns use identical source. The last column compares the new source form to the control on the current compiler. The task control computes the same numeric result from the child's return value. The new form also updates the original object after the wait.

The [raw results](../performance/results/2026-12-31/coli-scopes/) contain 18 timed rounds after two warm-ups, with rotating order and an independently calculated checksum for every run. The table shows median process time including startup. Scope ran 30 million iterations, setter ran 20 million and task ran 200,000. The `i32` loop takes a remainder each iteration. The `i64` loop takes the same remainder once at the end.

| Mode | Sum | Workload | Previous control (ms) | Current control (ms) | New form (ms) | Time change |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| PURO | i32 | Scope | 77.20 | 76.94 | 84.42 | +9.73% |
| PURO | i32 | Setter | 62.20 | 62.14 | 62.04 | -0.16% |
| PURO | i32 | Task | 71.64 | 71.94 | 70.29 | -2.29% |
| PURO | i64 | Scope | 34.83 | 35.00 | 31.15 | -11.02% |
| PURO | i64 | Setter | 24.83 | 25.02 | 24.88 | -0.56% |
| PURO | i64 | Task | 74.86 | 76.40 | 76.20 | -0.26% |
| COLI only | i32 | Scope | 76.91 | 76.85 | 84.09 | +9.42% |
| COLI only | i32 | Setter | 61.86 | 61.94 | 61.90 | -0.07% |
| COLI only | i32 | Task | 71.18 | 72.37 | 71.76 | -0.84% |
| COLI only | i64 | Scope | 34.42 | 34.40 | 30.17 | -12.28% |
| COLI only | i64 | Setter | 25.49 | 25.37 | 25.44 | +0.30% |
| COLI only | i64 | Task | 71.23 | 71.42 | 72.35 | +1.31% |

The scope result depends on the surrounding arithmetic. With a remainder each iteration the ARM64 loop for the new form has two dependent additions to the running total where the control has one. Moving the remainder outside the loop reverses the timing difference in both modes. The setter medians differ by less than 0.6%. The task distributions overlap. These measurements do not establish a general task speedup or a fixed cost per reassignment.

With PURO and the `i32` accumulator, median peak application RSS was 1.33 to 1.34 MiB for the synchronous runs and 1.74 to 1.75 MiB for tasks. For the task control and the new task form, `emit-llvm --release` took 4.51 and 5.02 ms respectively, with median peak compiler RSS of 7.73 and 8.09 MiB. This measures a small application including CLI startup and excludes assembly and linking.

For each control, `clang -O3 -S` produced byte-identical ARM64 assembly from the old and new native release IR with PURO. Both synchronous workloads have no heap allocation calls in the measured loop. In the task workload the requested frame sizes for `step` and `consume` changed from 280 and 40 bytes to 304 and 56 bytes. These sizes describe individual allocations before allocator rounding. Successive iterations release their frames.

### Independent parent work before the wait

COLI starts at the successful publication of a linked child. The [native checker](../compiler/src/coli/linked_tasks.cl) and the [Rust checker](../compiler/rust/core/src/mir/suspension/linked.rs) follow the exact handle through moves and traverse normal successors until a matching `join()` or `cancel()`. Each reachable block is visited once per spawn. Incoming paths with a live handle must agree on its location. Branches may wait separately. A wait on a different handle does not discharge this obligation. A normal return with a live linked child is invalid.

The child retains every possible input owner, including aliases reached through fields. Check each parent operation against the origins at its own program point. Two readers can share a path. A writable child excludes even reads of the same graph. Independent work may include local construction and cleanup, arithmetic, mutation, direct calls and suspension. The [review example](semantics/behavior.md#calls-that-suspend) shows a parent updating another object. Each callee that delegates to a child must independently prove its wait. If a forwarded owner can leave the scope before the first wait, the checker keeps the independent ownership transfer available. A synchronous function used as a linked job gets a separate resumable entry so ordinary direct calls keep their calling convention.

A failed operation or cancelled suspension skips the rest of the parent's work. Both LLVM emitters use the task's existing ownership stamp on the unwind path. They consume a live handle, request cancellation and resume cleanup only after the child has finished. Failed publication and completed waits leave no live stamp to consume. This requires no new scheduler API, frame flag or success-path check. The standalone Rust source emitter checks the equivalent live state. It also handles cancellation before the task handle reaches its first local and preserves the return representation of a suspending call that forwards an object.

Step 12 checked entire objects and excluded a second spawn in the same frame. Step 13 below extends both cases. Unresolved indirect calls and unverified pointer accesses remain outside the proof. A linked frame stays local to its scheduler. Ordinary independent transfers retain their existing rules.

**Verification for step 12, Darwin arm64.** On a focused set, both compilers at `919ab32` accepted only the immediate-wait control among 42 valid programs. Both updated compilers accepted all 42. The 84 executions matched the expected exit codes and each pair produced identical output, including four intentional failures. Both checkers rejected the same 20 invalid programs with matching codes. A second matrix varied the child permission, target object, six kinds of access and four control paths. Both compilers accepted 60 cases and rejected 36 conflicts. These samples cover the changed operations and do not estimate acceptance for arbitrary programs.

The [tests](../cli/tests/local_aliases.rs) check a trace in which the parent prints between two child operations. Another test alternates joining and cancelling over 1,024 iterations and verifies all 2,048 destructor calls. Cancellation during a parent sleep skips its next print and releases the child's token before the parent's object. The [source fallback test](../cli/tests/commands/native_continuations.rs) also checks a failed parent after an async call that returned an independent object.

AddressSanitizer reported no errors in 116 runs. For each LLVM emitter the set included the 42 valid programs, the alternating cleanup loop, cancellation during parent work and 14 cases involving a forwarded owner. Each forwarded owner was destroyed exactly once, including on early return and when the parent started a sibling. Instrumentation covered application IR. The runtime archive was uninstrumented.

Across the regression runs, 692 distinct tests passed. These included 321 core and frontend tests with the opt-in performance test, 298 CLI commands, 14 mode tests and 59 application semantics tests. Two other TCP tests stopped at listener setup. An independent loopback bind returned `Operation not permitted`. The final release checked its own source, ran both MIR graph probes, passed the editor integration and executed the application example under both compilers with PURO on and off.

**Performance.** The [benchmark](../performance/var-rebinding/parent_work.py) moves only the matching join. The previous compiler rejected all five delayed variants with `E0950`. The [samples](../performance/results/2026-12-31/coli-parent/) record 18 measured rounds after two warm-ups. Each run checked its output against a separate calculation. The table shows median process time including startup. The final column compares the two programs on the current compiler. Both compiler builds used the same bootstrap plan, with the existing guard skipping the rounded P8, P10 and P11 compiler specializations.

Local and compute perform the same 16 arithmetic steps 150,000 times. Local runs the loop in the parent frame. Compute calls a helper. All three builds of compute and batch use a scalar worker packet per call. The other workloads do not dispatch this work to a worker. Yield runs 120,000 calls with a parent suspension and a separate counter update. Timers runs 16 pairs of 4 ms sleeps. Batch runs 2,000 passes through 64 different functions performing the compute work.

| Mode | Workload | Previous immediate (ms) | Current immediate (ms) | Current delayed (ms) | Time change |
| --- | --- | ---: | ---: | ---: | ---: |
| PURO | Local | 77.02 | 76.56 | 73.55 | -3.93% |
| PURO | Compute | 840.54 | 836.07 | 840.67 | +0.55% |
| PURO | Yield | 43.50 | 44.39 | 43.48 | -2.07% |
| PURO | Timers | 165.43 | 168.15 | 90.73 | -46.04% |
| PURO | Batch | 722.20 | 719.51 | 722.32 | +0.39% |
| COLI only | Local | 76.71 | 77.87 | 78.30 | +0.55% |
| COLI only | Compute | 840.87 | 840.74 | 838.68 | -0.25% |
| COLI only | Yield | 46.38 | 44.86 | 43.89 | -2.18% |
| COLI only | Timers | 167.28 | 167.54 | 91.42 | -45.43% |
| COLI only | Batch | 723.62 | 714.39 | 716.61 | +0.31% |

Overlapping the waits reduced median wall time by 46.04% with PURO and 45.43% with COLI only. Compute and batch changed by less than 0.6% in either mode. A [second run of the local loop](../performance/results/2026-12-31/coli-parent/local-repeat.json) changed by -2.26% and +0.20% respectively. The two modes emitted the same assembly. Small differences in the CPU measurements do not establish a general speedup. The worker handoff in compute also makes the small helper much more expensive than the same loop in the parent.

The larger batch reduces the relative contribution of compiler startup. Emission covers `emit-llvm --release` including process startup and excludes assembly and linking.

| Mode | Batch metric | Previous immediate | Current immediate | Current delayed |
| --- | --- | ---: | ---: | ---: |
| PURO | Emission (ms) | 49.11 | 49.93 | 50.09 |
| PURO | Compiler peak RSS (MiB) | 36.05 | 36.52 | 36.55 |
| PURO | Program peak RSS (MiB) | 2.67 | 2.69 | 2.69 |
| COLI only | Emission (ms) | 48.05 | 48.98 | 49.00 |
| COLI only | Compiler peak RSS (MiB) | 35.57 | 35.98 | 33.83 |
| COLI only | Program peak RSS (MiB) | 2.67 | 2.69 | 2.69 |

In the ARM64 output of `clang -O3 -S`, the requested parent and child frame sizes were identical for the previous immediate wait, current immediate wait and current delayed wait. Local and yield requested 384 and 56 bytes, compute requested 320 and 56 bytes and timers requested 336 and 64 bytes. For each program the PURO and COLI-only assembly matched byte for byte. With 64 spawn sites, the extra cleanup paths increased the immediate-wait LLVM text from 2,586,766 to 2,711,886 bytes. The corresponding Mach-O `__text` sections measured 135,524 and 134,244 bytes before linking. The delayed version used 134,756 bytes.

### Concurrent linked children in one parent frame

Step 13 lets the parent publish several children before waiting. The entry selector records which named owners are still observed through live handles. This includes a second reader in an inner block when the caller never mentions the object again. Independent final uses can still transfer ownership. MIR decides whether each selected entry is safe.

An unrelated sibling must not change the cleanup order of a forwarded owner. A regression test forwards a counter or a holder to the first child, starts an independent child, then prints a marker after waiting for the first child. The destructor must run before the marker in either wait order. If a second child actually observes the same input, both waits must protect it.

Compute a set of possible input paths for each publication. Resolve arguments at the spawn site and include targets of stored references transitively. A child that uses a parameter only through known fields can restrict that parameter to the top-level fields it touches. Follow whole-parameter aliases when collecting those uses. A use of the whole object, including forwarding it to a helper, retains the whole-object contract. Two different fields may reach the same target. Treat unresolved external origins as potentially overlapping.

Walk the control-flow graph separately for each linked handle. Compare a new child with every child that can still be active there. Read-only sets may overlap. A writable input requires exclusive access to its selected paths. Each walk stops at a wait on its own handle. A wait on another child is ordinary intervening work. This avoids enumerating combinations of active siblings. A frame with many overlapping publications still requires pairwise comparisons. There is no fixed sibling limit.

On failure or cancellation the existing cleanup code visits the live task slots and waits for each child before dropping any parent owners. A previously consumed slot stays clear on re-entry. No additional runtime lock, task metadata or scheduler operation is needed on the successful path. The [example with two drafts](semantics/behavior.md#several-children-in-one-parent) shows when each field becomes available again.

**Verification for step 13, Darwin arm64.** The step 13 regression run before the default example test passed 764 distinct tests. This includes 321 core and frontend tests with the opt-in arithmetic comparison, 301 CLI commands including both TCP tests, 14 mode tests, 67 application semantics tests, 53 runtime tests and eight CLI and LSP unit tests. The release checked its own source, ran both MIR graph probes, passed editor integration and executed the application example and the two-draft example in all four compiler and planner combinations.

Both compilers agreed with the expected results on 400 focused cases. Of these, 208 were accepted and 192 rejected. The set includes 288 combinations of permission, field, wait order, cancellation and parent access. For 76 runnable cases the two compilers produced the expected exit status and matching output across 152 executions. An additional comparison with `96272f8` covered 110 programs from the previous step. The 74 valid programs produced byte-identical LLVM IR per compiler. The other 36 retained diagnostic code `E0950`.

The [CLI regression](../cli/tests/commands/native_continuations.rs) now checks that a task started through a writable alias updates the original object after the wait. Conflicting writes through the original name or a sibling remain invalid. Repeated joins still fail. AddressSanitizer reported no errors in 80 runs with instrumented application IR from both emitters and the ordinary runtime archive. Cases included 32 live readers, 1,024 alternating joins and cancellations, parent and child failures, cancellation with two live children and both orders of waiting for forwarded inputs.

**Performance.** The [six workloads](../performance/results/2027-01-02/coli-multi/results.md) compare the same serial source across releases, then move waits after the last publication on the current release. The previous compiler rejected the grouped form of every workload. Both compilers generated identical ARM64 objects for each unchanged serial input under PURO and COLI-only. In the default mode, grouping four timers reduced median elapsed time from 324.04 to 90.25 ms for 16 groups. The result measures overlap on the local scheduler. In the 128-site batch, median full build time was 1,135 ms on the previous release, 1,131 ms on the current serial source and 1,131 ms on the grouped source. The corresponding peak RSS during LLVM emission was 30.80, 30.99 and 31.03 MiB.

**Remaining work**

1. Generalize conditional summaries to more statement sequences and specialized calls while preserving evaluation order and cleanup.
2. Prove safe reuse when an observer of a previous loop iteration survives another replacement. Extend the proof to displaced owning fields and dynamic indices.
3. Refine field access through whole-object helper calls, deeper projections and dynamic indices. A linked child still accepts several read-only class inputs or one writable class input, plus scalars. Task escape and cross-thread mobility require independent evidence.

### Initial local alias implementation

31 December 2026. The native compiler and the Rust checker accept sequential updates through a single identified local object, including forwarded aliases. The additional COLI proof runs after a potential conflict. Steps 5–8 above extend that initial proof to conditional selection and direct suspension. Overlapping arguments and invalidation still require separate evidence. See [local alias tests](../cli/tests/local_aliases.rs).

The initial implementation introduced automatic assignment for `[Copy]` and made `.clone()` available without a marker. The legacy `[Clone]` marker has no effect on assignment. Recursive expansion and owners of unique resources still require a suitable implementation. Writable indexed calls use the same permission and bounds checks as indexed fields. Standard APIs, compiler sources and current examples use `snake_case`.

Native `check` validates LLVM lowering in memory and stops before external assembly or linking. The inherited weak fixture passes native lowering using concrete payload identity and scoped base dispatch. The separate Rust LLVM emitter still requires a concrete target. Rust source fallback remains available for that emitter. See [assignment rules](semantics/behavior.md) and [identity follow-up](todo/inherited-weak-identity.md).

The changed bootstrap IR does not match the reviewed module in `compiler/bootstrap/specialize.py`. The build skips the bootstrap-only rounded P8, P10 and P11 rewrites pending a layout and control-flow review. Application PURO settings remain unchanged.

## System subset and runtime port

The goal is to link native applications with a Clust implementation of every active runtime symbol. The reference is the Rust runtime at `60cf0f9`. libc, OS APIs, Clang and the compiler bootstrap are separate dependencies. The optional historical Tokio runtime is outside the native ABI. Keep the existing default until the replacement passes the release gates. [Language contract](../SPEC.md#122-system-operations-in-unsafe) · [Baseline and measurement protocol](todo/runtime-in-clust.md) · [Runtime invariants](runtime-invariants.md)

| Stage | Implementation | Exit evidence |
| --- | --- | --- |
| SYS0 · ABI baseline | Inventory all reachable imports from LLVM and the service host. Freeze symbol versions, calling conventions, target widths, nullability, ownership, cancellation, failure and unwind edges. Record the layout of Request, Activation, worker packets and result slots. | Build a link map and C layout probes for each public ABI record on Darwin arm64 and Linux x86_64/arm64. Match the reference drop trace and exit status using the same application object. |
| SYS1 · Scalar memory | Parse pointer types and prefix operations. Check lexical privilege, mutability, scalar casts and element offsets. Lower typed MIR operations to LLVM addresses, loads, stores and synchronous C pointer arguments/results. | Execute local, fixed-array and allocation round trips, reject invalid accesses, and link a C host to the isolated worker packet export. Compare default, release and COLI-only builds. |
| SYS2 · Safe boundaries | Add unsafe function declarations and callable effects for functions with caller preconditions. Keep explicit blocks in bodies. Audit indirect calls, closures and escaped addresses. Track nested pointers in records, containers, captures, tasks and drop paths. Extend editor and fallback diagnostics. | Reject privilege leaks, incompatible signatures and unproved cross-task retention. Verify escaped storage stays stable until its last authorized use. Test adverse alias cases with A8.4 and PURO enabled and disabled. |
| SYS3 · Layout and storage | Expose target size, alignment and field offset queries. Define C representation, padding, nested pointers, opaque types, field projection and explicit-width ABI types. Add checked allocation arithmetic, aligned allocation, initialization, move, drop, copy, overlapping move and zero-fill primitives. | Match C layout and byte probes. Test zero lengths, overflow, allocation failure, unaligned data, partial initialization, duplicate cleanup and destructor failure. |
| SYS4 · Native calls | Support nullable C function pointers, indirect calls and exports with verified target ABI and no unwinding. Keep Clust closures distinct. Bind platform errno, clocks and thread entry/exit. | Round-trip a Resume callback and a Request through a C harness. Verify failure translation, calling convention, lifetime and thread affinity. |
| SYS5 · Concurrency | Add atomic loads, stores, exchange, compare-exchange, fetch operations, fences, ordering checks and thread-local state with teardown. Bind threads, mutexes, condition variables and wakeups. | Check emitted LLVM orderings and alignment. Reject invalid orders. Stress publication, cancellation, wakeup loss, TLS separation and shutdown with race detection where available. |
| SYS6 · Independent runtime build | Build a minimal Clust archive with a restricted dependency graph. Provide leaf allocation, text, shared state and cleanup functions without recursively calling runtime services. Link the same application object against either provider. | Check undefined symbols with nm. Fail on duplicate providers, bootstrap recursion or hidden Rust linkage. Match allocation and text tests under memory sanitizers. |
| SYS7 · Continuations | Port frame creation, owner queue, resume, yield, timer heap, child stack, join, cancellation, panic and descendant draining. Add worker packet dispatch and verified work stealing after single-owner parity. | Replay frame, yield-allocation, timer, task and worker tests. Verify stable addresses, owner affinity and exactly-once cleanup on every exit. |
| SYS8 · Platform I/O | Port descriptor leases, buffers, TCP, file workers and readiness dispatch. Implement poll/kqueue on Darwin and poll/epoll/io_uring on Linux. Model shared ring barriers and terminal completions explicitly. | Force each available backend and record the actual driver. Exercise short transfers, cancellation races, descriptor reuse, bounded admission, shutdown and fallback. An unavailable backend is untested. |
| SYS9 · Adoption | Complete service and adaptive storage integration. Audit all remaining native symbols. Compare the same objects first, then measure whole-program specialization separately. | Run CLI and runtime suites, Todo with and without PostgreSQL, ClustKV, ClustMQ, ClustLog, ClustWorld and compiler workloads. Report correctness, CPU, throughput, latency, allocation traffic, RSS, binary size and compile cost. Switch only after parity and reproducible benefit under the agreed protocol. |

**SYS0 baseline, Darwin arm64.** The [archive inventory](todo/runtime-in-clust.md#initial-native-abi-inventory) records eleven native symbols. The existing Rust runtime passed the resources control with application Rust tools disabled (40, 1, 1 and exit 0). See SYS9 for the service inventory. Cross-target execution remains open.

**SYS1 implementation.** [Native tests](../cli/tests/commands/system_pointers.rs) cover scalar addresses, pointer permissions, integer round trips, aliasing, projections, lexical scope and suspension. Raw stores currently use simple assignment.

**SYS2 · Native safety checks.** Native synchronous free functions carry an unsafe callable effect. Direct and indirect calls need an explicit block, including calls inside another unsafe function. A closure starts without that permission. The compiler rejects mismatched callable safety, deferred unsafe calls and known pointer payloads crossing task or suspension boundaries. The Rust fallback and editor parser report native-only syntax.

COLI follows local addresses through copies, field projections, simple offsets, casts, products and pointer-bearing call results. It checks normal and cleanup edges separately. Mutable parameters, writable output slots and container updates can propagate an input address. Moving or replacing the owner invalidates dependent addresses. A successful indirect write ends the old dependency only for an unprojected whole slot with a unique, stable address. Taking the address of the alias itself or allowing a mutable call to rebind it invalidates that proof. Ambiguous writes cannot discharge a lifetime obligation. `E0506` reports a possible escape with its address origin.

The embedded `core.fs` binding of `fopen` returns a fresh stream independent of the temporary path and mode. An application declaration with the same spelling has no such privilege. The checker rejects known address encodings across suspension. Reconstructing arbitrary integers, following hidden foreign or heap aliases, and proving arbitrary relocation remain outside the analysis. There is no automatic pinning or permission to retain a pointer across tasks.

For pending destruction, suspension checks consult the definite initialization state at the call. A destructor that can still observe a pointer, including through a nested owner, blocks suspension. A scope already closed or an object constructed later does not. This rule is conservative when an owner has been closed manually but its destructor is still pending.

**SYS3 · Native layout and owned storage.** [C records and storage](ffi.md#native-record-pointers-and-storage) support nested records, fixed arrays, recursive pointer fields, pointer slots, opaque addresses and target layout queries. A raw field projection lowers to a typed LLVM field address. The native `Plain` bound admits typed memory operations in generic code while excluding managed values. [core.memory](../stdlib/memory.cl) provides checked POSIX allocation, release, byte copy, overlapping move, zero fill and a fixed-capacity buffer with an initialized prefix. Dropping the owner frees the backing allocation. The record ABI passes pointers only. [OwnedSlots](ffi.md#owned-storage) supports construction, move-out, transfer between distinct buffers, in-place destruction of the last value and prefix cleanup for supported native vector elements. The native `drop_last` implementation decrements length before calling element drop glue. Unrestricted managed reads and writes through user-provided raw addresses remain unsupported.

**SYS4 · Complete for the native ABI on Darwin arm64.** The checker distinguishes nullable `extern "C" (T) => R` pointers from Clust callables. Only matching C imports and exports supply a platform symbol. The verifier checks the indirect target, arity, arguments and result. LLVM checks null before dispatch, calls the platform address without a hidden fault parameter and marks C calls and exports `nounwind`. A separate process observes one destructor before an export aborts on a null call.

The [C header](../runtime/clust/resume.h), [Clust adapter](../runtime/clust/resume.cl) and [Rust runtime](../runtime/src/native_frame.rs) agree on the 32-byte Request, its 8-byte alignment and offsets 0, 8, 16 and 24. The [C host](../cli/tests/fixtures/system/callbacks.c) checks in-place re-entry, a full-width delay, null and void callbacks, frame and result addresses and worker return values for a C import and a Clust export. [Borrowed registration](ffi.md#borrowed-callback-lifetime) uses a 16-byte ResumeBinding. The [scheduler test](../cli/tests/fixtures/system/scheduler.c) links the Clust entry to the actual Rust `clust_runtime_root_v2` and runs a parent-owned child through status 8, yield, timer and completion. It checks thread affinity, fault delivery and exactly one parent cleanup for success, child failure and a missing entry. COLI rejects an escaping local context.

The [POSIX bindings](../runtime/clust/posix.cl) use [platform headers](../runtime/clust/posix.c) for errno, monotonic nanoseconds and scoped worker execution. The owner callback and worker can overlap until join. [Injected errors](../cli/tests/fixtures/system/posix_faults.c) verify unchanged outputs on clock and start failure and termination on an unrecoverable join failure. The lifetime boundary is the final scheduler return or worker join. Detached workers and unbounded foreign retention have no such guarantee. The Rust scheduler remains the default through the runtime adoption gates.

**SYS5 · Complete for the native ABI on Darwin arm64.** [Integer atomics](../SPEC.md#atomic-memory-operations) support native 32-bit and 64-bit loads, stores, exchange, strong compare-exchange, fetch add/subtract, bitwise fetch operations and fences. [Type checking](../compiler/src/check/atomics.cl) accepts constant order literals. [MIR verification](../compiler/src/mir/structure.cl) rechecks operation 21, including operand widths, permissions and order pairs. [LLVM emission](../compiler/src/llvm/ir_atomics.cl) guards null and misaligned addresses before the access. The [word implementation](../runtime/clust/shared_word.cl) uses the acquisition and commit orders of the single-lane Rust provider. The default shared storage provider is unchanged.

[System tests](../cli/tests/commands/system_pointers.rs) check all 25 compare-exchange ordering pairs, instruction orderings and alignment, fault cleanup and wrapping arithmetic. The [contention test](../cli/tests/fixtures/system/atomic_threads.c) uses four workers for 80,000 fetch additions and 80,000 successful commits. A second test publishes and acknowledges 20,000 payloads. Both passed under ThreadSanitizer with PURO enabled and disabled.

The [scoped thread key](../runtime/clust/thread_local.cl) binds a non-null value per thread. An occupied slot rejects replacement. Explicit removal transfers responsibility for cleanup. The [TLS test](../cli/tests/fixtures/system/thread_local.c) exercises 32 scopes, 256 workers and 160 destructor calls per run. It verifies isolation, same-thread destruction, clearing before the callback and owner cleanup on both normal and error returns.

The [scoped monitor and wake queue](ffi.md#scoped-monitors-and-wake-queues) keep the predicate, cancellation and shutdown rules in Clust. The platform adapter pairs a POSIX mutex with its own condition variable. The [concurrency host](../cli/tests/fixtures/system/sync.c) verifies 10,000 ordered handoffs and 32 rounds each of selective cancellation with eight waiters and publication racing close. Four concurrent producers publish 31,996 permits to eight consumers while four consumers are cancelled. Accepted permits drain exactly once. The [Clust worker](../cli/tests/fixtures/system/sync.cl) exercises 96 scoped workers per run across publication, cancellation and close. After each join it checks the worker's result and verifies that the TLS destructor has run exactly once. Additional cases cover early publication, overflow, repeated close and cancellation before waiting. [Injected errors](../cli/tests/fixtures/system/sync_faults.c) check partial initialization and teardown after a callback error. These are isolated runtime primitives. The Rust scheduler and shared provider remain active until the adoption gates pass.

Run `cargo build --locked --release -p clust -p clust-runtime` followed by `python3 runtime/clust/check_sanitizers.py` on a host with Clang sanitizer support. The [replay](../runtime/clust/check_sanitizers.py) instruments the emitted Clust LLVM functions as well as the C hosts and checks sanitizer imports in the objects. The callback and scheduler hosts use ASan plus C-side UBSan. The atomic and TLS hosts use TSan. The synchronization host runs separately under TSan and under ASan with C-side UBSan. The prebuilt Rust scheduler archive is uninstrumented.

**SYS6 · Complete for the synchronous native ABI on Darwin arm64.** The [independent archive](../runtime/README.md#independent-synchronous-runtime) supplies eight of the eleven native entries. [Worker packets](../runtime/clust/worker_packet.cl), [joined text and drain](../runtime/clust/text.cl) and [shared storage](../runtime/clust/shared_cell.cl) are implemented in Clust. Two small C adapters provide platform storage, pthread operations and the byte result of commit. The [builder](../runtime/clust/build_leaf.py) checks the call graph before optimization and audits each archive member with `nm`. The [CLI](cli.md#selecting-a-synchronous-runtime) defers provider selection for synchronous LLVM objects and static libraries. Executable links still select the Rust archive by default.

**SYS6 verification, 29 December 2026.** The [replay](../runtime/clust/check_leaf.py) passed under PURO and COLI-only. It rejected duplicate providers, a forbidden Rust import, a runtime self-dependency and a recursive call graph. Each [application object](../cli/tests/fixtures/system/leaf.cl) linked separately with the Rust and Clust providers. Both produced identical output and status. On the [fault path](../cli/tests/fixtures/system/leaf_unwind.cl) the destructor printed `drain` before exit 101 with identical diagnostics. The directly linked Clust executable depended only on libSystem. The [C host](../cli/tests/fixtures/system/leaf.c) exercised 4,097 worker allocations, 24,004 joins and 24,000 successful commits with four workers over one, two and seven lanes per execution. ASan and TSan covered the Clust provider in separate runs. C code also ran with UBSan. [Allocation hooks](../cli/tests/fixtures/system/leaf_faults.c) verified allocation failure, size overflow, repeated drain and last-owner cleanup. The prebuilt Rust reference was uninstrumented.

The targeted release suites passed 82 CLI command tests, seven compiler mode tests and 53 runtime tests. Both MIR verification modes and the twelve SYS4–SYS5 sanitizer cases passed. The Linux arm64 and x86_64 archives passed the member checks and linked both the application and C host. Linux execution remains unverified locally. The macOS and Linux workflows now run the archive comparison.

**SYS7 · Implemented and exercised on Darwin arm64, 29 December 2026.** The [complete provider](../runtime/README.md#native-clust-runtime) implements all eleven native ABI symbols. The [owner scheduler](../runtime/clust/scheduler.cl) drives a pinned stack, a FIFO and a timer heap. Status 8 borrows a parent slot. The [workers](../runtime/clust/workers.cl) steal private jobs, return completions to the owner and replay a failing packet once. The SYS6 archive remains a separate control.

The [replay](../runtime/clust/check_runtime.py) links each continuation fixture object with both providers and checks exit status, output and fault diagnostics. The [stress host](../runtime/clust/tests/stress.c) checks 128 children per group, cancellation during a long sleep, worker failure, owner affinity and a 2,049-frame stack. The [allocation probe](../runtime/clust/tests/allocations.c) records the same allocation count for one and 65,536 yields and no live scheduler blocks at exit. The targeted release runs passed 80 CLI tests with the replacement archive, seven compiler mode tests, 36 reference runtime tests and four service tests. Two TCP CLI cases and two readiness cases requiring a local listener were excluded from those counts. The complete runtime passed the PURO and COLI-only replays, including separate ASan and TSan runs on both Darwin drivers. The C side also ran with UBSan.

**SYS8 · Native I/O implemented, platform validation in progress.** [LLVM](../compiler/src/llvm/ir_frames.cl) emits owned children for the trusted file and socket operations when `CLUST_RUNTIME=clust`. The [v3 frame](../runtime/clust/io_frame.cl) snapshots inputs and resumes through status 9. The [transfer driver](../runtime/clust/transfers.cl) limits admission, leases pending descriptors and retains private bytes until terminal completion. The [C platform layer](../runtime/clust/platform.c) binds the operating system. The [ring model](../runtime/clust/tests/ring_model.c) covers wraparound, partial submission and both cancellation completion orders.

Darwin poll and kqueue run the file and socket-pair suites. The [echo fixture](../runtime/clust/tests/echo_pair.c) substitutes only connection setup when testing the original application object. Real loopback bind returned EPERM here. Linux x86_64 and arm64 passed archive audits and host cross-linking. Linux execution, including a real io_uring, still requires a capable host. CI runs a real echo where bind is allowed and adds the ring cases when the Linux probe selects it.

**SYS9 · Opt-in comparison.** The [service host](../runtime/clust/service.cl) provides single-owner adaptive point storage and a checked synchronous two-output buffer frame. The Rust service exposes generic Rust methods with no stable C exports. The [native header](../runtime/clust/native.h) uses non-null opaque handles and explicit ownership transfer. The legacy Tokio profile, compiler bootstrap and Rust benchmark servers stay independent. The [paired measurements](../performance/results/2026-12-29/native-runtime/README.md) cover the scheduler, service storage, five kernels, Todo batch processing, files and local socket pairs. Across 24 paired rounds without concurrent validation jobs, the Clust archive achieved 4.24 times the spawn/yield/join rate and 8.7% higher Todo batch throughput. At 16 local socket pairs throughput fell 1.9%. Keep the Rust default pending Linux driver execution, live TCP and PostgreSQL measurements, full service workloads and complete allocation and latency accounting.

**SYS2 and SYS3 evidence, Darwin arm64.** [System tests](../cli/tests/commands/system_pointers.rs) run direct and indirect calls, aliases, layout queries, record and array stores, generic plain buffers and byte operations under both PURO and COLI-only, in debug and release builds. C11 hosts check size, alignment, offsets, nested field updates, record stride and release counts. An injected allocator failure checks the empty state. A separate panic trace checks cleanup of a partially initialized buffer during another destructor's failure. The alignment sweep verified 13,312 successful allocations and 20,467,200 zeroed writable bytes across powers of two from 1 to 4096. The layout, allocator and alignment hosts also passed with AddressSanitizer and UndefinedBehaviorSanitizer enabled on the C side. The linked release Clust archives were uninstrumented.

**SYS4 and SYS5 verification, Darwin arm64.** On 29 December 2026 the release suites passed 397 distinct tests (302 CLI including all 42 system tests, 35 frontend, 7 language server and 53 runtime). All four loopback cases ran. The TCP echo test timed out once during concurrent builds, then passed in both serial and parallel reruns with its original timeout. The synchronization hosts also passed debug builds with PURO enabled and disabled. All 12 sanitizer runs passed across the two configurations. The native and Rust reference backends emitted identical LLVM IR for the scalar C ABI fixture and the FFI example in both modes.

**Compiler verification.** MIR verification passed with the default configuration and COLI-only. The release compiler and the optimized self-build emitted the same 236,114,044 bytes of compiler LLVM IR. The unoptimized self-build and release CLI also agreed on the callback, scheduler, atomic and TLS modules.

**29 December 2026 verification before SYS4 completion.** The release regression cases for aliases, owned storage and callbacks use A8.4 with PURO, PURO with `CLUST_SEMANTIC=off`, and `--coli-only`. The [owned storage stress case](../cli/tests/fixtures/system/owned.cl) constructs 65,536 nested array owners per run. It passed under AddressSanitizer with PURO enabled and disabled, including separate checks for single-slot and prefix destructor faults. For this replay the emitted LLVM functions were explicitly marked `sanitize_address` before Clang compilation. Both the layout and callback hosts passed with the same instrumentation on Clust code and ASan plus UBSan on the C code.

The Darwin arm64 release suites passed 380 tests (287 CLI including all 30 system pointer cases, 35 frontend, 7 language server and 51 runtime). Four additional TCP tests could not run to completion because the host denied loopback binding with `EPERM`. They were excluded from the passing count. MIR verification passed with the default configuration and COLI-only. The release CLI and both self-built compilers (Clang `-O0` and `-O3`) emitted identical LLVM IR for the compiler itself, 234,278,417 bytes. The release CLI and the unoptimized self-build also agreed byte for byte on the layout, callback and owned storage programs with PURO enabled and disabled.

Clang and Zig linked the layout, callback, atomic, TLS, synchronization and monitor failure hosts for Linux arm64 and x86_64. The scheduler host and its Clust entry compiled to separate objects for both targets. The C static layout assertions compiled on both targets. Execution remains unverified on Linux. The existing Linux workflow now selects the system pointer tests alongside the native continuations. Keep the Rust provider until runtime parity is established.

**Worker pilot.** [Worker packet allocation](../runtime/clust/worker_packet.cl) is a standalone candidate for one ABI symbol. Do not link both providers together. The same sanitizer-instrumented C host object linked separately against the Rust archive and the release Clust archive verified zero initialization, writable storage and release for every request size from 0 to 4096 (4,097 allocations, 8,390,657 bytes per provider). The Clust object referenced only `calloc` according to `nm -u`. The host was instrumented, not the two archives. No scheduler replacement or performance claim follows from this pilot.

**Bootstrap.** The module changed. The hash guard correctly selects P8 and P9 while rounded P8, P10 and P11 await a fresh layout and ownership review. Application planning remains at A8.4 with PURO.

## PURO model default, 31 December 2026

Native A8.4 selects **M1–M10 and U11–U13** for debug and release
application builds. The [model controls](cli.md#model-plans) retain the
pre-model pipeline with `CLUST_PURO_MODELS=0` and allow every intermediate
level. Historical semantic selectors, including `CLUST_SEMANTIC=off`,
keep their old behavior when the model selector is unset. Analysis-only,
COLI-only and the Rust compiler do not emit model rewrites. The bootstrap
policy, runtime selection, T5 and P14 are unchanged.

| Area | Model rules | Generalization |
| --- | --- | --- |
| Data movement | M1 bulk snapshots, M2 changed-field writes, M3 immutable loans, M4 destination reuse, M5 compact liveness masks | U11 checks scalar strides and physical record alignment. |
| Lifetime | M6 caller-owned scratch, M7 private range construction | U12 proves disjoint sibling paths through calls and checks reachable bulk writers. |
| Serialization and persistence | M8 literal operations, M9 decimal pairs, M10 reusable row storage | U13 follows forwarding calls, recognizes additional unsigned widths and admits persistent rows independently of scratch. |

The default broadens coverage. Gains depend on program shape and allocation
pressure. The [paired replay](../performance/results/2026-12-31/model-study/README.md)
measured +18.20% over pre-model PURO and −0.67% against M10 on Todo.
The class-based queue and log inputs gained 82.96% and 127.31% over
pre-model PURO. The five original kernels had unchanged LLVM IR.
The [field-command study](../performance/results/2027-01-01/todo-fields/README.md)
removed redundant work at the Todo repository boundary. `Rename` no longer
loads the title it replaces; `SetDone` no longer resubmits the unchanged
title or copies the old flag into the response. Separate snapshot ownership
is preserved. With the same U13 compiler, 240 paired buffered replays measured
a 1.03% throughput gain (95% interval +0.18% to +1.66%). The fresh baseline's
gap to the equally optimized flat source fell from 3.55% to 2.63%. The
candidate's gap interval is 2.23% to 3.36%, so the 1–3% target is not yet
established across the interval. Model setter copy traffic fell 18.9%;
vector allocation counts stayed at 33. This is an application API change,
not an additional compiler rule. Remaining questions include eliminating
copies through general compiler proofs and whether the slab still pays
for itself at a larger live set.

**M14 · Automatic overwritten snapshots, 1 January 2027.**
`CLUST_PURO_MODELS=14` enables a bounded post-COLI proof that specializes a
loader when a caller overwrites a byte field before reading it. The original
Todo `load → rename → update` API stays unchanged. The variant omits the
proven copy setter and retains the source address, bounds checks, sibling
fields and cleanup. Constructors, observed or retained snapshots, unknown
calls, unresolved aliases and nontrivial cleanup do not qualify. The
[implementation](../compiler/src/puro/puro_snapshots.cl) supports independent
byte siblings and preserves the normal loader for other callers.

The [480-round comparison](../performance/results/2027-01-01/todo-snapshots/README.md)
removed the same 4096 copies and 18.9% of setter copy bytes as the manual
field commands. It did not establish a throughput gain: M14 versus the
original API on U13 was −0.01% (95% interval −0.53% to +0.46%). It trailed
the current field-command source by 0.48% and the flat source by 3.29%.
The automatic path still executes 4096 unchanged-title comparisons.
Allocation counts and executable file sizes stayed unchanged. Clean and
edited builds passed the local 1.50 budget. Keep U13 as the default; M14
remains opt-in pending useful performance evidence and broader coverage.

Three new compiler regressions passed, including a loader bounds fault and
rejection of erased base views. Sanitizers covered the HTTP corpus, mutation
trace, renamed fixture, independent byte siblings, empty inputs and heap
fallback. All 57 published example and benchmark inputs preserved frozen
U13 results; M14 changed none of their emitted IR. The compiler-mode suite
passed 16 tests and retained its pre-existing `linked_tasks` native/Rust IR
mismatch, reproduced with the frozen native compiler.

**M15 · Unchanged byte fields on writeback, 1 January 2027.**
`CLUST_PURO_MODELS=15` includes M14 and [proves](../compiler/src/puro/puro_roundtrip.cl)
that a byte snapshot returns to the same field of the same indexed row.
The proof checks the store, vector, key, constant offset, model and field.
It rejects intervening writes to the key or bytes, unknown calls and
control-flow joins. Only a proven call uses the specialized update. A
capacity guard retains the original setter for empty, scoped or spare
buffers. The ordinary update remains available for renames.

The [Todo study](../performance/results/2027-01-01/todo-writeback/README.md)
kept the original API and removed all 4096 redundant title comparisons.
The mixed trace dropped from 968 to 259 comparisons, matching the 709
flag updates. M15 retained M14's 1,074,932 copied bytes and 33 allocations.
Two 480-round replays measured +0.50% and +0.63% throughput over M14
(paired 95% intervals +0.21% to +0.88% and +0.30% to +0.97%). Both
estimates against the current field commands were −0.14%, with both
intervals including zero. The gap to flat fell from 2.84% to 2.17% in
the rotating run and from 3.38% to 2.68% with all launch orders. The
latter interval extends to a 3.06% gap. Keep U13 as the native default.

Both new regressions and sanitizer replays passed. The 57 published
inputs retained their U13 and M14 output and diagnostics against the
frozen compiler. M15 changed none of those results. The compiler-mode
suite passed 18 of 19 tests with the existing `linked_tasks` mismatch.

**Default verification on Darwin arm64.** The clean release build reproduced
the archived U13 LLVM IR with the selector unset for both Todo sources
and both five-workload modules. Explicit levels 0, 10 and 13 also matched
their archived controls. Each Todo binary reproduced all 20,992 responses
byte for byte. Each workload module matched 1,040 oracle cases. The
self-compiled native driver emitted identical IR for the collection API.
These are correctness checks on the promoted build. Throughput figures
above come from the earlier timed runs.

## Native default, 28 December 2026

Native application emission now uses **A8.4 with PURO**. This supersedes the earlier opt-in decisions below. The historical [A8.4 measurements](../performance/results/2026-12-28/reuse/README.md) predate promotion. Their PURO control is the earlier pipeline. Compiler bootstrap policy and P14 are unchanged.

- The native [selector](../compiler/io.c) treats an absent or empty `CLUST_SEMANTIC` as `a8.4`. Debug and release builds both use the same selection. The proof and arithmetic requirements for individual optimizations still apply.
- [LIRA, SEAL and ARCO](semantic-planning.md#lira-seal-and-arco) share the work with COLI and PURO. LIRA proposes computations. COLI validates the source. SEAL rechecks each proposal on the current graph. ARCO prices legal schedules and can share identical typed reductions.
- Use `CLUST_SEMANTIC=off` to retain the previous PURO configuration. `--coli-only` skips both planning layers. `--by-rust-compile` continues to use the Rust reference implementation.
- Cross-build LIRA reuse still requires an explicit `CLUST_SEMANTIC_CACHE` directory. The [edit study](../performance/results/2026-12-28/reuse/README.md#reuse-across-edits) measured a 1.2% median increase in checked emission time. A service offer still requires a compatible host contract.

The [mode tests](../cli/tests/compiler_modes.rs) compare the shared PURO configuration against Rust and implicit A8.4 against explicit A8.4. The [command tests](../cli/tests/commands/semantic.rs) exercise debug and release emission, builds, execution and control overrides. The promotion replay matched all 86 [inventory programs](../performance/results/2026-12-28/reuse/parity.json) against the explicit A8.4 results and reproduced the earlier default under `off`. Two programs changed LLVM IR relative to the old default. The dot product retained its checked fault and wrapping result. The standalone Todo replay matched all 10,496 CRUD and 98,832 steady responses. With the selector unset, both the release CLI and the rebuilt compiler reproduced all 220,991,966 bytes of the [A8.4 compiler IR](../performance/results/2026-12-28/reuse/bootstrap.json) and all 14 additional modules.

## Compiler default, 18 December 2026

The [Clust compiler](../compiler/README.md) is the default for application syntax, checking, LLVM emission, builds and runs. It verifies ownership and lifetimes with COLI and enables PURO in both debug and release builds. The [Rust implementation](../compiler/rust/) remains the bootstrap compiler, a reference for comparisons, the language server's analysis engine and an explicit fallback. The default continuation runtime uses Rust. The [Clust implementation](#system-subset-and-runtime-port) is opt-in. See the [CLI guide](cli.md#commands) for compiler selection and the [architecture](architecture.md#current-implementation) for the phase boundaries.

There are two separate optimization decisions.

- **Building the compiler** uses the direct configuration from the [Todo comparison](../performance/results/2026-12-17/puro-compiler/todo-p14/README.md#what-p14-can-change). Rounded P8 buffer sizing, restricted P9 early release, P10 sharing of identical physical MIR and P11 reuse of verified planning inputs target the compiler's own memory and work. P13 evaluated combinations offline. The normal command has no P14 profiling or ranking step. Layout-dependent rewrites require a [reviewed compiler module](../compiler/bootstrap/README.md). If its hash changes, the build warns and keeps P8 and P9. Check the actual configuration with `clust --version`.
- **Building an application** uses verified PURO transformations by default. `--coli-only` skips application planning. It keeps type checking, COLI, MIR validation, ABI lowering and Clang optimization. `--by-rust-compile` selects the Rust compiler independently. Only the Rust implementation can fall back to generated Rust. A rejected PURO proposal can still retry baseline LLVM within the selected compiler.

The [C1–C8 evidence](#compiler-in-clust-experiment) documents the port and its fixed point on macOS ARM64. C9 remains open. The first comparison recorded 85 passes, ten regressions and six inconclusive results across 101 successful LLVM emissions against the matched Rust compiler. The [P7–P14 measurements](#compiler-workload-research-1718-december-2026) describe the original experimental builds. Their timings do not establish parity for every workload or for a fresh checkout.

### Promotion checks

The [self-build procedure](../compiler/README.md#rebuild-the-compiler-with-clust) compiled the grouped source package, linked a standalone compiler and used it to emit the same package again on macOS ARM64. The two emissions matched byte for byte. This compares the Clust compiler's output across generations. Cargo still uses the Rust bootstrap to build the distributed CLI.

For each of the 55 entry points in `examples/*/main.cl` and `performance/bench/*.cl`, compare `emit-llvm --release` with and without `--by-rust-compile`, then repeat with `--coli-only`. Exit status, stdout and stderr agreed in all 110 comparisons. In each mode 51 programs emitted identical LLVM IR and four produced the same unsupported-operation diagnostic. See the [fallback examples](../examples/README.md#compiler-coverage). This check covers emission only. [CLI tests](../cli/tests/compiler_modes.rs) also exercise command routing and optimizer selection.

The port also checks inferred ownership for callbacks passed to `weak.with`. A callback that consumes the target fails with `E0404`. Two [field packing regressions](../cli/tests/commands/puro_regions.rs) cover reading a copied tuple through a by-value call and writing an indexed field across calls. The former preserves the original call ABI. The latter restores only the modified fields.

After these corrections, both the release CLI and the standalone self-built compiler matched the direct P9 + P10 + P11 experimental executable across the 107 frozen inputs and the two assembled programs. Each comparison used `emit-llvm --release` in both optimize and off modes. Per mode 101 LLVM outputs and eight rejection diagnostics matched byte for byte, including exit status. These checks cover compiler behavior. The benchmark timings below still refer to the original binaries.

A second link of the release compiler object with `P10_AUDIT` and `P11_AUDIT` enabled in the C guards checked that both optimizations ran during self-compilation. P10 shared 3,524 of 3,902 graphs. P11 skipped 3,526 of 3,902 constructions in a different pass. These counts overlap. The instrumented driver, release CLI and self-built driver emitted the same LLVM bytes for the same staged input path.

## Research backlog

The [task index](todo/README.md) links each work item to its own file. This record remains authoritative for status, dependencies and adoption. Use the [shared experiment controls](todo/README.md#shared-experiment-controls) and retain negative results.

| Goal | Current status | Related work |
| --- | --- | --- |
| [Complete native backend coverage](todo/native-backend-coverage.md) | Partial. [File and TCP examples](../examples/README.md#compiler-coverage) require the Clust runtime or Rust fallback. Some CLI cases still require explicit Rust fallback. | [Native checkpoints](#remaining-checkpoints-and-exit-tests) |
| [Rewrite the runtime in Clust](todo/runtime-in-clust.md) | Started in the [system subset plan](#system-subset-and-runtime-port). Rust remains the reference and default. | [Runtime and service experiments](todo/README.md#runtime-and-service-experiments) |
| [Reduce compiler memory and time](todo/compiler-performance.md) | C9 remains open. The first series and bootstrap measurements are recorded below. | [Compiler experiments](todo/README.md#compiler-optimization-research) and [ownership controls](todo/README.md#c9-ownership-and-lifetime-questions) |
| [Extend COLI coverage](todo/coli-local-aliases.md) | [Default through step 13](#default-coli-application-semantics). Open cases include displaced fields, aliases retained across loop iterations and finer access through helpers. | [Compatibility checks](todo/coli-local-aliases.md#compatibility-contract) and [limits](#concurrent-linked-children-in-one-parent-frame) |

The six compiler optimization studies remain open. [P12](todo/p12-llvm-output.md) stays deferred. [P14](todo/p14-plan-selection.md) stays offline. [P6](todo/learned-ranking.md) is optional after deterministic planning meets the budget. The [PURO hypotheses](todo/README.md#puro-hypotheses-and-controls), [language proposals](todo/README.md#language-work-and-open-proposals) and [library migration tasks](todo/README.md#standard-library-migration) preserve the distinction between experiments and approved changes.

## PURO async runtime and scheduling

The first experiments target the single-owner Todo service on Darwin arm64. The host owns the
socket and the memory-store transition. Clust generates the synchronous HTTP and JSON handlers.
Keep that boundary visible when measuring an optimization. Neither a CPU-only yield loop nor
the hosted ARM64 JSON codec is an end-to-end scheduler control.

**R345c is the default for the native PURO Todo server.** It builds on R2 with
verified local completion, compact send storage and I/O-aware adaptive scheduling.
Build with `TODO_RUNTIME_STAGE=r2` for the previous baseline. The COLI adapter and
the general-purpose continuation scheduler retain their existing defaults.

| Stage | Work and evidence required | Status |
| --- | --- | --- |
| R0 | Freeze the original server. Verify a standalone assembly event loop, HTTP framing, CRUD, output bytes and partial transfers. Compare each subsequent change with its predecessor, Tokio/Hyper/Serde and the standalone server. | Implemented and measured on Unix streams. |
| R1 | Establish nonblocking mode once for a proven socket lifetime. Preserve setup on unknown descriptors and after reuse. Confirm cancellation, short I/O, file and readiness behavior. | Implemented for PURO-owned streams. Other callers retain the default. |
| R2 | Continue directly after a completed, local map operation. Preserve real waits, fairness, explicit yields, cancellation and pending database operations. Measure both latency and slot contention. | Implemented in the in-memory PURO adapter only. |
| R2b | Reuse the terminal send completion phase for a bounded continuation. Check empty sends, partial transfers and error recovery. | Experimental only. The short sweep regressed at 16 and 64 streams. |
| R3 | Carry verified MIR suspension and ownership facts across the native I/O ABI. Use PURO to select eligible resumptions, expose decisions and retain an unoptimized fallback. Check identical cleanup and fault edges. | R345c gates one verified send-to-receive transition on load. Standalone R3 increased p99 by 16.5% at 64 streams. General task I/O edges remain open. |
| R4 | Specialize frame and buffer reuse for completed transfers. Compare allocation counts, retained bytes, backpressure and fairness with partial transfers and slow peers. | R345c uses compact storage for verified PURO sends. This saves one allocation per send even when completion is queued. |
| R5 | Compare bounded ready batches and worker wakeups on timer, mixed CPU and I/O loads. Require no lost wakeups, no starvation and no unproved movement of pinned resources. | The fixed 16-phase and unconditional wake policies remain opt-in. The short batch regresses at 64 streams. Worker signaling improves mixed dispatch with a timer tradeoff. |
| R3 + R4 | Combine verified local completion and compact send storage. Preserve the ordinary queued path for ineligible edges. | Measured. Single-write continuation allocations fall from three to one. The fixed combination regresses p99 at 64 streams. |
| Adaptive R5 | Compare ready-queue hysteresis and gated worker signals. Feed the current budget back to the send policy. Repeat under changing load. | R345c accounts for outstanding I/O. It gains 34.3% at 16 streams and 4.4% across the ramp versus R2. The queue-only variants remain experimental. Continue transport validation under R6. [Combined results](../performance/results/2026-12-25/async-combined/README.md). |
| R6 | Repeat on loopback TCP, with and without PostgreSQL, then Linux epoll and a permitted io_uring host. Measure one and multiple owners independently before generalizing. | Partial. The Darwin kqueue tests with one and four processes compared R4 with R2 on Unix streams. Repeat with R345c. TCP bind and PostgreSQL shared memory were denied. Linux epoll and io_uring require another host. |

### Why R345c

The [paired measurements](../performance/results/2026-12-25/async-combined/README.md)
favored R345c across changes in load. On a single Darwin ARM64 owner with in-memory
storage and preconnected Unix streams, R345c gained 34.3% over R2 at 16 streams and
6.8% in the long 1,024-stream run. The latter gain over fixed R3 + R4 was uncertain
at 2.0% with a 95% interval from −3.2% to +3.3%.

The clearest difference between adaptive policies appeared after the peak. With 16
active clients and 1,008 idle sockets, the queue-only policy chose short turns and
fell to 297,330 requests/s. Counting outstanding I/O kept longer turns while still
queuing the next receive. R345c recovered to 434,868 requests/s, close to R2 at
433,064. See the [five load levels](../performance/results/2026-12-25/async-combined/README.md#what-changed-when-the-workload-varied).

The [mixed worker probe](../performance/results/2026-12-25/async-combined/README.md#storage-and-mixed-scheduling)
showed a tradeoff when the owner could sleep. Worker dispatch p99 fell from 2,237 to
25.9 µs while timer lateness p99 rose from 55.5 to 71.2 µs. The HTTP workload
submitted no worker jobs. Keep these timing results separate from the server rates.

### Validation protocol

On Darwin ARM64 the release server built with an unset `TODO_RUNTIME_STAGE` was
byte-identical to the explicit `r345c` build and differed from `r2`. The default
passed the 1,024-socket-pair test. The [build checks](../performance/todo/README.md#verify-the-native-puro-default)
also verify that COLI keeps the standard policy.

Use paired rotating rounds, an untimed warm-up, checked responses, common compiler and client,
matched connection counts and fixed work per sample. Report throughput, p50, p99, CPU and peak RSS.
Include a single connection, moderate concurrency and 1,024 concurrent streams. Repeat the latter
with longer samples. Report regressions and keep any workload-specific choice scoped to its proof.
Do not trade observable ordering, safety or cancellation semantics for speed.

[Runtime contracts](runtime-optimizations.md#puro-service-plans) · [R0 through R2b](../performance/results/2026-12-25/async-runtime/README.md) · [R3 through R6](../performance/results/2026-12-25/async-next/README.md) · [R345c reproduction](../performance/todo/README.md#combined-r3-and-r4-with-adaptive-r5)

### R7 through R13 specialization study

Use branch `compiler/puro-specializations` and the R345c behavior at `c9b0004` as
the reference. Keep the existing default while evaluating independent changes.
Compare each candidate to its actual parent, R345c, Hyper and the standalone
Darwin ARM64 server. Rotate executables, discard warm-up, check every response,
and record throughput, p99, CPU and peak RSS. Repeat outside HTTP with a binary
stream protocol. Distinguish compiler features, reusable runtime facilities and
application-specific choices. Report mixed or inconclusive results for review.

| Stage | Candidate | Independent check |
| --- | --- | --- |
| R7 | Borrow read-only input for synchronous native exports. Emit replies into caller storage. | Byte transforms in Clust, including empty input and a failing ABI check |
| R8 | Replace callback chains with a typed per-stream state machine for synchronous handlers. | Binary records with a separate Clust handler |
| R9 | Fuse bounded immediate work and suspend on real backpressure. | Partial send, split read and pipelined input |
| R10 | Co-locate state and bounded buffers under one owner. | Sparse and dense live sets |
| R11 | Index stable connection slots and keep read filters armed. | Blocked writers, peer closure and readiness rearming |
| R12 | Choose a dense key layout with sparse fallback and avoid unnecessary copies. | Dense and sparse non-HTTP key sets |
| R13 | Specialize byte scanning and native code generation on ARM64. | Compare scalar and vector scans across alignment and length boundaries |

#### Decisions on 26 December 2026

[Results, including each intermediate control](../performance/results/2026-12-26/stream-specializations/README.md) · [Raw long run](../performance/results/2026-12-26/stream-specializations/r13-final.json) · [Reproduction](../performance/specializations/README.md) · [Runtime contract](runtime-optimizations.md#bounded-request-and-reply-streams)

R345c remains the default. All seven trials ran on Darwin arm64. The strongest
transferable combination for the tested request/reply workloads is R7 + R8 +
R9 + R11. At 1,024 preconnected Unix streams it reached 898,105 HTTP requests/s
and 1,096,734 binary records/s. The long paired gains over R345c were 43.64%
and 38.10%. The HTTP interval against the handwritten ARM64 server includes
parity. R12 reached 960,052 HTTP requests/s by changing the in-memory store.
The compiler does not select these service implementations automatically.

| Stage | Disposition | Evidence and remaining work |
| --- | --- | --- |
| R7 | Keep the read-only export capability | Both protocols improved. The caller must guarantee a stable synchronous loan. The checked append adapter is specific to the response format. |
| R8 | Review as a standalone policy | Separate queue turns cost 13.23% on HTTP against R7 at 1,024 streams. Keep the typed state machine as a prerequisite for R9 and R11. |
| R9 | Keep with R11 only | One bounded fused reply recovers throughput over R8. The R9 combination alone still trails R345c at saturation. |
| R10 | Review | Inline buffers lost 1.93% on HTTP against R9. Exclude from R11 onward. Revisit smaller stream state and idle memory before enabling it. |
| R11 | Retain as an opt-in runtime path | The fixed cohort works on both protocols. A separate send cache on the ordinary driver gained 17.36% on long HTTP and 30.18% on records. Investigate the 3.65% regression after returning to 16 active sockets. |
| R12 | Keep scoped to dense stores | Paired long HTTP gain of 7.55% over R11. Sparse integer operations ran at 0.76× hash map throughput. Require a density or workload justification. |
| R13 | Review | Long HTTP gain of 1.25% spans zero. Binary throughput fell 1.06%. Separate the NEON scan from CPU targeting and retest on other record sizes. |

Before wider promotion, validate TCP and PostgreSQL, cancellation under real
application suspension, Linux readiness backends and multiple owners. A future
compiler selection rule needs to prove the handler is bounded, synchronous and
unable to retain its input or output. The current service interface and explicit
build choices restrict this experiment to that subset.

## Semantic planning

The [design](semantic-planning.md) separates recovery of the logical computation from choosing its algorithm and physical representation. The S series starts on verified MIR. Retain the standard checked PURO T1–T4 configuration at `8eb6aeb` as the control. These experiments preceded [A8.4 promotion](#native-default-28-december-2026). Use the explicit S selectors to reproduce their compiler choices.

| Stage | Experiment and exit test | Status |
| --- | --- | --- |
| S0 | Extract a bounded operation and obligation index with normal CFG cycles. Verify unchanged IR and source rejection. | Implemented on verified MIR. [Measurements](../performance/results/2026-12-26/semantic/s0.csv). |
| S1 | Infer independent byte recurrences, prove induction and checked prefixes, test changed coefficients and observable intermediate states. | Implemented for a closed copied byte column and weighted fold. Portable 16-lane plan. [Measurements](../performance/results/2026-12-26/semantic/s1.csv). |
| S2 | Recover record predicates across helpers. Preserve delimiters, unmatched tails and all validation effects. | Implemented for a proved first-byte search, literal predicate and borrowed range. Noisy input remains a separate control. [Measurements](../performance/results/2026-12-26/semantic/s2.csv). |
| S3 | Select vector reductions from range facts. Check scalar tails, short and long payloads, and target support. | Implemented a checked masked suffix on ARM64. Mixed and long frames benefited, seven-byte frames regressed in this run. [Measurements](../performance/results/2026-12-26/semantic/s3.csv). |
| S4 | Choose a representation from the proven key domain and lifetime. Preserve read-before-write order and failure behavior. | Implemented direct access to an existing closed zero-filled byte table. No change of owner or allocation. The large batch showed no reliable gain. [Measurements](../performance/results/2026-12-26/semantic/s4.csv). |
| S5 | Maintain aggregates across updates in a closed region. Verify initial state, every mutation, aliases and exits. | Implemented a checked sum over a private byte table. Only the separate repeated-query workload qualifies. The five canonical IR outputs are unchanged from S4. [Measurements](../performance/results/2026-12-26/semantic/s5.csv). |
| S6 | Compare compatible algorithms, layouts and schedules within a deterministic budget. Verify fallback and explain rejected choices. | Implemented bounded schedule selection for weighted byte folds, including a forced portable mode and a separate short-message path. General algorithm and layout search remains open. [Measurements](../performance/results/2026-12-26/semantic/s6.csv). |

At each stage run [the five-kernel comparison](../performance/universality/README.md#semantic-planning) against the frozen PURO, Rust, C++ and handwritten ARM64. Record paired changes, changed input distributions, output equivalence and regressions. Use the [build budget](#build-time-and-code-size-budget) before promotion. A packed call graph measures traversal only. Measure self-compilation separately. Do not change defaults based on manual IR experiments.

### S0–S6 findings and next gate

The [seven comparisons](../performance/results/2026-12-26/semantic/README.md) support retaining the recurrence, record search and sum experiments behind the selector. The primary S6 gains relative to T1–T4 were 30.86× for World, 3.01× for Log and 1.10× for mixed MQ. Keep the negative short-message, KV and graph observations. The repeated-query optimization needs its own case because the canonical table workload has no repeated sum. None of the 64 accepted programs in the separate 68-input replay changed IR.

1. Broaden recognition using equivalent loop forms and new applications held out of rule design. Reject added intermediate observations, changed fault order and unproved alias relationships. Require a second independent implementation of each eligible computation.
2. Extract provisional computations after structural MIR validation. Track required alias, escape, initialization and lifetime facts explicitly. Discard invalidated summaries after COLI and compare acceptance and diagnostics on both paths. Keep COLI authoritative.
3. Recheck mixed and very short inputs, cold paths and code placement. Investigate representation changes for private tables and traversal separately. Retain the original dense-table allocation until failure behavior can be preserved.
4. Review the changed bootstrap module independently. Keep the protected P8 and P9 fallback until layout-dependent transformations are revalidated. Complete clean and incremental build budgets and memory tests before considering a default change.

### Generalizing semantic planning before COLI

Use `15be012` as the S6 reference and the preceding PURO configuration at `8eb6aeb` as a control. The earlier native selectors below are cumulative. Preserve the verified fallback and the old selectors. Keep the semantic plan independent of source identifiers, instruction numbering and workload tags.

| Stage | Implementation and exit criteria | Status |
| --- | --- | --- |
| U0 | Collect conditional operations on structurally validated MIR before return, write and loan inference. Reconcile them after COLI and before lowering. Test rejected sources and compare the five S6 outputs. | Implemented. The canonical and alternate modules both match their frozen S6 counterpart byte for byte. All 68 program outcomes and diagnostics agree with PURO. [Canonical](../performance/results/2026-12-26/universal/u0.csv) · [Alternate](../performance/results/2026-12-26/universal/alt-u0.csv) |
| U1 | Track typed values through copies, arithmetic and loop back edges. Infer byte reductions across equivalent loop forms. Reject skipped elements, side effects and partial sums. | Implemented for a complete sum over one immutable byte array. The alternate MQ program reaches the existing vector schedule. 528 standalone results matched. [Canonical](../performance/results/2026-12-26/universal/u1.csv) · [Alternate](../performance/results/2026-12-26/universal/alt-u1.csv) |
| U2 | Use the same value analysis for independent updates and weighted sums. Vary temporary bindings, operand order, induction updates and trip counts. Preserve guards, allocation and cleanup. | Implemented for the two inner transitions of a bounded copied-column recurrence. Both World sources select the same schedule. Added tests for extra writes and changed observations. [Canonical](../performance/results/2026-12-26/universal/u2.csv) · [Alternate](../performance/results/2026-12-26/universal/alt-u2.csv) |
| U3 | Compose proven observations across bounded helper calls and reuse them at table updates. Validate callees after ownership feedback and reject mutations, escapes, recursion and unknown effects. | Implemented for up to four transparent helper calls. The alternate Log predicate and a forwarded table sum select their proven plans. Cycles, deeper chains and modified callees fall back. [Canonical](../performance/results/2026-12-26/universal/u3.csv) · [Alternate](../performance/results/2026-12-26/universal/alt-u3.csv) |

At each stage check the five canonical workloads and five input variations against PURO, S6, Rust, C++ and handwritten ARM64. Compare different programs implementing the same specification separately. Record rule coverage as well as time. Keep changes experimental until independently validated across applications.

#### U0–U3 findings and next gate

The [eight comparisons](../performance/results/2026-12-26/universal/README.md) establish wider recognition on deliberately changed programs. All four original application modules are byte-identical to S6. On the equivalent module, U3 throughput relative to the S6 compiler on that same source was 3.36× for MQ, 2.99× for Log and 30.07× for World. The 68-source replay found no additional IR changes. Keep the selector opt-in and retain the standard PURO default.

1. Test independently authored programs. Report how many candidates survive each phase, including applications with no useful pattern. Preserve the short-frame control and measure graph traversal and KV separately.
2. Generalize typed transitions to more element types and loops with separate induction and observation phases. Track pending range, effect, alias and lifetime conditions per region and recompute only invalidated dependencies. Keep source diagnostics independent of the selected plan.
3. Investigate peak RSS during LLVM emission for the compiler itself. In three runs per mode U3 reached a median of 2,571 MiB against 2,397 MiB for the branch default. One U3 run was close to the default. Check allocator behavior and the lifetime of analysis state before assigning a cause. Restore extra bootstrap specializations only after reviewing their layout assumptions on the changed module.

### Typed symbolic analysis

Keep the U3 release and both earlier controls frozen. The V stages are cumulative, opt-in and limited to checked native emission. Analyze structurally valid MIR before contract inference. Rebind the evidence after COLI and reject any unsupported layout, alias or effect. Each stage needs an executable positive case and counterexamples as well as both five-workload comparisons. The [design](semantic-planning.md#typed-symbolic-analysis) describes the proof boundaries.

| Stage | Implementation and exit criteria | Status |
| --- | --- | --- |
| V0 | Relate an index to a stable `Array<T>` length independently of element type. Preserve the typed loan and remove only a proved read check. Reject stale index values and mismatched roots. | Implemented for read-only native arrays. The typed example proves three reads. Signed, floating-point, boolean and generic values keep their original operations. [Canonical](../performance/results/2026-12-26/symbolic/v0.csv) · [Alternate](../performance/results/2026-12-26/symbolic/alt-v0.csv) |
| V1 | Identify nested fields by a typed root and exact projections. Handle arrays in aggregates and arrays of records. Reject sibling fields, indirect projections and mutable aliases. | Implemented for direct paths through immutable fields. The fourth typed read uses a two-field descriptor. A sibling descriptor fails the identity test. [Canonical](../performance/results/2026-12-26/symbolic/v1.csv) · [Alternate](../performance/results/2026-12-26/symbolic/alt-v1.csv) |
| V2 | Prove affine ranges across branches, joins, nested loops, non-unit strides and early exits. Check every incoming path. Keep arithmetic faults and unproved tails. | Implemented for checked offsets on a fixed live index. Eight reads pass on the typed example. Both MQ headers now have two proved reads. An uncovered arm or stale index keeps the check. [Canonical](../performance/results/2026-12-26/symbolic/v2.csv) · [Alternate](../performance/results/2026-12-26/symbolic/alt-v2.csv) |
| V3 | Use the typed observations to prove wider integer reductions, including fields of array elements. Emit a bounded fast loop and retain original checked execution on guard failure. | Implemented for closed sums of unsigned leaves through 32 bits into `u64`. Both a plain word and a nested record field pass. Lowered guard thresholds exercise fallback. No additional transformation appeared on the five original exports. [Canonical](../performance/results/2026-12-26/symbolic/v3.csv) · [Alternate](../performance/results/2026-12-26/symbolic/alt-v3.csv) |

#### V0–V3 findings and next gate

All [eight comparisons](../performance/results/2026-12-26/symbolic/README.md) include checked PURO, S6, U3, Rust, C++ and handwritten ARM64. The release compiler and a compiler rebuilt from the V3 emission reproduced all measured application modules. Of 68 ordinary programs, two changed IR and both passed differential execution. Acceptance and diagnostics matched PURO throughout. The short-frame MQ result held at 1.053× U3 in 30 paired rounds. The main MQ and graph differences did not persist. Keep PURO as the default. V3 remains experimental given the process-to-process variation in the typed study.

The [A checkpoints](#lira-seal-and-arco) take up the following questions raised by V3. A1–A3 address restricted cases. The [A4–A6 studies](../performance/results/2026-12-27/advance/README.md) extend coverage. The [A7 review](../performance/results/2026-12-28/review/README.md) records the release evidence and the decision for each rule.

1. Estimate the cost of a reduction using stride, the number of fields actually read, loop length and code growth. Check different process layouts and sizes before preferring a guarded sum over V2.
2. Generalize the single-index relation to separate induction variables and correlated lengths. Track writes, alias sets and invalidation per path before considering mutable descriptors. Keep checked overflow, order of effects and termination explicit.
3. Extend the independent corpus with generic records, tagged layouts and resource-owning elements. Measure coverage and rejection reasons. Recheck compiler RSS and review the pinned bootstrap layouts separately.

### LIRA, SEAL and ARCO

This track builds on the frozen V3 release. A8.4 is the native default. Preserve all earlier selectors, the preceding PURO output under `off`, COLI diagnostics, arithmetic faults and cleanup. Each stage requires a positive example, counterexamples and paired checked measurements for both source forms of all five workloads against frozen PURO, S6, U3, V3, Rust, C++ and handwritten ARM64. Record coverage separately from timing. Use the [design](semantic-planning.md#lira-seal-and-arco) for phase responsibilities.

| Selector | Implementation and exit criteria | Status |
| --- | --- | --- |
| A0 | Give LIRA, SEAL and ARCO separate entry points and diagnostics. Pass proposals across COLI without carrying block identities. Require byte-identical application IR to V3 and discard all rejected plans. | Implemented and measured · [primary](../performance/results/2026-12-27/architecture/a0.csv) · [alternate](../performance/results/2026-12-27/architecture/alt-a0.csv) |
| A1 | Let LIRA describe a checked sum of two live indices and a constant offset. SEAL must rebind the operands on every incoming path. Check changed indices, overflow and unguarded branches. | Implemented and measured · [primary](../performance/results/2026-12-27/architecture/a1.csv) · [alternate](../performance/results/2026-12-27/architecture/alt-a1.csv) |
| A2 | Distinguish a private mutable array from a read-only input. Retain the read proof across unrelated operations only when SEAL can establish isolation. Reject open aliases, writes to the source and uncertain effects. | Implemented and measured · [primary](../performance/results/2026-12-27/architecture/a2.csv) · [alternate](../performance/results/2026-12-27/architecture/alt-a2.csv) |
| A3 | Compare guarded narrow and wide reduction schedules in ARCO. Limit narrowing to proved layouts and lengths. Run boundary, cost, replay and compiler bootstrap checks before considering promotion. | Implemented and measured · [primary](../performance/results/2026-12-27/architecture/a3.csv) · [alternate](../performance/results/2026-12-27/architecture/alt-a3.csv) |

The [A0–A3 measurements](../performance/results/2026-12-27/architecture/README.md) include all five workloads after every checkpoint. A0 and A1 preserve the V3 modules. A2 proves four KV reads across private table updates. The main KV input gains 23.5% over V3 at A2 and 23.7% at A3. The 30-pair repeat finds a 24.2% gain on that input and no clear gain on the larger one. A3 changes neither five-kernel module relative to A2. Its separate word reduction reaches 2.95× A2 at 65,537 words and loses throughput for short inputs. The compiler graph remains behind PURO in the final primary run.

Keep A3 opt-in. The [release replay](../performance/results/2026-12-27/architecture/architecture-checks.json), [ordinary source comparison](../performance/results/2026-12-27/architecture/architecture-parity.json) and [self-compilation check](../performance/results/2026-12-27/architecture/architecture-self.json) cover different obligations. Keep the existing bootstrap review gate for rounded P8, P10 and P11.

#### Related bounds, helper effects and representation choices

The [A4–A6 series](../performance/results/2026-12-27/advance/README.md) continues from F3. Each stage retains A3 as a control, replays both source forms of all five workloads, then runs the Todo and record comparisons. All three are opt-in. The [implementation notes](semantic-planning.md#a4-related-lengths-and-strides) describe legality and budgets.

| Selector | Implementation and evidence | Status |
| --- | --- | --- |
| A4 · LIRA | Track two scaled captures and sufficient length relations. Verify each incoming path and preserve the original checked arithmetic. The paired and equal-length examples acquire three read proofs. | Implemented and measured · [primary](../performance/results/2026-12-27/advance/a4.csv) · [alternate](../performance/results/2026-12-27/advance/alt-a4.csv) · [Todo](../performance/results/2026-12-27/advance/a4-http.csv) |
| A5 · SEAL | Derive bounded direct-call summaries. Rebind the actual receiver and separate private writes and independent fields. Three reads survive closed helpers. Unknown calls, overlapping fields and returned views stay barriers. | Implemented and measured · [primary](../performance/results/2026-12-27/advance/a5.csv) · [alternate](../performance/results/2026-12-27/advance/alt-a5.csv) · [Todo](../performance/results/2026-12-27/advance/a5-http.csv) |
| A6 · ARCO | Price code growth separately from dispatch. Test static, dynamic and mixed lengths. Compact proved private indices to 32-bit payloads while retaining 64-bit allocation sizes. Compare visits, cleanup and allocation failures on sparse, dense, cyclic and malformed graphs. | Implemented and measured · [primary](../performance/results/2026-12-27/advance/a6.csv) · [alternate](../performance/results/2026-12-27/advance/alt-a6.csv) · [Todo](../performance/results/2026-12-27/advance/a6-http.csv) |
| A7 · Release review | Replay independent applications, collect clean and incremental build time and peak RSS, review the bootstrap optimizations and decide eligibility separately for each rule. Reproduce the compiler module and publish repeated measurements and regressions before changing defaults. | Reviewed and measured on Darwin ARM64 · opt-in `a7` · [decisions](../performance/results/2026-12-28/review/README.md#release-decision) · [primary](../performance/results/2026-12-28/review/a7.csv) · [alternate](../performance/results/2026-12-28/review/alt-a7.csv) · [Todo](../performance/results/2026-12-28/review/a7-http.csv) |

A4 and A5 retain both F3 CPU objects. A6 changes the graph representation on both sources. All three preserve the F3 handler code at the same source path. See the [focused checks](../performance/results/2026-12-27/advance/checks.json), [standalone Todo comparison](../performance/results/2026-12-27/advance/replay.csv) and [compiler cost](../performance/results/2026-12-27/advance/cost.csv). Continue to use the existing PURO default.

The [A7 selector](semantic-planning.md#a7-release-review) retains the A4 and A5 proofs, keeps eight-byte indices, and suppresses the extra word-sum loop only for known callers below 16 words. A7 matches both F3 CPU objects. The small primary graph loses 2.10% throughput against A6 in this run. The five larger shapes motivated the decision to keep the wide queue. A7 and A6 have identical HTTP and record executables. Paired CRUD throughput differs by +0.58% [-0.15%, +2.06%] across 22 rounds. The +57.07% gain against PURO includes the earlier service work.

The [application review](../performance/results/2026-12-28/review/validation.json) preserved acceptance and diagnostics on 86 programs including four expected rejections. Four additional programs passed independent output checks. The [build study](../performance/results/2026-12-28/review/builds.csv) includes 738 builds across the five operations and the standalone Todo app. Clust re-emits complete modules after an edit. Rust can reuse incremental state. Keep compilation and [runtime results](../performance/results/2026-12-28/review/README.md#five-workloads) separate.

The [rebuilt compiler](../performance/results/2026-12-28/review/bootstrap.json) reproduced the complete 218,505,173-byte A7 IR and nine smaller modules. Keep P8+P9. The old P10 cleanup target is absent and the P11 call signature has changed. A7 does not promote any rule to the default. Further review should address the small compiler graph, variable results for short helper calls, the extra build cost of ClustWorld and the open service checks below. The [source edits](../performance/results/2026-12-28/review/edits.json) also expose a coverage gap. Adding one to the final result prevents the World and Log specializations. Investigate matching the loop independently while retaining the final checked addition and its failure path.

#### A8 · Independent computation fragments

The [A7 edit test](../performance/results/2026-12-28/review/edits.json) exposed a false negative. Adding checked arithmetic after an otherwise identical loop prevented both the record count and the weighted fold. The goal is to select a schedule for the work between two MIR boundaries independently of the expression that consumes its result. The earlier PURO configuration remains available under `CLUST_SEMANTIC=off`.

| Checkpoint | Scope and exit tests | Status |
| --- | --- | --- |
| A8.1 · One fragment and its continuation | LIRA discovers a normal region. SEAL rebinds its entrance and exit, checks definitions that can reach the continuation and rejects observations of discarded state. ARCO keeps the existing guards and schedules. Exercise record scans, weighted folds and typed sums with independent scalar setup, postprocessing, faults and counterexamples. | Implemented and measured on Darwin ARM64 · opt-in `a8` · [contract](semantic-planning.md#a8-independent-computation-fragments) · [results](../performance/results/2026-12-28/fragments/README.md) |
| A8.2 · More entry paths and outputs | Identify inner preheaders without walking from the function entry. Validate dominating definitions and actual loans at joins. Materialize additional loop-carried values only when the chosen schedule can reconstruct them. Test early returns, conditionally executed loops, aliases and induction variables. | Implemented and measured on Darwin ARM64 · opt-in `a8.2` · [contract](semantic-planning.md#a82-internal-entries-and-additional-outputs) · [results](../performance/results/2026-12-28/entries/README.md) |
| A8.3 · Composition | Select non-overlapping regions with independent continuation points and LLVM names. Preserve control dependencies, exception order and cleanup between regions. Compare two loops in one function, alternative paths and overlapping candidates. | Implemented and measured on Darwin ARM64 · opt-in `a8.3` · [contract](semantic-planning.md#a83-composing-disjoint-regions) · [results](../performance/results/2026-12-28/composition/README.md) |
| A8.4 · Reuse and cost | Reuse conditional summaries across edits with explicit invalidation for control flow, types, helper effects, target and ABI changes. Reprove against each rebuilt graph. Price code growth and recheck graph workloads. | Implemented and measured on Darwin ARM64 · [native default](#native-default-28-december-2026) · optional cache · [contract](semantic-planning.md#a84-reusing-conditional-summaries-and-pricing-code-growth) · [results](../performance/results/2026-12-28/reuse/README.md) |

After each implemented checkpoint repeat both variants of the five workloads, in-memory Todo HTTP, binary service and standalone replay. Compare against A7, PURO, COLI-only where available, Rust, C++ where available and handwritten ARM64. Record execution time, throughput, latency, runtime RSS, checked emission and native build time and peak RSS for both clean and edited inputs. Include a separate measurement of the actual edited programs. Treat identical control code as evidence of parity.

The [A8.1 edit rotation](../performance/results/2026-12-28/fragments/edits.csv) recovers the weighted fold at 31.16× A7 throughput and the record count at 3.03×. The [edited builds](../performance/results/2026-12-28/fragments/builds.csv) cost 6.27 ms and 2.70 ms more by differences of medians. A8 matches the A7 CPU objects on the two unchanged source forms and the A7 HTTP and framed executables. At 1,024 connections [Todo](../performance/results/2026-12-28/fragments/a8-http.csv) served 990,503 CRUD requests/s with p99 of 1.099 ms and peak server RSS of 13.80 MiB.

Keep A8 experimental. The edited graph lost 12.20% throughput in its original link order. The [repeat](../performance/results/2026-12-28/fragments/README.md#graph-layout-check) shows identical graph instructions and no clear loss when the graph links first. Include both orders in future comparisons. The full compiler emitted matching A7 and A8 IR, with median checked emission of 21.344 s and 21.331 s and median peak RSS of 2,655.61 and 2,656.75 MiB respectively.

The [A8.2 guarded variants](../performance/results/2026-12-28/entries/guard.csv) return early on singleton inputs and expose the final loop counters. They recover 30.66× A8.1 throughput on ClustWorld and 2.96× on ClustLog. The [native object builds](../performance/results/2026-12-28/entries/README.md#cost-of-compiling-the-guarded-functions) cost an additional 5.62 ms / 1.50 MiB and 1.27 ms / 0.11 MiB respectively. The separate [typed sum](../performance/results/2026-12-28/entries/cases.json) reached 1.63×. The two unchanged source forms and the earlier checked edits retain the A8.1 objects. One proved region per function remains the limit.

A8.2 retains the A8.1 HTTP and binary executables. At 1,024 connections [in-memory Todo](../performance/results/2026-12-28/entries/a8.2-http.csv) served 997,336 CRUD requests/s with p99 of 1.060 ms and peak server RSS of 13.81 MiB. The [standalone build](../performance/results/2026-12-28/entries/builds.csv) took 332.25 ms with 60.95 MiB peak RSS. The [compiler](../performance/results/2026-12-28/entries/bootstrap.json) emitted identical IR under A8.2 and A8.1 in 21.262 s and 21.408 s with median peaks of 2,665.69 and 2,682.67 MiB. Keep the new selector experimental.

The [controlled graph check](../performance/results/2026-12-28/entries/README.md#graph-layout-check) uses an identical graph object across selectors. Relative throughput changes from −2.61% with the graph linked first to +3.64% with it linked last. Retain both link orders for A8.3.

A8.3 selects several disjoint regions in one function. In the [two-pass comparison](../performance/results/2026-12-28/composition/paired.csv) ClustWorld reached 9.52× A8.2 throughput and ClustLog reached 1.007× on the original newline-only fixture. A [repeat varying only record separators](../performance/results/2026-12-28/composition/README.md#record-boundaries) found no reliable gain on newlines, 1.51× on alternating separators and 2.47× on semicolons. The [isolated typed example](../performance/results/2026-12-28/composition/cases.json) reached 2.12×. The earlier CPU objects and both service executables match A8.2. The [graph placement check](../performance/results/2026-12-28/composition/README.md#graph-layout-check) again changed sign between link orders. Keep both placements and the cost of the second loop in the A8.4 review.

At 1,024 connections [in-memory Todo](../performance/results/2026-12-28/composition/a8.3-http.csv) served 937,342 CRUD requests/s with p99 of 1.328 ms and peak server RSS of 13.80 MiB. Its [standalone build](../performance/results/2026-12-28/composition/builds.csv) took 354.50 ms with peak RSS of 61.07 MiB. The [compiler](../performance/results/2026-12-28/composition/bootstrap.json) emitted identical IR under A8.3 and A8.2 in 22.148 s and 22.181 s with median peaks of 2,695.14 and 2,694.86 MiB. The rebuilt compiler reproduced its own IR and 14 additional modules. Native PURO remains the default.

A8.4 reuses conditional LIRA summaries, rechecks every proposal on the current graph and limits estimated extra code in ARCO. Across the [five edits](../performance/results/2026-12-28/reuse/README.md#reuse-across-edits) the four unaffected kernels hit every time. The median of the five paired emission-time ratios was 1.012× uncached A8.4. Keep `CLUST_SEMANTIC_CACHE` unset by default. The [six-sum program](../performance/results/2026-12-28/reuse/README.md#repeated-reductions) shares one reduction body. The object shrank from 6,968 to 3,664 bytes and throughput reached 1.73× A8.3 on 65,538 bytes. Short inputs saw no comparable benefit.

Both standard CPU source forms and the two-pass objects match A8.3. The [graph controls](../performance/results/2026-12-28/reuse/README.md#graph-layout-check) found no reliable difference in either link order. [In-memory Todo](../performance/results/2026-12-28/reuse/a8.4-http.csv) served 995,192 CRUD requests/s at 1,024 connections with p99 of 1.067 ms and peak RSS of 13.80 MiB. Both service binaries match A8.3. The [native build comparison](../performance/results/2026-12-28/reuse/builds.csv) includes fresh and edited inputs. A8.4 is now the native default with the cache disabled. Further reuse work should measure the cost of computing dependency keys and writing snapshots separately from discovery.

### Automatic service plans

Take the measured A3 compiler and R345c runtime as the control. The [R12 experiment](../performance/results/2026-12-27/todo/README.md#optional-r12-service) combined several changes. A Clust handler cannot describe I/O, concurrency or storage hidden inside a foreign owner. Export only facts recovered from the actual typed program. Require a host contract for those external properties. Preserve the existing source, checked errors, default behavior and database path.

| Stage | Implementation and acceptance criteria | Status |
| --- | --- | --- |
| F0 | LIRA nominates synchronous byte processing. SEAL checks the post-COLI and physical graphs and enumerates foreign effects. ARCO offers a bounded fused frame owner with indexed readiness. Require matching host callbacks and exercise independent binary records, malformed input, partial input and missing contracts. | Measured, opt-in `f0` |
| F1 | Specialize private integer point lookups. Select a bounded paged prefix with sparse fallback and scope response loans to a single turn. Check the key and result contract, negative keys, sparse input, replacement, deletion and an independent value type. | Measured, opt-in `f1` |
| F2 | Derive direct input loans and destination writes from explicit buffer contracts. Prove that the source stays live, initialization is total and allocation failure and partial output are unobservable or preserved. Retain the checked handler when any proof is missing. | Measured, opt-in `f2` |
| F3 | Price the alternatives under changing load, cancellation, backpressure and sparse keys. Recheck TCP, real database waits and a second target before changing the default host. | Measured on Darwin ARM64. A8.4 includes pricing. Host promotion gates remain open |

For each implemented checkpoint repeat both representations of the five CPU workloads with all previous controls and frozen A3. Run the checked concurrent Todo CRUD sweep, sustained CRUD, reads and a separate binary service. Keep the handwritten R12 configuration as a separate reference. Report results against A3, PURO, COLI-only, Hyper, ARM64 and the Hyper-hosted codec. Separate application-specific effects from compiler and runtime choices.

On 27 December 2026 F0 and F1 ran on the [concurrent service and five application workloads](../performance/results/2026-12-27/services/README.md). At 1,024 preconnected streams, F0 reached 853,704 requests/s on sustained CRUD (+36.21% paired against A3). F1 reached 896,347 (+45.52%). The direct 16-pair repeat measured +5.82% for F1 over F0. The handwritten R12 configuration was still ahead on CRUD. The independent binary checksum gained 37–39% over its queued version. Both sets of five application objects matched A3 exactly.

[F2 direct transfers](semantic-planning.md#f2-direct-byte-transfers) specialize the same source through a second export with one immutable input and up to two bounded output slices. All 16 main rounds at 1,024 streams gave a median of 993,044 CRUD requests/s and 1.091 ms p99. Paired throughput was 9.57% higher than the original F1, 2.45% higher than manual R12 and 12.93% higher than the standalone ARM64 server. Against F1 rebuilt on the current runtime the separate 16-pair repeat measured +8.26% on CRUD and +1.04% on reads. The original binary record comparison showed a 1.55% loss. Both five-workload objects matched F1. See the [complete comparison and follow-up](../performance/results/2026-12-27/buffers/README.md).

[F3 pricing](semantic-planning.md#f3-pricing-direct-access) uses an empirical 384-byte minimum for isolated input-only turns. It retains direct access for buffered turns and handlers with terminal output. The 48-round repeat on the original binary mix measured +1.54% paired against F2 and +0.15% against F1. HTTP reached 991,187 CRUD requests/s at 1.097 ms p99. Its current F2 and F3 binaries matched, as did both CPU objects. The [study](../performance/results/2026-12-27/selection/README.md) includes calibration, separate input sizes, changing load, local TCP, sparse keys, blocked sends and peer cancellation.

The [host boundary](semantic-planning.md#automatic-service-plans) is essential. The compiler nominates byte turns and stable argument ordinals, verifies the post-COLI closure and publishes conditional offers. Only the test adapter currently binds them. The host supplies the store, frame and response semantics. Database waits, other runtimes and opaque asynchronous operations cannot be specialized by inference alone. The A8.4 compiler can publish offers by default. Keep the R345c host control for comparison. Before promoting a service adapter, test a second target and real database waits. Validate additional input distributions near the cutoff, partial suffixes and the cost of retrying short destinations.

## PURO across five workloads

The [study](../performance/universality/README.md) separates optimizer effects
from host runtime effects. Use the same read-only ABI for native Clust with PURO
off and on. Compare against Rust, optimized C++ and handwritten Darwin AArch64
kernels. Check each result against an independent model before using timings.
Keep the original controls reproducible and report regressions alongside improvements.

| Stage | Scope | Status and next evidence |
| --- | --- | --- |
| U0 | Establish one reproducible kernel per project | Measured on Darwin arm64. Eleven binaries passed 688 model comparisons each. Preserve the baseline corpus, allocation traffic and process RSS. |
| U1 | Add transport and file I/O | Measured with a common Rust host. PURO throughput grew 1.49× over off for 32 KV Unix pairs, 5.14× for a bounded MQ queue and 14.04× for a 1 GiB log file. Check real Clust task suspensions separately. |
| U2 | Expand coverage using the measured bottlenecks | Started. Sizes, false positives, capacity and checked sums are covered. Add persistent sparse keys, queue fan-out and cancellation, structured log parsing, multi-component ECS and compiler phase profiles. |
| U3 | Evaluate compiler changes on independent inputs | T1–T4 selected for native PURO. Keep T5 experimental. Check fault order, compile time, code size and memory as eligibility broadens. |

The [26 December report](../performance/results/2026-12-26/puro-universality/README.md)
shows one reusable optimization across two programs. Read-only byte ranges
eliminated temporary vectors in ClustMQ and ClustLog. The initial source and IR experiments motivated
the guarded reductions and capacity rules below. Their original checked
paths remain available whenever the proof or a runtime guard fails.

Keep the large KV batch and the slower ownership handoff as regression cases.
An independent KV table per invocation overweights zero initialization. The
graph case measures traversal of compact validated words. Treat full compiler
emission and traversal as separate measurements. The [full compiler check](../performance/results/2026-12-26/puro-universality/README.md#the-full-compiler-as-input)
matched both drivers within each PURO mode. Only one line changed between
modes, adding `alwaysinline` to a lexer predicate. The T1–T4 selection preserves R345c and the arithmetic policy.

### Generalizing model plans through LIRA, SEAL and ARCO

The original study compared each cumulative level with two frozen native
controls, pre-model PURO and M10. The full Todo collection API and the five
synchronous kernel contracts also ran against Rust, C++20 and handwritten
Darwin AArch64. Each comparison validated results, rotated execution order
and checked generated code for changes.

| Step | Scope | Acceptance check |
| --- | --- | --- |
| U11 | M1–M5, logical candidates across COLI, scalar vector snapshots, field views and record padding | Independent ownership and exact capacity after grow, shrink, equality and empty input. Preserve typed bounds and reject nontrivial elements. |
| U12 | M6–M7, independent field paths and additional trusted builders under a stack budget | Disjoint scratch for sibling fields, safe spill, no binding across capacity observation or an escape. |
| U13 | M8–M10, transitive literal exposure, unsigned writer widths and persistent row storage | Limit expansion, verify both recursion paths, preserve the original for growth, slot exhaustion and unsupported values. |

Implemented and measured on 31 December 2026. The
[stage report](../performance/results/2026-12-31/model-study/README.md)
contains the original five kernels, five equivalent class-based programs
and the Todo collection replay. U12 removed the measured vector allocations
in the class-based queue and log cases. The new U13 cases fired in separate
tests. The 240-round Todo check measured a 3.86% gap to the equally
optimized flat source. U13 is now the native model default.

The three levels use `CLUST_PURO_MODELS=11`, `12` and `13`. LIRA nominates candidate operation families on pruned
MIR, before COLI. Only the bit set per function crosses that boundary.
It is independent of the recurrence cache. SEAL intersects these sets with
the rebuilt physical graph and filters foreign or suspending bodies.
PURO rechecks the concrete operands, call paths, vector ABI and edge guards
before emitting each fast path. Type layout uses the nominal registry
directly so that all producers and consumers of a layout agree.

- U11 checks the element stride of primitive scalar snapshots, excludes
  packed worklist indices, and keeps counts in elements. Only memory
  operations use the checked byte extent. Typed views retain the original
  failure edge. ARCO calculates the alignment of the full row before
  choosing the smaller private mask. Other layouts keep M5 eligibility.
- U12 summarizes individual paths through up to four owned byte fields.
  All siblings must pass. ARCO charges 256 bytes per definition and path
  against 1 KiB per function. Summary bits distinguish text, zero fill and
  range writes. Only reachable sinks need to mask the private capacity
  tag. An oversized first range can allocate independently. A populated
  buffer still spills through the scalar path, preserving its prefix.
- U13 follows at most three forwarding wrappers to a trusted core byte
  operation, charging intervening uses against the expansion budget.
  Two-path proof of an unsigned decimal writer binds the original integer
  type. Only the fast path widens its input. Actual array insertion plus
  a candidate setter can justify a slab without any temporary of that
  type. The setter still has to pass the complete MIR check.

The snapshot proof still requires a single straight-line setter. The
storage candidates use bounded search, byte-specific scratch and a fixed
64 by 128-byte slab. This is partial coverage of model programs. Further
work includes mixed-element sibling paths, multi-block setters, independent
slab sizing and cost calibration across distributions. Do not equate
nomination counts with runtime hits.

### Model storage experiments

31 December 2026. The native backend has ten cumulative model rules in
[PURO](../compiler/src/puro). Each runs after COLI,
on physical MIR or verified layout metadata. Selection uses types, effects,
field paths and trusted core operations. Application names and route IDs
play no role. See the [CLI controls](cli.md#puro) and
[Todo study](../performance/results/2026-12-31/todo-puro/README.md).

| Stage | Eligibility and effect | Limits |
| --- | --- | --- |
| M1 | Fuse a single byte-array copy setter into one destination allocation and bulk transfer. Recognize a zero-based raw byte import into an empty reserved vector and guard disjointness. | The snapshot remains independently owned. Aliasing, small capacity and unrecognized loops retain scalar import. Empty and uninitialized fields retain ordinary assignment. |
| M2 | Skip equal boolean field writes and byte-array replacement when length, logical capacity and bytes already match. | Constructors retain initialization. Raw external row writes remain explicit. |
| M3 | Forward a byte snapshot to a single full-range core append when the input and output are distinct. Read immutable model byte lengths and checked element views at the use. | The forwarding rule requires a closed synchronous body. A model held across dynamic writer dispatch still owns its snapshot. |
| M4 | Reuse the current field allocation if the new snapshot fits. Publish the exact capacity exposed by the original copy. | Scoped reuse within one owner. No cross-request pool or sharing between workers. |
| M5 | Choose a compact record stride by narrowing private liveness bits to one byte for eligible owning classes with two to eight fields, a byte vector and a trailing boolean. | One layout per nominal representation. The same choice applies outside vectors. Weak payloads and specialized layouts retain the standard mask. |
| M6 | Follow a fresh local byte vector or one model field through synchronous calls. Use a caller-owned 256-byte buffer if every use stays inside the call tree. | Reject observable capacity, escaping borrows, unknown calls, recursion on the tracked path, suspension and incompatible representations. Fall back to owned storage on growth. |
| M7 | Extend the lifetime proof to byte vectors filled by trusted range appends with optional reservation, followed by a proven synchronous use. | The bulk write checks the physical capacity. Oversize writes keep checked growth and transfer the initialized prefix. |
| M8 | Expose short literal comparisons and appends to LLVM through bounded inlining of the core operation and small single-call wrappers. | The literal has at most 64 bytes. At least half the call sites must qualify. The compiler retains the existing fallback and fault paths. |
| M9 | Verify both paths of an unsigned decimal writer on MIR. Emit one to four digits using a table of digit pairs. | Require at least four free bytes, ordinary storage and input below 10,000. Larger values and growth keep the recursive implementation. |
| M10 | Offer stable 128-byte slots to owning copy setters for models also used as array elements and proven as local temporaries. | One 64-slot slab per eligible module. Full slabs, lost claims and longer fields use the heap. Logical capacity stays exact. |

M6 memoizes the effect of a callee on a parameter and field path. The
analysis follows reborrows in the final MIR, including every arm of a
lowered interface call. A candidate needs a possible write and a proof for
every use. The search stops after 12 nested calls or 128 summaries per
caller. At level M6 the model shape is an owning class with a single byte
vector and scalar siblings, without a custom destructor or weak tracking.

Each selected path gets one entry-block buffer, with at most four
buffers per function. Only an initialized, empty descriptor can bind to it.
A private capacity tag distinguishes the buffer from owned data. On growth
the runtime path allocates independent storage and copies the initialized
prefix before replacing the descriptor. Cleanup never frees a stack pointer.
A persistent repository row still owns its bytes. Data crossing the native
row boundary still require a copy. Removing this copy would require an
independent proof of the row and lock lifetimes.

The [lifetime study](../performance/results/2026-12-31/todo-lifetimes/README.md)
compares M6 with the frozen M5 and original controls. The point API lagged
P0 by 1.95%, 0.81% and 0.41% at one, two and four server threads. The
full collection replay saved 57.08% of vector allocation calls relative
to M5 and remained 9.22% behind the flat router. The compiler mode tests compare disabled and
analysis IR and execute levels 0 through 13. Fixtures cover independent ownership, growth, shrinking,
zero length, extra setter effects, scalar import fallback, checked reads,
stack spill, indirect capacity observation, conflicting interface arms,
returned owners and recursion.

The [collection study](../performance/results/2026-12-31/todo-collection/README.md)
uses the frozen M6 binaries, the original flat router and a flat router
rebuilt at every stage. Only the full collection API exercises these new
rules. The point API uses the native table and an external codec.

[M7](../compiler/src/puro/puro_lifetimes.cl) checks the lifetime of the
copied bytes. The source body may change after the append. Both the bulk
capacity test and the T2 growth path recognize a stack destination.
[M8](../compiler/src/puro/puro_text.cl) changes inline decisions only.
[M9](../compiler/src/puro/puro_digits.cl) checks the conditional recursion,
base, remainder, digit offset, cast and destination identity. The fallback
retains ordinary push behavior for short buffers and exact capacities.

[M10](../compiler/src/puro/puro_slots.cl) uses an atomic bitmap. A successful
acquire claims one free slot. The final owner releases the bit after its
last use. The data address remains stable across row moves and vector
growth. Moving a field does not change the release rule. The vector drop
path and copy setters identify these pointers by their private address
range. Growing a field first allocates new storage, then copies the live
prefix and releases the old slot. The slab reserves 8 KiB plus its bitmap
outside the tracked heap. The confirmation replay put M10 0.18% behind
the original flat router and 3.26% behind the router rebuilt with M10.
The pool advantage disappeared within measurement noise at 256 and 4,096
live records. The next open issue
is proving whether an unchanged title can stay borrowed across service and
repository calls when the destination row might also be updated.

### Five compiler transformations

**Native default on 26 December 2026.** The compiler selects T1, T2, T3
and T4 without an environment override. Each rule still checks eligibility
on the verified program. Selection is independent of the application name.
[CLI controls](cli.md#puro) allow exact replay of the previous PURO and
isolated experiments. T5 remains available for explicit evaluation.

| Rule | Decision | Scope and fallback |
| --- | --- | --- |
| T1 | Enabled | Recognize a closed unit-stride byte sum. Require a zero index, a zero accumulator and a bound on every intermediate sum. Other inputs run the original checked loop. |
| T2 | Enabled | Grow a fresh byte vector once for a validated initial `append_range` of up to 64 MiB. Preserve geometric capacity. On allocation failure retry ordinary pushes. |
| T3 | Enabled | Use the T1 proof for complete 16-byte chunks and handle remaining bytes with a scalar tail. Do not remove checks on the outer computation. |
| T4 | Enabled on little-endian ARM64 | Prove complete 2-, 4- or 8-byte fields before issuing an unaligned load. Truncated and overflowing indices use the original decoder. |
| T5 | Experimental | A stack region can eliminate one KV allocation but consumes up to 4 KiB per eligible call. The benefit on larger batches remains uncertain. |

The [initial experiments](../performance/results/2026-12-26/puro-universality/README.md#hypotheses-tested-after-the-first-series)
and [individual rule measurements](../performance/results/2026-12-26/puro-trials/README.md)
precede the [T1–T4 default comparison](../performance/results/2026-12-26/puro-default/README.md).
T1 accounted for most of the MQ gain. T3 added its largest benefit at
255 bytes. T2 reduced World growth from 16 requests to one. T4 improved
packed graph traversal. None of the five rules changed the LLVM output
when compiling the full compiler itself.

Keep the isolated T2 and T4 regressions on long MQ frames under review.
Entry alignment alone did not explain them. Track queue handoff separately
from payload reduction. For Log, prove that skipped lines cannot change
other effects or errors before substituting candidate search.
[Repeat the measurements](../performance/universality/README.md#native-compiler-trials)
before widening an eligibility rule.

## PURO research and implementation

The [global PURO work plan](#global-puro-work-plan) defines the next experiments and their promotion criteria. The measurements below are historical controls.

The following baseline measurements used the Rust compiler before promotion. They document the original optimizer and the remaining acceptance checks. Use [analysis or off mode](cli.md#puro) for comparisons. The bounded Todo allocator remains a separate test control.

The [default-mode regression check](../performance/results/2026-12-16/puro-backend/default-emission.json) covered 68 programs. The reference was the release compiler from the live Todo measurements with PURO explicitly enabled. With overflow checks both on and off, the default CLI emitted 60 byte-identical LLVM modules and eight identical unsupported-program diagnostics. The [checker](../performance/parity/README.md#additional-checks) compares exit status and both output streams.

A separate check used the [generated HTTP and JSON handler](../performance/todo/async_pg/build.rs) from the live benchmark. Both compilers produced identical IR in both overflow modes. With checks on, Clang at `-O3` also produced the same object file as the explicit PURO build. These checks cover code generation. The [live results](../performance/results/2026-12-16/puro-backend/live/README.md) remain the measurements from the earlier run.

**Research question.** Can Clust use consumer demand to eliminate intermediate data and work, preserve every observable obligation and approach hand-optimized Rust on both execution time and memory use within a +50% compilation ceiling?

The primary workload is the [Todo HTTP backend](../performance/todo/README.md). Compare identical Clust source with PURO disabled and enabled, Tokio/Axum/Hyper with Serde, and a handwritten AArch64 control for canonical request bytes. Keep replay, single-request latency and live TCP results separate. The specialized Rust replay omits Axum and Hyper. A separate offline run uses the full Axum router over joined streams. The PostgreSQL experiment remains the final migration gate.

The [checked parity suite](../performance/parity/README.md) adds an odd-only prime sieve, a rolling edit-distance matrix, a histogram and radix sort. The [measurements](../performance/results/2026-12-16/puro-parity/README.md) cover these programs and the checked LogQuery application on macOS arm64. PURO recorded four lower runtime medians than ordinary Rust and one inconclusive comparison. The Levenshtein gap was 0.07% in Rust's favor. All five PURO program RSS medians were lower. All five passed the 1.50× ceiling against both off and Rust for clean and edited builds. Checked LogQuery took 19.06 ms versus 21.88 ms for Rust and 20.14 ms for Rust with forced parser inlining. Its clean build fell from 231.31 to 167.90 ms, still 41.4% longer than Rust. This supersedes the earlier checked LogQuery timing for this compiler. Wrapping modes and fixed-string search need their own new measurements.

The [checked Todo follow-up](../performance/results/2026-12-16/puro-backend/README.md) measured the current and preceding compiler on the same backend. Clean application builds fell from 710.45 to 368.97 ms against 335.92 ms for synchronous Rust. Both clean and edited builds passed the two 1.50× limits with dependencies prebuilt. The native handler reached 417,920 requests/s at 1,024 concurrent Unix socket pairs with 15.14 MiB server RSS. Hyper reached 407,900 at 36.55 MiB. The paired throughput interval includes parity at this load. Native PURO trailed Hyper at one and 64 streams. At every load the paired throughput interval for PURO versus the preceding compiler includes parity. Both made 41 vector storage requests per seven-operation cycle. The [longer series](../performance/results/2026-12-16/puro-backend/README.md#longer-runs) used 114,688 requests per sample. At 1,024 streams native PURO reached 431,962.5 requests/s versus Hyper at 436,381.5. A bounded test allocator lifted PURO to 471,139.5. The paired gain was about 9% at 64 and 1,024 streams. At one stream the change was inconclusive and Hyper remained faster. Both series use in-memory state.

The [live Todo benchmark](../performance/results/2026-12-16/puro-backend/live/README.md) verified 180 samples on TCP and PostgreSQL 16.15. At 1,024 connections PURO reached 117,700 req/s at 15.98 MiB server RSS, Hyper 107,505 at 39.27 MiB and Axum 96,797 at 40.08 MiB. Native COLI also used 15.98 MiB. No consistent throughput gain over the previous PURO emerged. At 64 connections PURO trailed Hyper by 1.48% in median rate and 14.51% in p99 latency. The bounded buffer control lost 6.77% of throughput at 1,024 connections. Keep it experimental. Prioritize a longer 64-connection profile separating pool admission, PostgreSQL wait and scheduler queues before changing storage policy.

[COLI and backend changes](architecture.md#ownership-and-compile-time) reuse immutable evidence across identity lowering, compute whole-local initialization with bit sets where valid and avoid repeated table copies during type checking. Keep the verifier on changed MIR. Measure dependency-aware contract invalidation independently before adopting it. A 512-function experiment lowered IR emission from 321.72 to 189.38 ms and retained identical IR. The [59-program emission check](../performance/results/2026-12-16/puro-parity/README.md#regression-coverage) retained all 51 supported direct LLVM programs and preserved the eight previous diagnostics. That historical comparison predates the [managed element implementation](#checkpoint-2-status). The new host inventory covers 107 inputs. Clang optimization and linking now dominate the checked application.

The earlier [LogQuery suite](../performance/logquery/README.md) adds two log queries, a filtered signal, a random-access column and a suspension matrix. Its [report](../performance/results/2026-12-16/puro-regions/README.md) compares the same Clust source with PURO disabled, the preceding compiler, PURO and Rust. Checked analytics improved from 131.83 to 23.35 ms on 400,000 records. Rust took 21.14 ms. On the signal workload, peak process RSS dropped from 73.14 to 1.33 MiB. All five programs met the build ceiling against ordinary Clust. The three log cases exceeded the Rust ceiling on full builds and edits. The HTTP stream replay included Axum, Hyper and specialized Rust. These measurements predate the current checked build results. Cross-platform replication and broader application coverage remain open.

- **P0, partial.** The harness validates the output of each timed program. It records wall time, process peak RSS, vector requests, binary sizes, source hashes and optimized IR. See the [first Todo results](../performance/results/2026-12-16/todo/README.md) and the new comparison. The checked Todo build comparison covers the standalone application with cached dependencies. Live TCP and PostgreSQL are covered on macOS arm64. Full-project builds, longer tail-latency runs and cross-platform replication remain open.
- **P1, partial.** A whole-program worklist propagates demand through direct arguments and closed scalar tuple results, including mutual recursion. The new use graph follows fresh vector owners, loans and transitive byte readers. Unknown escapes retain the owner. General lifetime costs remain open.
- **P2, experimental.** The [fixed-array experiment](../performance/bench/puro/reduce.cl) is joined by [dynamic producer and consumer plans](architecture.md#verified-sequence-regions). Multiple prefix observations, projected fields, bitwise operations, wrapping folds and checked unsigned helper sums with bounded or deferred evaluation can share a pass. A producer failure still precedes a later reduction failure. Arbitrary predicates, calls and signed checked folds need more proofs.
- **P3, experimental.** The [bundled byte plans](../performance/results/2026-12-16/todo-bytes/README.md) now include recognition of ordinary first-match and byte-count loops. A literal reservation with a proven length guard permits a stack table of up to 2,048 payload bytes. Eligible arrays can use a stack buffer, scalar columns, packed rows, exact initial capacity, streaming state or borrowed bytes. A proven last use can retire a copied source before suspension. Mutation, identity, exposed capacity and escape restrict these changes. Split columns, general arenas, delayed copies and transferring storage across suspensions remain open.
- **P4, bounded search.** Separate deterministic budgets cover inlining and regional representation choices. Arithmetic parameters with literal arguments can expose constant limits or divisors. Remaining inlining budget can specialize one caller forwarding a borrowed input range. Exhaustive small instances check both independent candidates and competing plans for one owner. Scores are static estimates. Profile-based ranking, cache invalidation, interdependent graph search and project-scale build budgets remain open.
- **P5, async and service validation.** Eligible direct scalar chains reuse nested parent storage. Tests cover success, failure, cleanup, cancellation, recursion, spawn and reuse. See [earlier frame measurements](../performance/results/2026-12-16/puro-frames/README.md). Scheduler fusion, shared-state synchronization selection and automatic batching require separate proofs.

### Native networking and PostgreSQL checkpoint, 2026-12-16

The [concurrent benchmark](../performance/todo/README.md#concurrent-postgresql-benchmark) uses pooled nonblocking libpq and language-specific JSON codecs. The earlier [sequential run](../performance/results/postgres/20261215T173523.219840Z/analysis.md) used SQL-generated JSON. The [native server](../performance/todo/README.md#native-clust-networking) uses the Clust continuation scheduler, kqueue, reusable TCP buffers and Clust HTTP handlers with PURO byte scans. Socket-pair tests cover 1,024 clients and delayed dispatch.

| Apple Silicon experiment | Verified samples | Finding |
| --- | ---: | --- |
| [Tokio and Hyper host](../performance/results/postgres-async/20261215T175318.319994Z/analysis.md) | 125 | Hosted PURO reached 112,610 requests/s at 1,024 clients with 16 PostgreSQL sessions. |
| [Seven variants including native Clust](../performance/results/postgres-async/20261215T182034.994173Z/analysis.md) | 245 | At 1,024 clients native PURO reached 113,405 requests/s and 16.06 MiB peak server RSS. Its median p99 was 15.82 ms versus 11.56 ms for native COLI. |
| [Paired native builds](../performance/results/postgres-async/20261215T184204.973054Z/analysis.md) | 160 | Native PURO throughput rose 31.3% at one client and 4.9% at 1,024. At 1,024 median p99 rose from 11.46 to 12.25 ms. Each build had lower p99 in four rounds. |
| [Instrumented native builds](../performance/results/postgres-async-profile/20261215T190119.262128Z/analysis.md) | 80 | Across 2,293,760 measured requests the profile matched each client timing to its server stages. At 1,024 clients the slowest 1% of PURO requests averaged 12.58 ms, including 12.23 ms waiting for a session and 6.63 µs from observed PostgreSQL readiness to callback entry. |

The [scheduler probe](../performance/results/2026-12-16/kqueue/README.md) covers batched one-shot kqueue registrations and bounded probe deferral. At one active Unix socket pair, 16,384 ready cycles used 16,385 kevent calls, down from 98,305. Use the paired native builds for throughput comparisons and the [latency profile](../performance/todo/README.md#native-latency-profile) for request attribution.

**PostgreSQL tuning is paused.** The default remains 16 sessions. The pool was nearly fully occupied at 1,024 clients. The readiness interval includes database execution, transport and delays before polling. See the [latency experiment](todo/postgres-latency.md) and [Linux driver validation](todo/io-driver-validation.md).

### Interprocedural analysis and checked loops

The [call graph](../compiler/rust/core/src/mir/calls.rs) now schedules result provenance and parameter effects by recursive component. Suspension uses reverse reachability. Acyclic depth no longer consumes the 512-round result-origin budget. Regression cases cover 1,024 forwarding functions, a 600-hop borrowed result including an invalid escape, and a 16,384-node synthetic chain.

The default optimizer now follows transparent readonly fold helpers. It proves upper bounds on unsigned prefixes, preserves the deferred failure path for uncertain cases and separates a wide loop entry from a narrower steady state. The [checked loop planner](architecture.md#checked-loop-planning) can request bounded unrolling on AArch64. The [measurements and controls](../performance/results/2026-12-16/puro-ranges/README.md) compare the baseline, the earlier prototype, the current compiler and handwritten Rust, including matched input handling and an independent scalar workload.

### Further PURO work

The [default compiler](architecture.md#verified-sequence-regions) now closes array representations over direct call components. The [first measurements](../performance/results/2026-12-16/puro-graph/README.md) cover field paths and reservations. The [second experiment](../performance/results/2026-12-16/puro-db/README.md) compares a two-table database, two processing windows and a weak backedge with earlier Clust builds and handwritten Rust. The [generalization study](puro-generalization.md) describes the historical prototype at `054240b`.

| Area | Implemented and tested | Further investigation |
| --- | --- | --- |
| Object graphs | Nested inline data, runtime index edges, cycles, shared successors, checked replacement and stack placement for local weak targets with generation checks. | [Strong owners](todo/strong-owners.md), [mutable links](todo/mutable-links.md), [element cleanup](todo/element-destruction.md), [task lifetimes](todo/cross-task-lifetimes.md) |
| Interprocedural analysis | One worklist propagates demand through parameter roots and direct calls. Read-only helpers and checked writes through a single exclusive loan can specialize. | [Call summaries](todo/interprocedural-demand.md) and [JSON projection](todo/json-pipeline.md) |
| Automatic storage | Owners, borrowing, streaming, packed rows, exact heap reservations, small stack buffers and activation-local arenas with disjoint range reuse. | [Representation selection](todo/data-representation.md), [region allocation](todo/region-allocators.md) and [frame placement](todo/frame-placement.md) |
| Cost model | Bounded groups account for live bytes, saved requests, cache-line offsets and compiler work. | [Regional planning](todo/regional-planning.md) and [dispatch costs](todo/worker-mobility.md) |

### Global PURO work plan

**Second research pass, 25 December 2026.** The [comparison](../performance/results/2026-12-25/puro-round2/README.md),
[measurements](../performance/results/2026-12-25/puro-round2/measurements.md) and
[reproduction steps](../performance/puro-global/round2/README.md) use the first research release as the
main reference. The twelve existing application controls retain identical optimized LLVM. Both
in-memory Todo traces include throughput parity in their paired intervals. The changes remain
research candidates pending the timing guards, full C9 and the database-backed comparison.
The language and the P14 default are unchanged.

The [implementation notes](architecture.md#native-puro-across-functions) describe the checks behind
these choices. The [Todo follow-up](../performance/results/2026-12-25/puro-round2/README.md#todo-workload-length)
varied requests per connection while keeping 1,024 connections open. Native throughput trailed
Hyper at seven requests. The paired intervals included parity at 28 and 112 requests. Even the
longest native sample had a median duration of only 269 ms. Before attributing the difference
to scheduling or copying, measure 30–60 seconds of steady traffic, profile the HTTP and JSON
paths separately and count copies and allocations with tracing outside the timed runs.

| Stage | Second-pass result | Remaining work |
| --- | --- | --- |
| G2 | Merge demand for up to eight known synchronous targets of an indirect call. Dispatch peak live vector payload fell from 32 to 8 MiB. | Keep unknown targets conservative. Extend returned-loan and identity facts. |
| G3 | Fuse projected tuple reductions with safe unsigned prefixes, wrapping addition or compatible bitwise operations. Three cases dropped the last 8 MiB temporary. | Preserve producer effects and the first checked fault. Keep the 128-element symbolic reduction bound. |
| G4 | Verify sequential updates through up to 16 aliases and eight calls on bounded exclusive paths. Write back on normal and unwind edges. | Stop at joins, cycles or competing access. Profile the confirmed 3.3% LLVM emission overhead on both update cases. |
| G6 | Reuse graph facts and scale budget units by a common divisor. Emission on sixteen windows improved by 4.9% against the first pass. | The same case is still 3.0% over G0. Unify costs across passes. |
| G5 | Reuse symmetric interference checks. Admit up to 16 owners for sparse interference within the 66-pair limit. | Keep the dense-group fallback. Destructible aggregates still require independent cleanup proofs. |
| G7 | Match aligned scalar child-frame sizes in Clust and Rust. The 504- and 512-byte children fit and the 520-byte child keeps separate storage. | Concurrent siblings, cancellation and pending I/O still need separate proofs for cross-task reuse. |
| G8 | Keep two full-width record lanes inline under one mutex. Verify stale updates and competing writers. | Wider records still use the existing representation. Named payloads remain a language task. |
| G9 | Measured 31 programs, 86 linked-build comparisons and two in-memory Todo traces with 24 rounds per cell. All builds met the 1.50 ceiling. Checked 108 compiler inputs in both arithmetic modes. | Isolate individual second-pass removals, repeat timing under controlled load and run PostgreSQL with 16 sessions. The disposable cluster could not allocate shared memory. |

**First research pass, 25 December 2026.** The `compiler/puro-global-update` working tree contains two correctness fixes and six targeted experiments against `151c450`. The [results](../performance/results/2026-12-25/puro-global/README.md), [paired measurements](../performance/results/2026-12-25/puro-global/measurements.md) and [reproduction commands](../performance/puro-global/README.md) cover the first combined comparison. Release promotion remains open.

| Stage | Branch result | Remaining work |
| --- | --- | --- |
| [G0](../performance/results/2026-12-25/puro-global/manifest.json) | Frozen release CLI, runtime, input hashes, identical-compiler calibration and external controls. | Live PostgreSQL with 16 sessions, a separate read trace and the full C9 inventory. |
| [G1](../performance/results/2026-12-25/puro-global/raw/injection.json) | Fixed the physical stride of packed reads and the [weak-vector fault wrapper](todo/weak-vector-unwind.md). Rejected bad physical layouts retry from semantic MIR. | Extend malformed-certificate coverage to the other storage kinds. |
| [G2](../performance/results/2026-12-25/puro-global/raw/trial2.json) | Direct scalar result copies can stream. A summary timeout invalidates the affected recursive component. | Indirect targets, more alias paths and shared identity facts. |
| [G3](../performance/results/2026-12-25/puro-global/raw/trial3.json) | Deferred the 256-element trial after expensive emission. The limit stays at 128. | Reduce replay cost and check ordered faults with filtered and retained consumers. |
| [G4](../performance/results/2026-12-25/puro-global/raw/trial4.json) | Up to 64 scalar leaves with tested depth 8/9 and the same resource exclusions. | More write-back paths and conversion cost. |
| [G5](../performance/results/2026-12-25/puro-global/raw/trial5.json) | Up to 16 disjoint owners can share an arena. Overlapping sets retain a 12-placement search bound. | Larger overlapping groups, placement of destructible elements and deep-stack guards. |
| [G6](../performance/results/2026-12-25/puro-global/raw/trial6.json) | Up to 512 offers compete for the existing regional budget, one selection per owner. | Unify costs across passes, validate unwind peaks and reduce planning time. |
| [G7](../performance/results/2026-12-25/puro-global/raw/verified-retention.json) | Index all observers and bound last-copy proofs independently of copy count. | Child-frame limits, delayed kernel completion, cancellation and cross-task reuse. |
| [G8](../performance/results/2026-12-25/puro-global/raw/workers.json) | A complete supported record of at most 64 bits can use one atomic word. | Broader contention and cancellation controls. Named payloads remain a separate language task. |
| [G9](../performance/results/2026-12-25/puro-global/measurements.md) | 38 inputs, six individual removals, self-emission and native diagnostic checks. All 100 available linked build comparisons met the 1.50 ceiling. Twelve original applications have unchanged optimized IR. | Repeat full per-stage controls on an isolated machine. Resolve timing guards and G0 coverage gaps before promotion. |

The scope and comparison protocol below describe the initial boundaries at `151c450`. Keep the native Clust compiler, existing COLI rules, checked arithmetic and PURO without P14 as the default. The [specification](../SPEC.md#21-primary-goal) and [placement contract](language-transition.md#placement-and-coli-scheduling-contract) constrain every candidate. A missing proof or an exhausted budget must preserve acceptance, diagnostics and observable behavior.

Global scope means consistent decisions across reachable functions and owners in a compiled module. Extend lifetime decisions across tasks only where completion, cancellation and retention are known. Do not assume a closed world across external calls. Keep the current implementation available for every independent experiment.

#### G0. Freeze the comparison before changing the optimizer

1. Archive the revision, release compiler and runtime with hashes. Verify the actual host configuration with `clust --version`. A compiler source edit can disable the reviewed P10/P11 rewrites. Pair hosts built with the same verified settings, rerunning the baseline under common settings if necessary. Preserve the original default as a separate user-facing control. Never bypass bootstrap verification.
2. Audit runners before timing. The [database runner](../performance/puro-db/README.md) defaults to a historical compiler and the [memory](../performance/puro-compiler/todo_memory.py) and [PostgreSQL](../performance/puro-compiler/todo_pg_bench.py) runners reference experimental drivers. Route them to explicit frozen and candidate binaries. Check actual executable paths, native LLVM emission and runtime linkage. Keep P14 offline.
3. Freeze small and large inputs, seeds, oracle outputs, failure traces, commands, tool versions, CPU, worker count and dependency state. Include renamed and refactored programs. Reserve unseen variants for final validation. Prepare all expressible boundary probes below before G0 timing. Label unsupported programs separately. Baseline any later probe on the frozen compiler before evaluating its candidate.
4. Run the full matrix below with frozen PURO, the same compiler with `--coli-only`, and matched checked Rust applications where available. Keep handwritten ARM64 for equivalent existing kernels only. Verify `CLUST_PURO=analyze` produces the same IR as off. Run wrapping arithmetic separately. Do not start optimizer changes until the native baseline is reproducible. Identify unavailable external controls explicitly.

| Workload | Main comparison and stress cases | Primary endpoint |
| --- | --- | --- |
| [LogQuery](../performance/logquery/README.md), signal, byte scans and [reductions](../performance/bench/puro/reduce.cl) | Split records, transparent helpers, multiple consumers, retained arrays and late faults | End-to-end time at fixed input |
| [Database and windows](../performance/puro-db/README.md), [graph and growth](../performance/puro-graph/README.md) | Narrow and full rows, random mutation, branch joins, backedges, shared successors, disjoint and overlapping windows | Database and graph time, peak live bytes for windows and growth |
| [Parity suite](../performance/parity/README.md) | Sieve, edit distance, histogram and radix sort as independent regression controls | Time per program |
| [Retention](../performance/logquery/retention.cl) and new task probes | Short fields in large packets, delayed I/O, sequential children, concurrent siblings, join and cancellation | Peak retained bytes at fixed concurrency |
| Todo in memory, then Todo with PostgreSQL | CRUD and reads separately, 1, 16, 64, 256 and 1,024 connections, fixed 16 database sessions for PostgreSQL, identical request traces and reset state | Verified requests/s with p99 and error count as guards |
| [Compiler as an application](../performance/puro-compiler/README.md) | Frozen corpus, deep calls, large modules, local edits and self-emission of the same source package | Wall time and peak compiler RSS separately under [C9](research/compiler-in-clust.md#c9-performance-and-limits) |

#### G1–G8. Independent experiments and dependencies

Each numbered row is a milestone. Split its proposals into individually switchable changes in research builds. Run the [comparison cycle](#comparison-cycle-and-decisions) after **each** change. Prioritize eligible sites with the highest measured cost in G0. If one proposal stalls, retain the previous winner and move to the next independent proposal. Only defer dependents that require the missing proof.

| Stage | Current boundary and proposed change | Evidence required before widening scope |
| --- | --- | --- |
| G1. Verification and attribution | [ABI lowering](../compiler/src/llvm/ir_abi.cl) can retry baseline MIR, but [late storage validation](../compiler/src/llvm/ir_emit.cl) can still fail compilation. Trace candidate, rejection reason and affected owners. Test invalid certificates, discard dependent choices and retry once from verified input. Check connected layouts after extension. | Force stale offsets, changed call targets and exhausted budgets. Compare with off, including diagnostics. Preserve genuine baseline errors. Reproduce the [weak-vector unwind discrepancy](todo/weak-vector-unwind.md) before extending resource handling. Safety fixes have a correctness gate independent of speed. |
| G2. Demand across calls | Reuse the existing [component traversal](../compiler/src/puro/puro_fields.cl). Share read, write, escape, identity, returned loan and last-use facts with layout and stream passes. Start with direct helpers and sequential aliases, then known indirect targets and recursive groups. Localize the current 128-round fallback to affected dependencies. | Compare inline and extracted helpers on database and graph workloads. Verify untouched siblings, negative alias cases and unknown callees. Force one recursive group to exhaust its budget while unrelated groups still optimize. Measure summary cost and eligible sites. |
| G3. Computation and fault order | Extend [streaming](../compiler/src/puro/puro_stream.cl) to more filtered producers and compatible consumers. Test shared accumulators and checked prefixes separately. The [symbolic reduction](../compiler/src/puro/puro_reduce.cl) currently targets wrapping fixed arrays of 1–128 `u64` elements. Extend widths and lengths only with corresponding proof rules. | LogQuery and reductions at 127/128/129 elements, early overflow followed by a late producer failure, multiple reads and one retained consumer. Preserve effect order and first fault location. [Compare optimized output after LLVM](todo/demand-vs-llvm.md) to detect redundant work. |
| G4. Layout and mutation | [Column packing](../compiler/src/puro/puro_columns.cl) bounds nesting at eight and scalar leaves at 32, excluding tracked and destructible values. Compare sparse field sets, packed rows, split columns and full rows across connected calls. Add verified write-back through sequential aliases, branches and loop backedges. | Test depth 8/9 and 32/33 leaves. Charge conversions and writes. Compare scans, random updates and full-row consumers. Check [mutable links](todo/mutable-links.md) through a second path, stale weak references and escaping identities. Keep resource fields intact pending G5. |
| G5. Destruction, identity and placement | First track committed elements and [individual cleanup](todo/element-destruction.md). Then extend local weak identities, bounded stack storage, exact or bounded reservations and arena reuse to proven aggregates. The [arena search](../compiler/src/puro/puro_arena.cl) skips groups above 12 owners. Compare partitioning and bounded greedy placement with stable heap storage. | Inject allocation failure, replacement, partial initialization, panic and double panic. Check destructor order, exactly-once release and independent leak counts. Test 12/13 owners, overlapping loans and deep stacks. Measure live, reserved and resident bytes separately. Keep address-sensitive and escaping owners stable. |
| G6. Global memory planning | [Local region collection](../compiler/src/puro/puro_regions.cl) stops at 128 plans across a module. Compare current selection with per-component budgets and a shared budget for layout, streaming, placement and conversions. Model simultaneous live ranges on normal and unwind paths, including caller storage retained during calls. | Move a valuable site before and after 128 competitors. Compare [greedy, bounded and exhaustive small-graph choices](todo/regional-planning.md). Verify deterministic fallback and no double-counted savings. Validate estimated peaks against allocation traces on windows, database and compiler workloads. |
| G7. Suspension and task lifetimes | Compare borrowing, copying now and deferred copying for retained ranges. Extend last-use proofs beyond the current eight-copy scan. Compare reusable [child frames](../compiler/src/puro/puro_frames.cl) with stable frames around the 64-word limit. Feed proven concurrent lifetimes into G6. | Test 8/9 copies, 63/64/65 words, live parent observers, delayed kernel completion, cancellation and overlapping siblings. Never share a slot across overlapping work. Require [task lifetime evidence](todo/cross-task-lifetimes.md) before cross-task reuse. Measure retention, frame allocations and Todo p99. |
| G8. Shared state | The [runtime](../runtime/src/shared.rs) already uses an atomic word or a record mutex. For supported payloads compare proven local access, immutable publication, atomic word transitions and whole-record locking. Measure contention separately from storage. | Test coherent snapshots, failed updates, retries and cancellation across worker counts. No draft may escape. Keep unknown sharing synchronized. Track [named payloads](todo/shared-state.md) and [independent strong owners](todo/strong-owners.md) as language/runtime prerequisites where current COLI rejects the source. Never widen accepted syntax through PURO. |

#### Comparison cycle and decisions

- **Before each change**, declare its target workload, primary metric, guard metrics and smallest useful effect. First compare candidate off/on against the last accepted configuration on identical inputs. Also rerun frozen G0 and current COLI-only to expose drift and costs shared by both modes. Keep host and application switches separate. If the runtime changes, include a matched runtime-only control.
- **Before timing**, compare values, output streams, status, diagnostics, alias visibility, first fault, cleanup and cancellation. Verify the intended rule actually fired using separate explanation and allocation runs. A semantic mismatch rejects the candidate immediately. A missing workload or unused rule is a coverage gap.
- **After each change**, run the targeted workload, a negative control and a fixed smoke set of LogQuery, database, windows, histogram, in-memory Todo and compiler emission. At each milestone rerun the full G0 matrix. Warm up, rotate balanced order and collect at least 12 paired rounds per measured case. Batch short cases equally. Keep raw samples, medians, dispersion and paired 95% intervals. Use independent service rounds as samples.
- **Report costs separately.** Record execution time, RSS, live bytes, allocation count and traffic, binary size, throughput and p50/p95/p99 where applicable. Measure compiler time and RSS, clean and edited builds through linking and the [1.50 build ceiling](#build-time-and-code-size-budget) per case. Keep tracing outside timed runs. Apply C9 separately to compiler comparisons.
- **Decision rule proposed for G0.** Normalize ratios so lower is better. Use candidate/reference for costs and reference/candidate for throughput. Start with a 2% useful reduction for time or inverse throughput and 5% for memory. Calibrate noise with identical-binary runs and freeze thresholds before candidates. Promote only if the paired 95% upper bound clears the declared benefit and guard bounds exclude material regressions. Use 2% for time and throughput guards and 5% for RSS, p99 and binary size unless a stricter project gate applies.
- **Revisit and continue.** For uncertain intervals run one independent confirmation series of 24 pairs. Keep the previous default for inconclusive, neutral, regressing or over-budget changes. Record the patch or revision, failed cases, explanation, likely cause and a concrete retest condition. Restrict narrow wins to independently verifiable conditions and remeasure. Infrastructure with no standalone gain must justify its cost in a measured dependent combination.

#### G9. Final comparison

Rebuild from clean sources and repeat G0 plus held-out inputs. Compare frozen COLI-only, frozen default, final COLI-only, final default and matched external controls. Disable each accepted optimization in turn with its dependents accounted for. Report interactions and cumulative effects separately. Recheck self-build reproducibility, rejection diagnostics, both overflow modes and analysis-only IR equality.

Publish one row per workload and size with absolute values, paired changes against G0 and the previous winner, uncertainty, compiler overhead and adoption decision. Include unsupported cases, missed opportunities and negative results. Store raw data, commands and reports under `performance/results/<date>/puro-global/` and link each milestone here. Claim improvements only for measured targets and workloads.

### Research experiments

The four original hypotheses have individual controls and rejection criteria in [demand analysis versus LLVM](todo/demand-vs-llvm.md), [copy timing](todo/copy-timing.md), [regional versus greedy planning](todo/regional-planning.md) and [project scaling after refactoring](todo/project-scaling.md).

### Implementation sequence

| Stage | Status and dependency | Task and acceptance criteria |
| --- | --- | --- |
| P0. Baselines | Partial coverage of isolated programs and live services. | [Comparison corpus](todo/native-corpus.md), [scaling](todo/project-scaling.md) |
| P1. Analysis | Partial. Analysis-only output must preserve baseline lowering. | [Demand and call summaries](todo/interprocedural-demand.md) |
| P2. Verified rewrite | Experimental. Every transformation needs a conservative plan and verifier. | [Producer and reduction study](todo/demand-vs-llvm.md) |
| P3. Representations | Experimental. Depends on native checkpoints 2, 3 and 5 for affected owners. | [Legal storage](todo/coli-storage.md), [layout controls](todo/data-representation.md), [copy timing](todo/copy-timing.md) |
| P4. Bounded search | Deterministic budgets exist. Uses checkpoint 4 specialization information. | [Search quality](todo/regional-planning.md), [scaling](todo/project-scaling.md) |
| P5. Application validation | Partial. Final acceptance follows native checkpoints 6 and 7. | [Cross-task lifetime checks](todo/cross-task-lifetimes.md), [service comparison](todo/native-acceptance.md) |
| P6. Learned ranking | Optional. Depends on measured deterministic planning within budget. | [Held-out ranking study](todo/learned-ranking.md) |

Reject any semantic mismatch. A gain in one metric cannot establish a global time or memory optimum. Document trade-offs before changing defaults.

### Compiler workload research, 17–18 December 2026

The experiments below held the Clust source fixed. Status and rollout decisions in the table describe each experiment at measurement time. See the [current default](#compiler-default-18-december-2026) for the selected configuration. A candidate still needs a static correctness argument, a verifier and a comparison with uninstrumented code. No model is trained in this series. P6 remains optional.

| Step | Evidence and next decision |
| --- | --- |
| P7. Allocation attribution | [Measured on 37 workloads](../performance/results/2026-12-17/puro-compiler/p7/README.md). Two expressions in result inference account for 84.62% of cumulative requested payload when emitting the full compiler. The larger one grows a vector field with a runtime loop limit. P8 measured the two changes separately. |
| P8. Temporary buffers | [Diagnostic pilot](../performance/results/2026-12-17/puro-compiler/p7/reuse/results.csv) with two budgets. A spare buffer avoided 22.70% of requested bytes on the full compiler, with unchanged peak tracked payload and identical IR. The pilot made no production change. |
| P8. Static plans | [Isolated compiler experiment](../performance/results/2026-12-17/puro-compiler/p8/README.md) with 42 controls and 109 corpus outputs per variant. On the full compiler the combined plan with exact reservation cut elapsed time by 16.53% but increased peak RSS by 1.93%. With rounded physical sizes the paired time change was -16.87% and RSS change was -0.57% against a fresh C8 control. One of ten pairs had a higher RSS. The original host and Clust port are unchanged. |
| P9. Region lifetimes | [Two isolated variants](../performance/results/2026-12-17/puro-compiler/p9/README.md) passed 109 corpus cases each. The broad rule cut full-project peak RSS by 6.30% but added 5.90% elapsed time. Restricting early cleanup to functions on unique non-loop call paths retained 99.87% of the live payload savings. Peak payload fell 15.95%, paired RSS fell 6.03% and paired time fell 0.38% against rounded P8. RSS increased on eight smaller workloads. Both variants remain experimental. |
| P10. MIR layouts | [Guarded graph sharing](../performance/results/2026-12-17/puro-compiler/p10/README.md) found 3,524 of 3,902 physical graphs identical to their verified inputs. Sharing reduced full compiler peak live payload by 21.22% over restricted P9 and left it unchanged over rounded P8. The incremental effects on full compiler RSS and time were inconclusive for both controls. Each variant matched 109 corpus outputs. Forced retries and unwind passed on the P8-based variant. The rule remains experimental. |
| P11. Repeated MIR lowering | [Reuse before planning](../performance/results/2026-12-17/puro-compiler/p11/README.md) skipped 3,526 of 3,902 rebuilds on the full compiler. Requests for planning inputs fell from 662.74 to 12.29 MB. Peak live payload fell 6.69% over P9 + P10 and stayed unchanged over P9 alone. The isolated RSS and time effects on the full compiler were inconclusive. The two ABI counterexamples rule out extending this test unchanged to physical lowering. The experiment keeps the host and Clust port fixed. |
| P12. Intermediate output | [Deferred study](todo/p12-llvm-output.md). The P11 emission peak included a 271.52 MB body buffer. |
| P13. Plan combinations | [Bounded search in Clust](../performance/results/2026-12-17/puro-compiler/p13/README.md) matched the minimum measured live payload on all 13 inputs at each of three rule budgets. With two rules, greedy selection by stage matched seven. The other six used P10 + P11 instead of P9 + P10, saving up to 13.22% in live payload. With three rules both methods agreed, reproducing the P11 triple on the full compiler. The offline selector uses profiles from the same inputs. Keep it experimental. |
| P14. Calibration | [Cross-project ranking](../performance/results/2026-12-17/puro-compiler/p14/README.md) selected the minimum live payload on nine of nine held-out applications with two rules. The fixed P9 + P10 pair reached two minima. All 18 clean and edited builds met the 1.50 median ceiling, with a worst ratio of 1.482. The selector added a median 6.20 ms over direct invocation. It lost to the fixed pair on example coverage (29 vs 33 of 39 minima) and exceeded the minimum by 51.01% on the compiler when its profile was withheld. Keep selection experimental. |
| Todo PostgreSQL with and without P14 | [Server and compiler measurements](../performance/results/2026-12-17/puro-compiler/todo-p14/README.md) verified 21,393,648 requests. Direct P9 + P10 + P11 and P14 produced identical PURO executables. Async LLVM emission took 52.10 and 57.39 ms respectively. At 1,024 clients native PURO used 28.98 MiB versus 50.16 MiB for Hyper. Native COLI only used 29.02 MiB and had comparable throughput. |
| In-memory Todo | [Backend without PostgreSQL](../performance/results/2026-12-17/puro-compiler/todo-memory/README.md) measured 1.55× paired throughput for full CRUD and 1.59× for repeated reads and edits with PURO over COLI in memory. At 1,024 Unix socket streams the longer run gained 6.93% over COLI and matched Hyper within the observed variation. |

## Compiler in Clust experiment

The [porting and measurement protocol](research/compiler-in-clust.md) defines the historical controls. The following records preserve the original source paths, host identity and test counts for reproduction. See the [research backlog](#research-backlog) for future work.

### Porting milestones and controls

| Field | Value |
| --- | --- |
| State | `PASS` C1 through C8 on the recorded macOS ARM64 corpus. Clust builds itself with PURO and is the default application compiler. Rust provides bootstrap and fallback. C9 is open. The first series misses the strict workload target. |
| Branch | `compiler/puro-rewrite-compiler-on-clust-test` |
| Frozen Rust control | `1fcb467c05262b6a9539cca29259ff76305bf66c` |
| Matched compiler R | [Host comparison](../performance/puro-compiler/checkpoints/c5/verification-host.json) |
| Last verified point | C1 passed 173 requests and C2 passed [2,336 comparisons](../performance/puro-compiler/checkpoints/c2-lexer/lexer.json) per native mode. C3 matched [3,329 frames](../performance/puro-compiler/checkpoints/c3-link/linked.json) and [1,435 file commands](../performance/puro-compiler/checkpoints/c3-link/commands.json) per mode. Of 1,431 package comparisons, 222 produced linked trees and 1,209 matched expected rejections. C4 matched [integer, layout and storage primitives](../performance/puro-compiler/checkpoints/c4/primitives.json). The [compiler source comparison](../performance/puro-compiler/checkpoints/c4/self-hir.json) matched 11,156 inputs per mode. It includes all 1,471 provisional functions in the test compiler and 1,462 in the file driver. The [file rerun](../performance/puro-compiler/checkpoints/c4/self-hir-commands.json) matched 1,541 commands per mode. The typed layout probe matched 1,990 nested shapes. The expanded [lexer rerun](../performance/puro-compiler/checkpoints/c3-modules/regressions.json) passed 2,339 inputs. |
| Control flow | [16,271 framed checks](../performance/puro-compiler/checkpoints/c5/flow.json) and [1,560 file commands](../performance/puro-compiler/checkpoints/c5/flow-commands.json) per mode. The compiler and driver matched 150,769 and 142,620 blocks respectively, including ordered calls, cleanup scopes, liveness and definite initialization. The [graph solver](../performance/puro-compiler/checkpoints/c5/calls.json) matched 66,058 cases per mode. |
| Result origins | [18,852 requests](../performance/puro-compiler/checkpoints/c5/origins.json) and [1,602 file commands](../performance/puro-compiler/checkpoints/c5/origins-commands.json) per mode. Initial result inference matched 1,964 functions in the test compiler and 1,872 in the file driver. |
| Task and shared operations | [19,336 inputs](../performance/puro-compiler/checkpoints/c5/tasks.json) and [1,672 file commands](../performance/puro-compiler/checkpoints/c5/tasks-commands.json) per mode. The provisional origin pass matched 1,983 test compiler functions and 1,891 file driver functions. Constructor consumption now skips the implicit receiver. |
| Dispatch | [19,561 inputs](../performance/puro-compiler/checkpoints/c5/dispatch.json) and [1,705 file commands](../performance/puro-compiler/checkpoints/c5/dispatch-commands.json) per mode. The [frozen inventory](../performance/puro-compiler/checkpoints/c5/dispatch-inventory.json) matched all seven provisional phases on 96 of the 103 programs accepted by the host. |
| Storage layouts | [19,652 inputs](../performance/puro-compiler/checkpoints/c5/layouts.json) and [1,718 file commands](../performance/puro-compiler/checkpoints/c5/layouts-commands.json) per mode. [All 103 host-accepted roots](../performance/puro-compiler/checkpoints/c5/layouts-inventory.json) matched all seven provisional phases and four command summaries. Six additional generated cases matched syntax rejections and require corrected fixtures. |
| Write dependencies | [22,753 requests](../performance/puro-compiler/checkpoints/c5/writes.json) and [1,937 commands](../performance/puro-compiler/checkpoints/c5/writes-commands.json) per mode. [103 host-accepted roots](../performance/puro-compiler/checkpoints/c5/writes-inventory.json) matched nine structured comparisons and five command summaries. The six corrected examples reached the write pass. This run holds the typed graph fixed. |
| Storage and result feedback | [22,972 requests](../performance/puro-compiler/checkpoints/c5/feedback.json) and [1,972 file commands](../performance/puro-compiler/checkpoints/c5/feedback-commands.json) per mode. The [inventory](../performance/puro-compiler/checkpoints/c5/feedback-inventory.json) matched ten structured phases and five summaries for all 103 accepted roots. Against the integrated Rust checker, function order and exported write dependencies matched 2,141 compiler functions and 2,119 driver functions. A matching write projection does not validate every call or certify MIR. |
| Structural checks and direct loans | [25,031 inputs](../performance/puro-compiler/checkpoints/c5/verification.json) and [2,119 file commands](../performance/puro-compiler/checkpoints/c5/verification-commands.json) per mode. [All 103 accepted roots](../performance/puro-compiler/checkpoints/c5/verification-inventory.json) matched ten phases and five summaries. The [95 graph checks](../performance/puro-compiler/checkpoints/c5/verification-graphs.json) cover invalid structure, call ownership and exit cleanup. The [native return tests](../performance/puro-compiler/checkpoints/c5/verification-ownership.json) exercise the host fix for owning results with small mutable parameters. |
| Borrowed call results | [25,411 inputs](../performance/puro-compiler/checkpoints/c5/returned-borrows.json) and [2,195 file commands](../performance/puro-compiler/checkpoints/c5/returned-borrows-commands.json) per mode. [All 103 accepted roots](../performance/puro-compiler/checkpoints/c5/returned-borrows-inventory.json) matched ten comparisons and five summaries. [95 graph checks](../performance/puro-compiler/checkpoints/c5/returned-borrows-graphs.json) passed again. The integrated write projection matched 2,172 compiler functions and 2,150 driver functions. A unique returned loan now follows its actual argument and field path through nested calls. |
| Loan provenance and cleanup | [27,083 inputs](../performance/puro-compiler/checkpoints/c5/provenance.json), [2,531 file commands](../performance/puro-compiler/checkpoints/c5/provenance-commands.json) and [130 graph checks](../performance/puro-compiler/checkpoints/c5/provenance-graphs.json) per mode. [All 103 accepted roots](../performance/puro-compiler/checkpoints/c5/provenance-inventory.json) matched. The [Clust implementation](../performance/puro-compiler/README.md#loans-across-control-flow-and-storage) follows multiple origins through branches, back edges, reborrows, stored components, constructor writes, returned products and known single indirect targets. Destructor observations can extend a loan until replacement or cleanup. Status and diagnostic bytes matched both public Rust compilers on [329 programs](../performance/puro-compiler/checkpoints/c5/provenance-controls.json). The integrated write projection matched 2,291 compiler functions and 2,269 driver functions. |
| Callable source sets | [27,723 inputs](../performance/puro-compiler/checkpoints/c5/callable-unions.json), [2,659 file commands](../performance/puro-compiler/checkpoints/c5/callable-unions-commands.json) and [137 graph checks](../performance/puro-compiler/checkpoints/c5/callable-unions-graphs.json) per mode. [All 103 accepted roots](../performance/puro-compiler/checkpoints/c5/callable-unions-inventory.json) matched. The [body checker](../performance/puro-compiler/README.md#multiple-targets-of-a-function-value) joins conditional targets, propagates them through copies and parameters and retries mutable bindings. The 64 new cases include [30 previously missed rejections](../performance/puro-compiler/checkpoints/c5/callable-unions-before.json). Public status and diagnostics matched both Rust compilers on [537 programs](../performance/puro-compiler/checkpoints/c5/callable-unions-controls.json). The integrated write projection matched 2,326 compiler functions and 2,304 driver functions. |
| Semantic analysis and verified MIR | The [Clust checker](../performance/puro-compiler/README.md#c4-and-c5-file-checking) matched [28,367 phase requests](../performance/puro-compiler/checkpoints/c5/verified-check.json) and [2,663 file probes](../performance/puro-compiler/checkpoints/c5/verified-check-commands.json) per mode. The [181 graph checks](../performance/puro-compiler/checkpoints/c5/verified-check-graphs.json) cover structural and call validity, cleanup, provenance, suspension, contract changes and index guards. The compiler and file driver matched 2,423 and 2,406 functions through feedback. |
| Public `check` | [5,343 CLI comparisons](../performance/puro-compiler/checkpoints/c5/verified-check-public.json) per mode matched the Rust host byte for byte, including 2,206 successes and 3,137 failures. All [103 accepted roots](../performance/puro-compiler/checkpoints/c5/verified-check-inventory.json) matched ten phases and five file summaries. The [additional controls](../performance/puro-compiler/checkpoints/c5/verified-check-controls.json) include both assembled Todo programs and 48 decimal rounding boundaries. For one extra array constant the Rust adapter lacks aggregate value encoding in three intermediate views. The public result and eight available views matched. |
| Baseline LLVM | [Both Clust drivers](../performance/puro-compiler/checkpoints/c6/build.json) matched R on all 109 inputs with [checked](../performance/puro-compiler/checkpoints/c6/checked.json) and [wrapping](../performance/puro-compiler/checkpoints/c6/wrapping.json) arithmetic. Each of the four runs emitted 101 byte-identical LLVM modules and reproduced eight rejections. Clang assembled every success and both drivers produced identical objects for each target setting. The two assembled Todo programs were compiled only. |
| Native behavior | The [file build tests](../performance/puro-compiler/checkpoints/c6/native.json) passed 50 cases per driver, including linked C clients, faults, cleanup, continuations, source protection and tool failures. [All 181 graph tests](../performance/puro-compiler/checkpoints/c6/graphs.json) and [5,343 public checks](../performance/puro-compiler/checkpoints/c6/public-check.json) passed per mode, including all three compiler roots. [Reproduction and scope](../performance/puro-compiler/README.md#c6-baseline-llvm-and-native-builds). |
| PURO target modes | The [mode and overflow matrix](../performance/puro-compiler/checkpoints/c7/corpus.json) matched R on all 109 inputs per generation, with 1,744 comparisons each. This covers default, optimize, analyze and off with both overflow settings and separate explanation runs. Every configuration emitted 101 byte-identical LLVM modules and matched eight refusals. Analyze retained baseline IR. Clang assembled [256 distinct per-root modules](../performance/puro-compiler/checkpoints/c7/inventory.json). |
| Compiler input | [Separate explanation runs](../performance/puro-compiler/checkpoints/c7/self.json) matched all 414,884 lines from R and C-on, including 3,902 function decisions. R's two compiler builds differ in one LLVM line. Optimize adds `alwaysinline` to [the lexer's starts function](../compiler/src/syntax/lexer.cl). This establishes a code generation difference only. |
| Bootstrap | The [build record](../performance/puro-compiler/checkpoints/c8/build.json) identifies six native builds. C-on, S2 and S3 match byte for byte in LLVM IR, object code and executable. The last two generations compile the same sources without R. A changed `check` message produced a different binary and the expected new behavior in both edited generations. Their IR, objects and executables also matched each other. |
| Native integration | The [execution tests](../performance/puro-compiler/checkpoints/c8/tests.json) passed on C-off, C-on, S2 and S3. Each passed 194 graph and proof checks, 60 file and project CLI cases, 50 native cases in each of two target modes, 18 additional region cases, five HIR/MIR controls, 786,432 operand pairs per guard configuration, three database kernels with five seeds and two Todo clients. The [public check rerun](../performance/puro-compiler/checkpoints/c8/public-check.json) matched R on 5,343 inputs per host mode, including 3,137 refusals. The Rust control passed the 47 `puro_` command tests. |
| Scope | [Reproduction and dependencies](../performance/puro-compiler/README.md#c7-and-c8-reproduction). The port targets native applications and the tested manifest schema on macOS ARM64. It uses a POSIX C adapter, Clang and an archiver for static libraries. Async applications link the prebuilt runtime. Todo tests use deterministic transport and PostgreSQL peers. General TOML compatibility, bounded evaluation, the legacy backend, LSP and rewriting the runtime are outside this result. |
| C9 first series | [Report and limitations](../performance/results/2026-12-17/puro-compiler/README.md) and [417 command series](../performance/results/2026-12-17/puro-compiler/commands.csv) with 12 paired rounds each. Of 101 successful LLVM emissions in the fixed corpus, 85 passed both time and peak RSS against R, ten regressed and six were inconclusive. The four time regressions were Todo workloads. The [project runs](../performance/results/2026-12-17/puro-compiler/builds.csv) include clean and edited builds through linking. |
| Full compiler workload | All four warm-ups emitted the same 195,556,369-byte LLVM module. [Raw observations](../performance/results/2026-12-17/puro-compiler/self/emit-llvm/warmup.json) are single runs. They establish output equality only. |
| C9 controls | Both projects passed the [1.50 application build budget](../performance/results/2026-12-17/puro-compiler/ceiling.csv) on clean and edited builds. The [derived controls](../performance/results/2026-12-17/puro-compiler/README.md#ownership-and-lifetime-limits) found a weak-vector drop wrapper discrepancy outside the frozen corpus. Tested execution and double-panic behavior matched. General strong shared owners and borrowing the parent's buffer across a spawned task remain unverified. |
| PURO research | [P7 attribution](../performance/results/2026-12-17/puro-compiler/p7/README.md) led to the [P8 static plans](../performance/results/2026-12-17/puro-compiler/p8/README.md), [P9 lifetime experiments](../performance/results/2026-12-17/puro-compiler/p9/README.md), [P10 layout experiment](../performance/results/2026-12-17/puro-compiler/p10/README.md) and [P11 planning reuse](../performance/results/2026-12-17/puro-compiler/p11/README.md). Keep rounded P8 and restricted P9 as separate controls. P9 and P10 together reduced paired peak RSS by 6.41% against P8 on the compiler input. In the P11 session, P10 and P11 together reduced paired peak RSS by 9.92% and time by 0.89% against restricted P9. The [P13 comparison](../performance/results/2026-12-17/puro-compiler/p13/README.md#time-and-process-memory) measured 20.49% lower paired RSS and 1.01% less LLVM emission time for the triple against rounded P8 on the compiler. Four smaller inputs had higher RSS under the selected plan. The [P14 validation](../performance/results/2026-12-17/puro-compiler/p14/README.md#where-the-ranking-fails) showed that source spelling alone cannot reliably predict which phase sets the peak. RSS variability remains open. These comparisons do not replace C9 timings against Rust. |
| Next action | Continue [C9 measurements](todo/compiler-performance.md). The [weak-vector IR discrepancy](todo/weak-vector-unwind.md) has a tested fix on the global PURO branch. |
| Saved work | Last complete local snapshot `performance/puro-compiler/checkpoints/archives/p14-cost-calibration.tar.gz`. The [lexer measurements](../performance/results/2026-12-16/puro-compiler/README.md) remain phase-only results. |

Keep focused regressions and compare each phase with the matched Rust implementation before publishing new timings.

| Gate | Deliverable | Evidence required to advance |
| --- | --- | --- |
| C0 | Frozen Rust compiler, manifest, differential runner and save/restore procedure | Repeatable reference output, deliberate mismatch detected, snapshot restored and verified in a fresh directory |
| C1 | Native capability probes and source model | Checked native binaries with PURO off and on, byte positions, Unicode locations, diagnostics and required data shapes verified |
| C2 | Complete lexer | Ordered tokens, values, spans, errors and recovery match the Rust frontend, including the short UTF-8 input sweep |
| C3 | Parser and module loader | Strict `syntax`, trusted library parsing, resolved modules, visibility and diagnostics match |
| C4 | Semantic primitives, syntax preparation, types and HIR | Matching layouts, instantiations and provisional pass records. Publish `check` success only after C5 verification. |
| C5 | MIR, COLI, contract convergence and verification | Full `check` parity, unsafe programs rejected, invalid MIR refused, cleanup and suspension evidence preserved |
| C6 | Native baseline emission and driver | `off` IR, linked programs, faults, cleanup, ABI and native refusal behavior match |
| C7 | PURO in the port | Analysis, verified rewrites, rejected candidates and default emission match the reference for each target mode |
| C8 | Native compiler integration and bootstrap | File and project commands tested, the port builds itself twice, generated behavior and deterministic output compared |
| C9 | Performance and limits report | Per-workload correctness, time, peak memory, build costs, controls and uncovered ownership cases published together |

Each gate can have several independently checked slices. Save progress after each slice. The [build budget](#build-time-and-code-size-budget) and the stricter compiler workload targets are separate. A partial port can provide phase measurements only.

## Deep optimization checkpoints (15 December 2026)

| Step | Status and acceptance criteria |
| --- | --- |
| 0. LLVM worker phases | Implemented for eligible direct loop calls from resumable functions. Verify repeated calls, local copies, copy-out, original fault location and owner cleanup. |
| 1. Panic effects | Implemented for direct scalar calls, including recursive groups. Reject unknown operations, indirect calls, foreign calls, resource cleanup and potential traps. Keep checked arithmetic guards. |
| 2. Loop reductions and unrolling | Implemented bounded period-based unrolling for wrapping fixed-array sums. The hint uses modulus / gcd(modulus, stride). [Nonperiodic reductions](todo/loop-optimization.md) remain open. |
| 3. SIMD and constant arithmetic | Implemented AArch64 SIMD hints and wrapping 64-bit scaled addition for selected Array and Vec loops. Checked arithmetic keeps its original path. See the [target and loop study](todo/loop-optimization.md). |
| 4. Aliasing and invariant motion | Implemented for plain read-only array kernels with a unique COLI origin per access. Hoist descriptors while retaining per-input bounds checks. Mutable, escaping and ambiguous origins keep the original path. ARM64 dot products request independent accumulators. |
| 5. Compilation cost | Implemented dependency-based return inference and reuse of the checker’s verified MIR in the CLI. The checker shares generic syntax and reuses COLI validation for the same immutable MIR. Simple owned returns bypass provenance propagation. Transformed backend MIR still undergoes verification. See the linked report for end-to-end build timings. See [LLVM and linker profiling](todo/llvm-build-cost.md). |

See [measured loop and panic results](../performance/results/2026-12-15/deep-optimizations/README.md) for baseline, paired samples and limitations.

LLVM resume status 7 transfers a separately allocated packet through the worker pool. Only copied numeric arguments and plain results cross the boundary. The owner retains the frame and commits the result after success. The packet allocator symbol requires a matching prebuilt runtime. Rebuild both profiles with `cargo build -p clust -p clust-runtime` and the same command with `--release`. See [worker dispatch costs](todo/worker-mobility.md).

On macOS ARM64, fib(40) took 340.05 ms on 546f8dd, 254.26 ms after scalar panic analysis and 263.84 ms with Rust. These are medians of 12 timed processes after one warm-up, rotating the first binary each round. Clust used release mode and Rust used opt-level 3, both with overflow checks off. Each process returned 200. This is a local comparison of one workload.

## What happens when Clust builds a program today

The frontend resolves modules and types. COLI infers ownership, loan and return contracts over control flow with success and unwind edges. Final MIR passes verification before PURO can plan changes. The compiler emits textual LLVM IR. Clang optimizes and links it. File and manifest builds can also produce objects and static archives. Unsupported native programs report an error. For a comparison or additional coverage, explicitly select the Rust implementation with `--by-rust-compile`. It can emit Rust when LLVM coverage ends, so use `emit-llvm` to compare native output directly.

| Area | Current implementation | Remaining boundary |
| --- | --- | --- |
| Interface dispatch | A plain interface parameter introduces an independent hidden type parameter. A forwarding summary can carry its identity through immutable aliases, agreeing conditional arms, call chains and single-candidate self recursion. | Constructor-to-field propagation, mutually recursive groups, heterogeneous collections, specialization budgets and separately compiled callers. |
| Ownership and cleanup | The backend records successful initialization order. Moves retire the source ownership record. Scope exit destroys live roots from inner scopes outward, newest first within a scope. If replacement fails while dropping the old value, the incoming value also needs cleanup. Generated drop glue destroys nested fields, tuples, fixed arrays and enum payloads; a class with resource fields keeps a liveness bit per field, which drives field replacement, field moves and constructor failure; moved-out enum payloads and fixed-array elements have per-owner drop flags. | Replacing resource elements through borrowed aggregates or nested computed projections, and nested computed moves. |
| Strings and arrays | A native String starts with a descriptor over static UTF-8 bytes. A nonempty append materializes writable contiguous storage. Subsequent appends can reuse capacity. Fixed arrays lower to LLVM arrays. Growable arrays keep a pointer, length and capacity. Managed elements use the initialized prefix for cleanup and borrowed element access. | General borrowing decisions, retention across suspensions and alternative layouts that preserve element cleanup. |
| Weak identity | An expected type such as `weak Node` creates the observer. For supported concrete classes, an observed payload has a stable address even when array storage moves. Lookup checks a generation, and destruction invalidates the observer before entering user code. | Inherited identity and weak captures across all supported task transitions. |
| Application pointers and FFI | Native scalar pointer access requires `unsafe*`. LLVM supports scalar pointer imports and exports, call-scoped C byte buffers and a subset of scalar values. | Typed foreign handles, asynchronous buffers and explicit retention contracts beyond a synchronous loan. |
| Async and concurrency | LLVM emits a resume entry and a stable frame containing the MIR program counter, locals and cleanup state. The prebuilt runtime drives yield, timers and nested calls. Direct suspended calls can return an owner. A fault resumes the caller on its MIR unwind edge. [Frame emission](../compiler/src/llvm/ir_frames.cl) supports eligible suspended children, joins and cancellation. The Clust runtime also accepts v3 file and TCP requests. | Synchronous spawn targets, I/O on the v1/v2 LLVM path and worker transfer outside the proven cases. |

The [Clust source map](../compiler/src/README.md) links each stage of the primary implementation. Rust reference entry points include [interface summaries](../compiler/rust/core/src/check/interface_parameters.rs), [ordered cleanup](../compiler/rust/core/src/llvm/cleanup.rs), [strings](../compiler/rust/core/src/llvm/string.rs), [vectors](../compiler/rust/core/src/llvm/vector.rs), [weak identity](../compiler/rust/core/src/llvm/weak.rs), [frame lowering](../compiler/rust/core/src/llvm/frame.rs) and [runtime ABI](../runtime/src/native_frame.rs).

## Remaining checkpoints and exit tests

[Native backend coverage](todo/native-backend-coverage.md) defines the application scope. The task files contain the detailed exit checks.

| Checkpoint | Current status | Work and exit tests |
| --- | --- | --- |
| 1. Comparison corpus | Established for the frozen inputs. Extend coverage as valid cases are added. | [Differential corpus](todo/native-corpus.md) |
| 2. Aggregate cleanup | Mostly implemented. See [cleanup status](#checkpoint-2-status). | [Nested moves and borrowed replacement](todo/aggregate-cleanup.md), [element destruction](todo/element-destruction.md) |
| 3. Weak and foreign boundaries | Concrete identity and scoped C buffers work. Native inherited identity works for the base-view fixture. Typed retention and broader lifetime coverage remain open. | [Inherited identity](todo/inherited-weak-identity.md), [weak faults](todo/weak-vector-unwind.md), [foreign contracts](todo/foreign-contracts.md) |
| 4. Interface inference | Forwarding works for a subset of calls. | [Long-range inference](todo/interface-inference.md) |
| 5. COLI storage | Partial. Lifetime and escape proofs constrain legal choices. | [COLI representations](todo/coli-storage.md) |
| 6. Runtime operations | Supported frames handle yield, timers, spawn, join and cancellation. Some frame shapes and requests remain unsupported. | [Spawn signatures](todo/native-spawn.md), [file requests](todo/native-file-io.md), [nested TCP frames](todo/nested-continuations.md) |
| 7. Native acceptance | Open. The full packaged suite and network gate remain outstanding. | [Scalar output](todo/scalar-output.md), [release and service acceptance](todo/native-acceptance.md) |

### Checkpoint 2 status

Drop glue ([glue.rs](../compiler/rust/core/src/llvm/glue.rs)) is one internal function per droppable type: the type's own destructor first, then fields in declaration order, array elements in index order and the active enum payload. Glue functions share the caller's fault flag: a failing part sets it and cleanup goes on; a second failure, or any failure when the caller is already unwinding, calls `abort`. This is the interpreters' rule (the first panic is kept, a second is `DoublePanic`).

A class whose fields own resources has an `i64` liveness mask after its fields (inside the heap payload for a weak target). A store into such a field drops the live old value first; if that fails, the new value is stored, dropped and the frame unwinds with the field vacant. Moving a field out clears its bit. In a constructor each field write also takes a stamp from the frame's initialization clock; when the constructor unwinds, the live fields are dropped newest first, and the user `drop` never runs. Moving a part out of an enum payload, tuple or constant array element sets a per-owner flag byte, stored in the native frame for resumable functions; the owner's glue then walks the value and skips moved parts.

A class with owning fields currently requires at most 64 total fields. Larger layouts are rejected before constructing the field mask.

The [native vector backend](../compiler/rust/core/src/llvm/vector.rs) uses the length as the count of initialized elements. A successful push publishes its slot before advancing the length. A failed push releases the incoming owner. Pop transfers the final slot out of the prefix. Set commits its replacement before dropping the displaced value, as in the bundled storage contract. On bounds failure it destroys the unused argument. Clear and destruction retire the prefix before running element cleanup in index order. Clear retains capacity. Destruction frees the backing buffer. The buffer reports its first fault after cleaning up the remaining slots. A second fault aborts. A class may contain owned strings and arrays, including through an active enum variant. The field planner excludes nested destructors and observed identity from packed layouts.

The [107-input host comparison](../performance/puro-compiler/checkpoints/c1-001/resolution.json) uses the frozen example and performance sources with application Rust tools disabled. The original 95 successful inputs retain byte-identical IR in each mode. Four additional examples emit and run natively.

- `owned_buffer`, `clust_animals`, `clust_continuations_resources` and `clust_iteration` pass in both host execution modes.
- `file_read` and `file_write` stopped at `unsupported native aggregate element` in the reference backend. The SYS8 v3 path now lowers both programs.
- `clust_weak_identity` now prints 1 and 9 and returns 14 on native LLVM. The Rust LLVM emitter still needs a concrete target.
- `tcp_echo` requires the SYS8 v3 path for native I/O. Four separate performance source fragments fail standalone checking, as in C0.

Element replacement and remaining limits:

- Direct constant- or computed-index replacement in a locally owned fixed array of up to 64 elements now uses the same per-owner flags as partial moves. The old element is marked vacant before destruction and the flag is cleared after successful assignment. If destruction fails, the incoming value is destroyed and owner cleanup skips the vacant slot. Arrays with a computed write or move use one flag byte per element in index order; constant-only writes retain sparse flags. Bounds failure occurs before evaluating the incoming value. Direct fields of locally owned tuples use sparse flags keyed by field position, including when scalar and resource fields are mixed. Nested tuple fields and constant array indices share this path-based tracking. Repeated writes to a leaf reuse its flag; sibling leaves have independent flags. Borrowed owners, nested computed indices and overlapping parent/child replacement paths remain outside this extension.
- Moving a whole element from a locally owned fixed array of up to 64 elements marks the selected slot vacant after the bounds check. Returning that owner transfers cleanup to the caller. An out-of-bounds move leaves every slot live. Nested computed projections and moves through borrowed arrays remain unsupported.

The benchmarks in `performance/bench` produce identical LLVM IR and binary sizes before and after. Examples that already lowered are unchanged too.

### Checkpoint 6 implementation plan

The original task-handle, spawn, join and cancellation sequence now works for the supported subset. The [native frame implementation](../runtime/src/native_frame.rs) and [continuation reference](../runtime/src/continuation.rs) document the current protocol. The remaining work is tracked in [native spawn](todo/native-spawn.md), [worker mobility](todo/worker-mobility.md), [file I/O](todo/native-file-io.md) and [nested continuations](todo/nested-continuations.md). The [runtime port](#system-subset-and-runtime-port) supplies a second implementation and the v3 I/O path.

## Tracked language-surface changes

15 December 2026. The static baseline accepts struct, fn methods, square literals, separate Clone and Copy derivations, and divergent results (`!` and `async !`). Read-only parameters reject promotion. Generic constraints remain distinct through forwarding.

| Feature | Implemented | Boundary |
| --- | --- | --- |
| Shared state | Local scalar slots, atomic word updates, mutex-protected nested records, snapshot reads and conditional commits | Integer and boolean literals, matching ordered record fields and immutable handle parameters. No arbitrary object graphs or escaping callbacks. |
| Arrays | Typed growable literals in bindings, explicit returns and direct calls to same-module non-generic functions. Growth through local aliases selects vector storage. Fixed arrays and `Array<T>` copy Copy-only elements independently, including through a generic bound. | Literals without a vector requirement retain fixed storage. Inference is lexical and may require an explicit element type. Native growable arrays can own elements with destructors. Managed elements require borrowed reads and ownership transfer on insertion. |
| Immutable string | Byte equality, copy, length, indexing, prefix and suffix checks, UTF-8 checked slices and concatenation. Literal joins fold before MIR. LLVM slices reuse the input bytes. | Dynamic joins retain their backing bytes until executable shutdown. The growable `String` builder remains separate. |

The frontend treats a bare handle use as possible publication. A shared operation loads a snapshot, runs its restricted body without holding a lock and conditionally replaces the entire state. Failed arithmetic cannot publish a draft. Native task frames support spawn, join and cancellation. Published handles share reference-counted storage. Scalar updates use atomic compare-exchange. A record uses one mutex across all field paths. Direct scalar helpers in callbacks must pass a transitive check that excludes cycles, loops and external effects.

See the [behavior tests](../compiler/rust/core/tests/behavior_revision.rs) and [task tests](../cli/tests/commands/native_continuations.rs). Open work covers [capability dispatch](todo/capability-dispatch.md), [shared payloads](todo/shared-state.md), [effect inference](todo/effect-inference.md) and [dynamic string retention](todo/string-retention.md).

The [declaration revision](semantics/declarations.md) is pending a [toolchain and conformance audit](todo/declaration-revision.md).

These source-level changes follow accepted decisions. They are independent of the backend checkpoints and can land at any point before checkpoint 7.

| Item | Implementation work | Evidence required to close |
| --- | --- | --- |
| Remove views from application source | Done. The application grammar rejects `ref` and `ref var` patterns with `E0109`, so a view can no longer be declared or rebound. Internal views for COLI, base-class views and closure captures remain. The `views`, `borrowed_classes`, `borrowed_results`, `borrowed_storage`, `borrowed_storage_write`, `enum_refinement` and `storage_modes` examples and their targets use plain bindings and keep their exit codes. A value-type `var x: T` parameter is a mutable borrow of the caller's place; immutable and temporary arguments are rejected with `E0317`. | Done: the CLI and language server reject each removed form; a value-type `var` parameter updates the caller in the LLVM backend, the Rust fallback, the HIR and MIR interpreters, and through `(var T) => R` function values. |
| Disjoint array elements in one call | Done. `f(v[i], v[j])` on a fixed-size array is accepted when the places differ only by indices; `mir::disjoint` inserts an `assert_disjoint` check that panics with the source of both arguments, omitted for distinct constants and `i`/`i + k`. Supported by the LLVM backend, the Rust fallback and both interpreters. | Done: `var_parameters` and CLI tests cover acceptance, the trap in every backend and static rejection of `v[i], v[i]`; in a 20M-call loop the check is within measurement noise (290 ms with it, 310 ms with it removed by hand, 280 ms with a manual copy of the read argument; Rust `split_at_mut` 220 ms). |
| Array assignment | Partial. See the [assignment rules](semantics/behavior.md#assignment-and-authority). | [Alias and explicit copy tests](todo/array-assignment.md) |

## Build-time and code-size budget

**Initial ceiling: +50% end to end.** Evaluate each workload and build mode independently. Let `P` be median wall time with PURO, `C` Clust with planning disabled on the same revision, and `R` equivalent ordinary Rust. Require `P / C <= 1.50` and, where a matched Rust build exists, `P / R <= 1.50`. With both references the limit is `1.50 × min(C, R)`. For example, 800 ms in Clust and 1,000 ms in Rust allow 1,200 ms. Report missing comparisons explicitly. A Clust-only pass leaves Rust parity unverified.

- Measure clean release builds from empty project outputs and incremental release rebuilds after the same small behavior-changing edit. Restore the same warmed project state before each edit. Include the full command through linking, even if a tool rebuilds everything. Exclude toolchain installation, compiler construction and dependency downloads.
- Pin hardware, toolchains, dependency versions, target CPU, parallelism, optimization and safety settings. Use prebuilt matching runtimes. Rotate build order after a warm-up and collect at least nine timed runs per case. Publish raw times, medians, spread, commands and revisions. Keep the P0 reference to expose regressions shared by both Clust modes.
- Use `CLUST_COMPILER_TIMINGS` for diagnosis. Separate analysis, planning, verification, LLVM and linking where available. Include downstream costs in the ceiling. A faster clean build cannot offset a failed edit build.
- Cap specialization count per generic function and use a uniform representation on exhaustion. Record fallback counts and binary size. If either ratio exceeds the ceiling, reduce search, reuse summaries or disable the costly rule and remeasure before rollout. After passing, reduce overhead toward 1.00× without losing verified gains.

Fault sites (done): every panic site calls one cold `@clust.fault(ptr site)` handler with a constant `{ origin, line, column }`, and `main` formats `file:line:col: Clust panic` only when it reports, so release and debug builds keep the same message. Before, each site stored its own formatted string through an inline load/select/store. Over 48 examples and benchmarks, `__text + __const + __cstring` fell from 42,438 to 38,230 bytes at `-O3` (−10%) and from 2,413,387 to 1,409,198 bytes at `-O0` (−42%); run time is unchanged (`promote_param` 0.15 s, `axpy_var` 0.16 s, `collatz` 0.33/0.34 s).

Debug builds (done): the LLVM backend compiles debug builds with `clang -Og` instead of `-O0`. Clust emits no debug information yet, so `-O0` preserved nothing a debugger could use; `-Og` keeps frames and call order while running `mem2reg`, SROA and simple folding. Debug run time against `-O0` and Rust `opt-level=0`: `collatz` 2,976 → 373 ms (Rust 947), `axpy_var` 3,479 → 185 ms (1,386), `array_sum_var` 2,409 → 134 ms (1,108), `promote_param` 2,532 → 160 ms (588), `scalar_writeback` 4,878 → 560 ms (1,883), `vec_reuse` 20 → 21 ms (122). The clang step for 51 examples and benchmarks takes 3.14 s instead of 2.28 s (about 17 ms more per program). When debug information is added, revisit whether `-O0` is needed for stepping.

Pointer attributes (measured, not added): `nonnull`, `align`, `captures(none)` and `dereferenceable` on by-reference parameters, and `noalias` on `Vec` parameters, changed neither machine code nor run time on 21 benchmarks; see [vector axpy and aliasing attributes](../performance/bench/README.md#vector-axpy-and-aliasing-attributes). Add them only with a benchmark that shows a gain.

Large array literals (closed): MIR lowering created one temporary local and one block per literal element, and the per-block initialization and COLI states grew with the number of locals, so pass 3 was quadratic in the literal size. Constant elements and immutable copyable locals are now aggregate operands directly; the LLVM backend emits an all-constant aggregate larger than 16 bytes as a private global copied with `memcpy`, folds constant elements of other aggregates into one constant, and copies large `Use` operands with `memcpy` instead of a first-class load and store. Contract pass 3 for a literal of 256 / 1,024 / 2,048 / 4,096 `i64` elements: 130 ms / 2.38 s / 9.72 s / — before, 1.8 / 2.8 / 3.7 / 5.2 ms after; 1,024 copies of one immutable local: 2.41 s → 6.2 ms. `array_sum_readonly` pass 3 is 4.6 ms (was 2.45 s) and `axpy_var` 7.4 ms (about 10 s). `clang -Og` for the 4,096-element program fell from 1.39 s to the same time as a small program; run time of the benchmarks is unchanged.

## Toolchain dependency

The backend emits textual LLVM IR and invokes an external Clang (`CLUST_CLANG`) to optimize and link. This is the accepted dependency for the first release. Linking LLVM as a library, to remove the separate Clang requirement and the textual IR round trip, is a later goal and is not part of these checkpoints.

## Verification already performed

A native async regression built an application with both application Rust tools unavailable. Its child yielded, returned an owned object, and the caller replaced its previous object. Output was `AB` and exit status was `7`, checking both destructor calls. The non-TCP CLI suite also passed 60 tests at an earlier checkpoint. Later frame changes received focused regression tests. A full run of the final revision and the network gate remain open. [Async regression tests](../cli/tests/commands/native_continuations.rs) · [LLVM CLI regression tests](../cli/tests/commands/published_examples_and_benchmarks.rs)

| Workload on arm64 macOS | Clust median | Rust median | Output check |
| --- | ---: | ---: | --- |
| Collatz, five timed pairs after warmup | 215.9 ms | 215.4 ms | Both returned 54 |
| Vec growth and capacity reuse, nine timed pairs after warmup | 10.43 ms | 14.14 ms | Both printed 332701564844113920 |

These are process elapsed times for two workloads. The application-level comparison is still open. [Benchmark sources, flags and ranges](../performance/bench/README.md)

To reproduce the owned-return check from the repository root, first build the compiler and its matching runtime archive, then run the CLI regression:

```sh
cargo build --locked -p clust -p clust-runtime
cargo test --locked -p clust --test commands llvm_continuations_return_resources_without_application_rust
```

The test harness uses Cargo to run the test itself and disables Cargo and rustc for the child application build. For the original seven-stage design and broader language status, see the [migration plan](native-compiler-plan.md) and [implementation status](implementation-status.md).
