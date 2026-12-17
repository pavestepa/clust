# Compiler in Clust experiment

The [active source and bootstrap](../../compiler/README.md) now live in `compiler/`. These scripts and receipts document the original experiment. Use the matching snapshots for pinned paths, hashes and historical host builds. See the [current defaults](../../docs/cli.md#commands) and [open studies](../../docs/native-compiler-checkpoints.md#research-backlog).

Read the [protocol](../../docs/research/compiler-in-clust.md) and
[current handoff](../../docs/native-compiler-checkpoints.md#compiler-in-clust-experiment)
before working on this experiment. The original Rust control is frozen. The current Rust host implements [managed token storage](checkpoints/c1-001/README.md).

## Current source layout

The primary [source map](../../compiler/src/README.md) lists the compiler phases. For a tool below that takes the historical flat package as input, run `python3 compiler/bundle.py --stage performance/puro-compiler/clust` from the repository root after changing any Clust compiler module. This ignored directory contains only staged inputs. The normal Cargo build uses a separate private package. Historical checks that pin the Rust control, compiler source, adapter or LLVM hashes require their original snapshot.

## C0

From the repository root, using Python 3.9 or later and the cached Rust dependencies:

```sh
python3 performance/puro-compiler/lab.py prepare
python3 performance/puro-compiler/lab.py selftest
python3 performance/puro-compiler/lab.py oracle-test
python3 performance/puro-compiler/lab.py inventory
python3 performance/puro-compiler/lab.py assembled
python3 performance/puro-compiler/lab.py native-smoke
```

The runner uses a clean archive of the pinned tree and separate Cargo target
directories. The 107 standalone inputs are selected from that revision.
The two assembled Todo sources follow the pinned application's source composition
rules. These checks emit IR and do not require a live database.

Raw inventory streams, the full manifest, reference tool artifacts and assembly
streams live in `target/puro-compiler/`. The standalone inventory repeats every
command twice and checks exact status and byte streams. Snapshots contain the
experiment, documentation, host and test edits. They are hashed and reconstructed over the
pinned tree in a fresh directory. Use a unique checkpoint name with
`python3 performance/puro-compiler/lab.py snapshot NAME`. Archives and their
receipts are local and excluded from Git.

## C1 host and resume commands

From the repository root, build both release compilers and the frozen oracle,
then exercise the managed host with application Rust tools disabled.

```sh
python3 -B performance/puro-compiler/lab.py prepare &&
python3 -B performance/puro-compiler/lab.py oracle-test &&
python3 -B performance/puro-compiler/lab.py probe byte-buffer &&
python3 -B performance/puro-compiler/lab.py probe owned-text &&
python3 -B performance/puro-compiler/lab.py probe owned-tokens
```

Use `target/release/clust` and its matching runtime for the Clust port.
`probe` uses that compiler by default. Append `--frozen` to reproduce a
historical result in the separate C0 tree. The original C0 `owned-tokens`
probe is expected to fail at native emission. Host probe logs go to
`target/puro-compiler/host-probes/`.

Run the complete host regression from the repository root with

```sh
cargo test --locked --offline -p clust --test commands managed_vectors &&
python3 -B performance/puro-compiler/lab.py host-check
```

The latter command prepares both toolchains and compares the repeated
107-input inventory with C0 in the same source tree. It requires identical
syntax, checking and previous successful IR, the four known new native
programs and one updated refusal. It also executes all four programs in
both host modes, compares both assembled Todo inputs in every mode and
runs the three C1 probes. The result is `target/puro-compiler/host-comparison.json`.
Keep the [recorded result](checkpoints/c1-001/resolution.json) and the C0
inventory separate. The current gate still needs the source model, Unicode
location checks and diagnostic comparison.

## Oracle transport, version 1

All integers are little-endian. A blob is a u64 byte length followed by exactly
that many bytes. Input consists of ASCII magic PC01, a u64 source ID (0–1024),
a UTF-8 path blob and a UTF-8 source blob. Trailing bytes are rejected. The adapter
writes an error to stderr and exits 2 for invalid input. It accepts NUL bytes in
valid UTF-8 text.

Output starts with ASCII magic PR01, then ordered records. Each record is a u8
tag followed by one payload blob. The end record has tag 255 and empty payload.
There are no bytes after this record.

| Tag | Payload |
| --- | --- |
| 1 | u64 byte offset, u8 presence, optional u64 line and u64 scalar column |
| 2 | Span, u8 token tag, value blob |
| 3 | Span, code blob, message blob, u64 note count, ordered (span, message blob) pairs, rendered diagnostic blob |

A span contains source ID, start and end as three u64 values. The location
records enumerate byte positions from zero through EOF inclusive, including
invalid UTF-8 boundaries. Token tags are 1 word, 2 integer, 3 float, 4 string,
5 character (a u32 Unicode scalar), 6 symbol, 7 newline and 8 EOF. Numeric
tokens preserve source spelling, and string and character payloads are decoded by
the reference lexer. Newline and EOF have empty blobs.

The Rust adapter uses public frontend routines on the frozen sources. It never
supplies compiler decisions to the port. No port performance results exist until
native Clust code passes the corresponding comparisons.

## C1 source-only records

Run `python3 -B performance/puro-compiler/lab.py prepare` followed by
`python3 -B performance/puro-compiler/lab.py source-check`. The current Clust
entry point handles PS01 directly and emits PR01 source-only records. The
test-only Rust adapter accepts `--source` to emit the same records without
lexing. Default Rust oracle behavior is unchanged.

Tag 4 contains the source ID, name blob, UTF-8 byte length, count of line starts
and ordered u64 line starts. It precedes tag 1 records for every byte position,
EOF and one byte beyond EOF. The source-only comparison validates complete
records and malformed-frame exit status and diagnostics. See
[location results](checkpoints/c1-source/locations.json).

C1 also compares synthetic spans and rendered diagnostics. The [Unicode probe](checkpoints/c1-002/README.md) checks scalar construction in both interpreters and both native modes.

## C2 lexer

Run `python3 -B performance/puro-compiler/lab.py lexer-check` after preparation.
PC01 requests compare the ordered lexer records including spans and recovery.
The [C2 corpus](checkpoints/c2-lexer/lexer.json) includes 2,197 triples over 13
characters, 107 standalone sources, 12 library inputs, six port files and 14
explicit cases. The port source set grows as phases are added.
The checked-in Unicode table comes from `alphabet.rs` compiled with the pinned Rust toolchain.
See [lexer measurements](../results/2026-12-16/puro-compiler/README.md).

## C3 partial parser

After preparation run the following from the repository root.

```sh
python3 -B performance/puro-compiler/lab.py probe recursive-tree
python3 -B performance/puro-compiler/lab.py probe cursor
python3 -B performance/puro-compiler/lab.py module-check
```

[Module comparison](checkpoints/c3-modules/modules.json) uses PM01 and the
frozen strict application parser. It covers file declarations, inline modules,
restricted visibility, aliases, globs, recursive import groups, reserved words,
depth limits, and lexer and parser errors. Valid transport frames include
programs with diagnostics. The port accepts only this grammar slice. Other
declarations, filesystem resolution and trusted library parsing remain open.
The adapter refuses to serialize other Rust items.

PR01 tag 6 writes the declaration span, privacy and inline-body flags, counts
of children, scope segments and bindings, then the name blob. An empty name
denotes an import. Scope segments precede bindings, then children in preorder.
Tag 7 writes the glob flag, segment count and alias blob (empty for none).
Tag 8 writes a single segment blob. The cursor keeps the original token and
the consumed offset so an inner or outer checkpoint restores split angles
without cloning token payloads.

The [matched host](checkpoints/c3-modules/host.json) clears source storage hints
once the body is checked. Destructor scheduling uses actual field types.
A constructor and synthetic receiver previously shared a span, giving the
receiver the enclosing type and triggering E0320 for nested owned arrays.
The test `nested_destructor_receiver_ignores_constructor_storage_hint`
exercises this through the interpreter and both native modes.

### Extended syntax probe

The [374-case suite](checkpoints/c3-syntax/syntax.json) adds enum declarations,
generic constraints and defaults, functions, constants, tuples, array types,
expressions, block statements and match patterns. The suite compares three
complete examples (arithmetic, function_values and clust_results) and includes
all 100 ordered pairs of representative infix precedence levels.

The Clust AST uses owned recursive nodes. A tag 9 record carries kind and
flags, span, name count and child count, followed by name records and child
subtrees. Tags 10 through 12 carry the root count for enums, constants and
functions. The Rust probe walks the original strict parser AST and rejects
unhandled node kinds. PM01 is an experimental partial syntax protocol. No
successful parser probe establishes type checking, native emission or bootstrap.

The [expanded suite](checkpoints/c3-syntax/expanded.json) includes all 107
standalone files, 16 Clust port sources, 12 pinned library sources and 420
focused cases. Counts refer to test frames and include negative syntax tests.
PM01 always uses strict application parsing. PI01 is confined to the test
adapter. It selects the trusted grammar used for bundled modules. The oracle
build copies the frozen parser files into the build directory to access the
private internal entry point without changing the reference checkout.
Tags 13..17 describe interfaces, classes, structs and single or grouped
foreign declarations. Attributes are emitted before their item.

The [updated host](checkpoints/c3-syntax/host.json) limits generic instances
per template and specialized entries per signature. A program with 260 unrelated
generic functions now passes while unbounded generic recursion still raises
E0372. The regression lives in compiler/core/tests/generics.rs.

### Visibility and pointer tuples

The [632-frame suite](checkpoints/c3-syntax/visibility.json) compares the
strict and trusted grammars on seven identical pointer tuple inputs. Strict
parsing rejects all seven. Trusted parsing accepts six and rejects a mutable
parameter in a tuple without a callable result. The grammar switch is confined
to the adapter.

PV01 parses strict inline modules and walks declarations in source order.
Tag 18 contains a restriction flag and a segment count followed by tag 8
segments. The flag distinguishes unrestricted access from a crate restriction
with an empty path. A restricted path is a prefix of the declaring module,
so the Clust resolver only stores its depth relative to that path.
The adapter calls the frozen Rust visibility function on each declaration.
Across 52 frames it returned 159 scopes, nine E0501 errors and fourteen E0504
errors. The probe continues after each error to check siblings independently.
It does not load external files or enforce access during import lookup.

Run `python3 -B performance/puro-compiler/lab.py prepare` before
`python3 -B performance/puro-compiler/lab.py module-check` to rebuild the
adapter. Valid frame counts include source programs with expected diagnostics.

### C3 package and file comparisons

Run these commands from the repository root with the pinned tree and cached
dependencies. The candidate programs use checked native emission. Rust tools
are unavailable to the application build after the reference tools are built.

```sh
python3 -B performance/puro-compiler/lab.py prepare
python3 -B performance/puro-compiler/lab.py module-check
python3 -B performance/puro-compiler/native.py
target/puro-compiler/native-frontend/optimize syntax performance/puro-compiler/clust/driver.cl
target/puro-compiler/native-frontend/optimize resolve performance/puro-compiler/clust/driver.cl
```

The [overlay checkpoint](checkpoints/c3-link/overlays.json) covers the initial
201 projects. The [expanded comparison](checkpoints/c3-link/linked.json) also
checks standalone strings extracted from frontend and core tests. These are
inputs to the strict grammar, including obsolete syntax, incomplete fragments
and expected failures. A matching rejection is evidence about the diagnostic,
not a successfully compiled application. The two parser adapters use C0 for
syntax and the matched frontend for package resolution. The latter includes
the host's core.char module, absent at C0. The comparison checks ordered
records and process status before recording hashes.

PJ01 holds a little-endian u64 file count, then pairs of path and text blobs.
The first path is the entry in the virtual package root. Input paths cannot
grant access to the filesystem or select the internal parser. Tag 20 carries
each loaded source name in discovery order. The remaining records describe
the flattened module or diagnostics. Node 59 is inline construction. Tag 19
identifies a compiler-lowered storage aggregate. Regenerate clust/bundle.cl
with `python3 performance/puro-compiler/bundle.py` after a library change.
The loader selects trusted lowering by embedded identity only.

The [file comparison](checkpoints/c3-link/commands.json) exercises two native
binaries. The POSIX adapter in io.c supplies process arguments, file status,
canonical paths and bytes. Clust selects files, checks root containment,
parses sources, resolves imports, transforms literals and emits diagnostics.
The syntax reference is the host CLI. The experimental resolve command uses
the Rust module loader as its reference and deliberately stops before type
checking. The adapter requires UTF-8 paths, reads regular source files and
does not implement manifest or editor integration. It is not a filesystem
sandbox. Timings for these commands have not been compared.

### C4 primitive comparisons

Run `python3 -B performance/puro-compiler/semantics/verify.py` after preparation.
The [independent semantic probe](checkpoints/c4/primitives.json) tests 146,448
typed arithmetic cases, 1,850 layout cases and 30 storage constraint sequences
against the pinned clust-semantics library in both native modes. A further
1,990 cases compare recursive HIR layout with the frozen clust-core layout
API, including nested errors, zero-sized elements and rejected stored views. The test
transport is private to the generator. The inputs include signed division
faults, mixed-width shifts, wrapping products up to 128 bits, IEEE binary64
casts, aggregate offsets, enum padding, invalid alignments and conflicting
storage modes. No program type-checking or ownership result follows from these
isolated comparisons.

### C4 syntax preparation

[Preparation comparisons](checkpoints/c4/preparation.json) use the PJ01
transport with two independent pass selectors. PK01 checks base initialization
across branches, loops, guards, argument evaluation and shadowing. PL01 emits
the closure-converted tree including generated functions, receiver modes,
captured aliases, environments and generic parameters. The reference copies
the corresponding private passes into a test-only Cargo output directory.
Of 28 constructor inputs, seven produced trees and 21 produced diagnostics.
Of 200 closure inputs, 87 produced trees and 113 produced diagnostics,
including strict syntax rejections. Compare the complete ordered records,
including diagnostic spans and notes. The [file rerun](checkpoints/c4/commands.json)
covers 1,439 commands per native mode at this checkpoint.

### Application preparation and the inner checker

PH01 compares closure conversion, inheritance validation and construction
in the order used by check_verified. PT01 also compares the second closure
pass, C adapters, interface parameter lowering and the second inheritance
check. Tag 21 describes a foreign symbol. Its flags indicate a library,
safety text and export status respectively. Segment records give the
qualified function and C symbol, then any library and safety text. A
placeholder return allows later checking of imports. It cannot implement
a foreign call.

The [comparison](checkpoints/c4/inner.json) includes 1,756 PH01 and 1,794
PT01 inputs in both modes. Of these, 320 and 350 respectively reached tree
emission. Other inputs verify rejections, including syntax errors from
historical tests. The matched oracle copies the core and runtime sources
into Cargo's private output directory and appends the functions in
oracle/matched/probe.rs to check.rs. Only the test process links that crate.
The frozen frontend continues to handle parser comparisons. The runner
checks host, oracle and input source hashes across the run.

The [earlier file comparison](checkpoints/c4/files.json) covered experimental
prepare through PT01. The command discards the resulting tree and reports diagnostics.
It makes no claim of successful type checking. The constant pass resolves
dependencies, tracks cycles and uses the same integer implementation as the
isolated arithmetic tests. It does not yet execute general constant HIR,
evaluate all conditional, tuple or array values, or implement floating-point
literal conversion. The signature comparison covers the exercised symbolic
lengths, generic substitutions and receiver modes. Other signature forms
still need differential tests.

```sh
python3 -B performance/puro-compiler/lab.py prepare
python3 -B performance/puro-compiler/lab.py module-check
python3 -B performance/puro-compiler/native.py
target/puro-compiler/native-frontend/optimize prepare performance/puro-compiler/clust/driver.cl
```

### Defaults, inherited bodies and final declarations

The experimental prepare command now stops after method collection. PD01
compares instantiated defaults and independent interface audits. PB01 adds
the final base field, inherited helpers with lexical owners, forwarding
methods and calls through super. PQ01 adds polymorphic families, dispatch
functions, field accessors, constructor and destructor lowering and method
collection. The [declaration comparison](checkpoints/c4/declarations.json)
covers 256 PD01, 600 PB01 and 920 PQ01 requests. They emitted 147, 246 and
466 trees respectively. All other cases in these groups compare exact
diagnostics, including failures before preparation. These are overlapping
inputs at different compiler boundaries. The [file comparison](checkpoints/c4/declaration-commands.json)
covers 1,520 commands per mode. Neither suite exercises HIR body checking,
MIR verification or compilation of the compiler by itself.

### Initial signature collection

PG01 compares the first signature collection before consumption feedback.
The [signature comparison](checkpoints/c4/signatures.json) includes 1,048
PG01 requests. 532 emitted signature tables and 516 matched diagnostics at
or before collection. The complete run covered 9,959 inputs per mode. The
[file command rerun](checkpoints/c4/signature-commands.json) covered 1,525
commands in each mode. The command boundary remains method collection.

The matched oracle appends the test helper in `oracle/matched/signatures.rs`
to a separate build copy of the Rust pipeline. Record 22 holds the template
flag, ID and type count followed by the name. Declaration IDs follow input
order. Templates have a separate name-ordered index. Record 23 includes
argument mode (value, read, write or result), implicit copy, task eligibility,
explicit copy, size, alignment and the resolved type name. The port allocates
class identities before resolving their fields, defers class payloads nested
in inline types and checks the active inline path for recursion. The suite
includes generic defaults, const arguments, Copy and Clone constraints,
explicit interface claims and incompatible method signatures. Recursive
interface obligations, exhaustive constraint equivalence, general constant
execution and entry specialization remain open.

### Provisional typed function bodies

PY01 compares the initial declaration queue through body checking. The
matched test adapter extracts a second copy of the Rust pass up to the
call to MIR verification, returns retry contracts to the test loop and
projects the resulting HIR into typed records. Record 24 encodes a node
kind, flags, source span, slot, 128-bit literal bits and child count, followed
by its name, type and ordered children. The adapter refuses unsupported
expressions. It cannot certify a program for emission.

The [first body comparison](checkpoints/c4/bodies.json) covered 10,345 inputs
per mode. Of the 384 PY01 cases, 312 emitted trees and 72 produced matching
diagnostics. They exercise scalar parameters, read and write modes, shadowing,
binding temporaries, integer boundaries, arithmetic, booleans, casts, direct
calls, recursion, branches, loops, divergence and the main signature. The
[file command rerun](checkpoints/c4/bodies-commands.json) covered 1,527
commands per mode at the existing frontend boundary.

### Generic work queue

The [specialization run](checkpoints/c4/specialization.json) compared 10,441
inputs per mode, including 392 PY01 trees and 87 diagnostic cases. The
[frontend comparison](checkpoints/c4/specialization-commands.json) covered
1,528 commands per mode. The queue assigns IDs before checking bodies,
reuses pending instances on recursion and checks a generic body again with
opaque type parameters for each distinct set of const arguments. It keeps
the original source position when substituting a const. The tests include
inference from results and known arguments, explicit types, default
arguments, recursive and mutually recursive calls and rejection of arithmetic
on an unconstrained type. Nested inference, interface marker methods,
complexity checks on inferred types and callable retries still need coverage.

### Product types and consuming parameters

The [consumption run](checkpoints/c4/consumption.json) covered 10,702 inputs,
including 626 PY01 trees and 113 diagnostic cases per mode. The [file rerun](checkpoints/c4/consumption-commands.json)
covered 1,529 commands per mode. The registry retains one element type for
a fixed array. The checker uses the ordered field types for tuple projections,
destructuring, rest patterns and scope restoration. The tests cover aliases,
mutable access, nested products and later use of the original binding.

The provisional ownership pass maps direct parameter uses to declaration
slots. A reverse worklist propagates consuming calls across recursive
components. A retry discards generated jobs, local markers, diagnostics and
typed functions. Only the monotone consumption facts survive in the next
queue. Tests include chains of up to 128 calls in both source orders, diamonds,
cycles, mutable parameters and the deferred owner-token error for a borrowed
alias. This pass does not replace MIR lifetime or exclusivity checks.

### Constructors, members and enum values

The [member comparison](checkpoints/c4/members.json) matched 10,868 inputs
per mode, including 764 PY01 trees and 140 diagnostic cases. The
[file command rerun](checkpoints/c4/members-commands.json) covered 1,530
commands per mode. Constructors create a synthetic receiver local and remove
that receiver from the emitted New expression. The suite checks class
identity, private fields, public and private methods, mutable receivers,
unit variants and tuple payloads.

The [matched host](checkpoints/c5/host.json) and the port now account for
the implicit receiver when propagating consumption from a constructor.
Operand zero maps to parameter one. Ordinary calls still start at zero.
The [host regressions](../../compiler/rust/core/tests/constructor_consumption.rs)
execute forwarding and generic construction in both interpreters. They
also check that a borrowed argument cannot be stored as an owner. The
frozen control remains unchanged.

### Patterns and the compiler's own declarations

The [pattern suite](checkpoints/c4/patterns.json) matched 11,084 inputs
per mode, including 906 PY01 trees and 211 diagnostic cases. The
[file comparison](checkpoints/c4/patterns-commands.json) covered 1,531
commands per mode. Guard bindings are read-only and distinct from the arm
bindings. Tests include nested payloads, tuples, array patterns, literal
arms, exhaustiveness and unreachable arms. Two PG01 tests now load the
actual compiler sources. They matched 685 entries across 61 sources for
the test driver and 543 entries across 50 sources for the file driver.
These tests stop at signatures. Checking the compiler's own bodies and
emitting its executable both remain open.

### Provisional HIR of the compiler sources

Both release builds matched the Rust probe on [11,156 inputs](checkpoints/c4/self-hir.json)
and [1,541 file commands](checkpoints/c4/self-hir-commands.json) per mode.
The PY01 group returned 959 complete provisional trees and 230 diagnostic
results. The compiler tests compare ordered bytes, including construction
order, storage markers, synthetic locals, spans and all call targets.

| Entry | Loaded sources | Initial entries | Checked bodies | Typed nodes |
| --- | ---: | ---: | ---: | ---: |
| main.cl | 61 | 695 | 1,471 | 179,344 |
| driver.cl | 62 | 687 | 1,462 | 176,881 |

The file driver now accepts `hir file.cl`. Its output describes the
provisional pass only. The driver uses its own loader and checker. The Rust
oracle runs separately in the differential test. Work in this slice includes
string operations, nested inference, temporary owners for borrowed arguments,
specialized destructors, explicit unsafe blocks, bundled storage operations,
vector projection and assignment, and named field initialization. Neither
driver has verified ownership or generated code for its own sources yet.
The comparison covers these applications and fixtures, not the full language.

### Provisional control flow and dataflow

Run `python3 performance/puro-compiler/semantics/calls.py` for the
[standalone call graph checks](checkpoints/c5/calls.json). The solver uses
iterative depth-first traversal and a transpose to process strongly connected
components in dependency order. Acyclic chains need one visit per vertex.
Inside a cycle, each batch reads a single snapshot, then requeues only
affected callers. Tests cover all 65,536 directed four-node graphs, 512
random graphs, long chains up to 16,384 vertices and seven boundary cases.

The [graph comparison](checkpoints/c5/flow.json) covers 16,271 requests
per release mode. The [file rerun](checkpoints/c5/flow-commands.json)
covers 1,560 commands per mode. Run `lab.py module-check` and `native.py`
from this directory after preparing the two reference executables. The
file command `mir file.cl` reports counts for a provisional graph.

| Probe | Compared records |
| --- | --- |
| PM02 | Raw blocks, cleanup scopes, local IDs, places, operations, spans and both edges |
| PN02 | Reachable graph, ordered call targets and propagated suspension effects |
| PV02 | Live-in, live-out and retained local bitsets for every evaluated operation |
| PI02 | Ordered block and place pairs for reads without definite initialization |

The version byte separates the new graph probes from the older PM01, PV01
and PI01 syntax probes. Both test compilers processed their own source trees.
The harness matched 1,795 functions and 150,769 blocks. The file driver
matched 1,697 functions and 142,620 blocks. Neither tree produced a
read-before-initialization record at this stage. Success and unwind can
have different effects on assignment targets. The original probe required
empty destructor read sets. The [provenance checks](#loans-across-control-flow-and-storage)
also compare nonempty sets using the Rust lowerer's own liveness analysis.

Tuple storage tracks subsequent uses by field, including replacement,
branch joins, loop recurrence and early return. A descriptor can be rebound
only to compatible storage. Parameter-mode retries roll back provisional
specializations, scheduled destructors and deferred errors before checking
the body again. The fixture corpus includes both E0396 and accepted
rebindings. A successful graph comparison still precedes contract feedback,
final ownership checking and the MIR verifier.

### Result dependencies

The [origin comparison](checkpoints/c5/origins.json) covers 18,852 requests
and the [file comparison](checkpoints/c5/origins-commands.json) covers
1,602 commands per mode. The `origins file.cl` command runs the initial
result analysis. It reports E0395 when a borrowed result depends on a local
owner or when an entry combines owned and borrowed paths.

PO02 compares the access mode and ordered origin paths of each function.
PS02 compares each returned component with the parameter paths it depends
on. A diagnostic record includes the function index, message and optional
owner span. Both probes include chains of 600 and 1,024 calls, recursion,
nested tuple fields, aliases, replacement, mutable views, dynamic indices,
temporary owners and escaping locals. The initial result analysis uses a
512-round budget per cyclic component, separate from the checker retry limit.
It normalizes local IDs to parameter positions at function boundaries.
The test compiler matched 164 readonly and eight mutable results. The
file driver matched 152 readonly and eight mutable results. Neither source
tree returned an owned aggregate with a stored descriptor in this pass.
Dedicated fixtures exercise the nonempty component case.

This compares inference on provisional MIR. Full storage effects across
calls, indirect dispatch, the checker feedback loop and post-COLI validation
remain separate gates. The file command makes no verification claim.

### Task entry points and shared handles

The [task comparison](checkpoints/c5/tasks.json) covers 19,321 valid
requests and 15 malformed inputs per mode. The [file rerun](checkpoints/c5/tasks-commands.json)
compares 1,672 commands with planning disabled and enabled. Both suites
exercise 31 task cases, 16 shared cases and 14 frozen source files.
The scheduler and operating system do not run during these checks.

The checker builds an owned entry point for a deferred call and checks
transferability recursively. It distinguishes task creation, suspension,
join and cancellation. The generated shared handles carry a private slot
and copy that slot across a binding. The checker validates the types of
loads and conditional updates. It proves purity bottom up, starting at
eligible leaves. A pure-looking recursive cycle cannot justify itself.
Rollback removes task types and callback requests introduced by an
abandoned specialization.

### Dispatch and file inventory

The [dispatch comparison](checkpoints/c5/dispatch.json) adds function
values, concrete callback targets, indirect calls and result origins.
An indirect call stores the callee before its arguments. The inference
pass maps parameter zero to the first argument after the callee. The
[file commands](checkpoints/c5/dispatch-commands.json) include filesystem
and TCP examples. No network service runs during this comparison.

Run `python3 -B performance/puro-compiler/standalone.py` after
`lab.py host-check`, `lab.py module-check` and `native.py` for the
same source revision. It checks hashes for the inventory, both drivers,
the batch programs and the control. The [first inventory](checkpoints/c5/dispatch-inventory.json)
includes 107 roots. The reference rejects four at final checking. The
other 103 enter the comparison. The script compares process status and
both streams for each file command. It separately compares the complete
provisional HIR, raw MIR, normalized MIR and call graph, liveness,
initialization, returned views and returned storage. It stops at the
first differing phase for a root. The command summaries matched for 97
roots while only 96 matched all seven structured comparisons. These
checks do not establish full ownership safety or native bootstrap.

### Physical field layouts

The [layout comparison](checkpoints/c5/layouts.json) and
[file rerun](checkpoints/c5/layouts-commands.json) include seven more
real programs. The [inventory rerun](checkpoints/c5/layouts-inventory.json)
matched the seven structured phases and the four commands on all 103
host-accepted roots. Six extra generated examples in this run were
rejected by both parsers due to missing field separators. They give no
evidence of ownership behavior.

The checker preserves source-level identity when a field stores a
borrow. An entry can specialize on the layout of a class or enum
argument. A later assignment can cause a retry at the original
construction site. Only the field ordinal, type name and source span
survive that retry. The checker rebuilds the descriptor in the new
type registry. Destructors use the receiver's actual field layout.

### Writes on a fixed typed graph

The [write comparison](checkpoints/c5/writes.json) and
[file commands](checkpoints/c5/writes-commands.json) distinguish initial
writes from dependencies propagated through calls. The [inventory](checkpoints/c5/writes-inventory.json)
also compares the two new graph projections. The checker follows
borrowed fields through a mutable parameter, preserves intermediate
writes that a caller might observe after a panic and expands dynamic
indices before exporting a dependency. Write errors use E0396. Return
errors and exhausted feedback use E0395.

The test runner checks 42 specific expectations including the six
corrected layout examples. It requires 31 successful comparisons with
explicit dependency counts, nine escaping-owner errors and two exhausted
feedback loops. Equal parse errors cannot satisfy those expectations.
A loan held by a function parameter can require an earlier caller to
change its own signature. The fixed graph alone misses that case.

### Rechecking calls after inference

The `writes` command now rebuilds affected signatures and bodies before
exporting write dependencies. Each specialization retains its declaration,
parameter types, access modes and physical field layouts across retries.
An inferred result loan can eliminate a temporary owner at the caller.
That changes when generic destructors are scheduled. A stable entry key
keeps the contract attached to the right function as numeric IDs move.

`PF02` compares the ordered function names and all exported write
dependencies, or the complete diagnostic stream, against the integrated
Rust checker. This projection is narrower than a verified program. The
[framed checks](checkpoints/c5/feedback.json) cover the compiler and the
file driver themselves. They preserve the original order and compare the
complete byte streams, including the generated IDs. The [file commands](checkpoints/c5/feedback-commands.json)
compare summaries and diagnostics. The [inventory](checkpoints/c5/feedback-inventory.json)
applies both kinds of checks to the 103 accepted package roots.

The fixed-graph loop has a different boundary from the full retry loop.
A chain of 62 write dependencies stabilizes on a fixed graph. A chain
of 30 in the same test family succeeds with signature feedback, while
31 exhausts the shared 64-pass budget. Other tests pin diagnostics for
multiple active borrows of one element, a second task join, a suspending
call from a synchronous function and an escaping local owner.

### Structural checks, ownership and live borrows

The Clust implementation checks local IDs, successors, storage boundaries,
projection shapes, call targets and argument counts before pruning. This
also catches malformed unreachable blocks. After inference it compares
the ownership modes of the caller and callee, checks writable arguments
and rejects duplicate consumption of one owner in a call or aggregate.
The exit analysis tracks possibly live owner roots on each edge. A call
can consume an argument on either exit, while only success initializes
the result. Moving a field leaves the rest of the owner live.

The [graph fixtures](checkpoints/c5/verification-graphs.json) cover 28
structural checks, 55 normal and exceptional exit checks across three
bitset words and 12 call checks. They use the actual Clust validators
on constructed graphs. The differential tests also cover scoped
promotion with `var x;`, read-only parameters, array copy and clone
claims, and recursive interface requirements.

The first conflict checker followed a unique chain of earlier borrows and
captured assignment targets. It compares resolved field and index paths
against live loans of the same owner. Reads through the borrowed path
remain valid. A read of the owner can conflict with a live mutable loan.
A replacement can conflict with either capability. A compound assignment
can therefore produce two diagnostics. The later use is searched along
reachable control flow and included in the diagnostic.

For two arguments of a direct call, a bounded analysis follows index
copies and constant offsets modulo the 64-bit target width. Passing
`v[i]` and `v[i+0]` as mutable arguments fails statically. A conditional
acceptance of two unknown indices still requires the runtime guard in
the future native back end. The present command only reports provisional
write dependencies.

#### Rust host and owning return values

The [updated Rust host](checkpoints/c5/verification-host.json) keeps
owning results outside the tuple used for small mutable parameters.
The previous lowering read tuple field zero with a MIR copy. That
could duplicate an owner or change the identity of a copyable class.
The caller now passes a temporary by address and writes it back only on
success. The existing tuple optimization remains available for functions
returning plain values. The previous and updated host produced identical
status, standard output and diagnostics for all 107 original inputs across
all five inventory commands.

The [native return checks](checkpoints/c5/verification-ownership.json)
retain the frozen compiler's E0401 failure, require successful LLVM
emission from the updated host and run the resulting binaries with
Rust tools unavailable. In the cleanup fixture the result destructor
prints 11. The caller's counter then prints 1 on success and 2 on panic.
The fault must originate at the assertion.

Run the additional checks after preparing the reference and the host.

```sh
python3 -B performance/puro-compiler/ownership.py
python3 -B performance/puro-compiler/verification.py
python3 -B performance/puro-compiler/lab.py module-check
python3 -B performance/puro-compiler/native.py
python3 -B performance/puro-compiler/standalone.py
```

### Borrowed call results

A call result with one known origin carries the callee's parameter
number and the projection within that parameter. The checker substitutes
the caller's actual argument, appends the projection and follows earlier
borrow definitions. The file driver and framed runner both use the same
result summaries before exporting write dependencies. For example, a
live borrow returned by `id(a)` prevents replacing `a`. A borrow returned
from `pair.a` still allows a write to `pair.b`. After the final read, the
loan no longer blocks replacement.

The [single-origin comparison](checkpoints/c5/returned-borrows.json) covers
25,411 requests per mode. It includes 1,644 distinct feedback inputs and
the two compiler entry points. Of the 172 inputs with independent
expectations, 93 succeeded with 237 published dependencies and 79
produced the expected diagnostic sequences. The 38 additional call
cases include nested calls, parameter selection, borrowed fields and
fixed arrays returned by value. Compare the [file results](checkpoints/c5/returned-borrows-commands.json),
[program inventory](checkpoints/c5/returned-borrows-inventory.json)
and [graph fixtures](checkpoints/c5/returned-borrows-graphs.json)
against the same source hashes.

### Loans across control flow and storage

A loan identifies where a borrow was created. Its holder can change.
For example, loading a field can leave a local with a live loan even
after the tuple that held it has been replaced.

```clust
class C {
    pub x: i32;
    new() { self.x = 0; }
}
fn read(k: bool): i32 {
    var a = C.new();
    var b = C.new();
    var d = C.new();
    let z = a;
    var v = (z, b);
    let x = v.0;
    v.0 = d;
    a.x = 1;
    return x.x;
}
```

Here the replacement of `v.0` preserves the old loan held by `x`.
The write to `a.x` conflicts with the final read. If the read moves
above that write and no later observation remains, the write is legal.

[Provenance](../../compiler/src/coli/provenance.cl) keeps the following facts separate.

- Each block receives a set of storage paths and the loan IDs they hold.
  A successful assignment changes the binding. An exceptional edge can
  retain the previous binding. A call may publish a borrowed field before
  it fails, so a may-write adds a dependency on both edges.
- A reborrow collects every reachable owner and parent. Access through
  the reborrow is authorized only by ancestors common to all alternatives.
  A back edge can introduce a later definition. The solver freezes a
  detected self-dependency and the validator reports cyclic reborrowing.
- Whole values, tuple fields, array elements and enum payloads carry
  descriptors through moves and copies. A dynamic subscript can match
  multiple elements. An exact write only discards covered bindings.
- Call results substitute actual arguments for callee parameter numbers.
  Component paths are grouped by returned slot. A caller can own its
  aggregate while borrowing its elements. Result feedback retains the
  physical product type and the separate access mode. A function value
  with one known target uses the same contract with an argument offset
  for the callable itself.

[Destructor observations](../../compiler/src/coli/cleanup_loans.cl) extend liveness through
replacement and scope exit for owning values whose destructor can read
a descriptor. The checker follows indirect readers and checks each
holder against its target. Nested scopes and construction fields use
their cleanup order. Within a scope, the analysis tracks whether a
projected write may have published a dependency on a younger target.
Replacing the entire holder restarts its lifetime. Updating just a field
can leave the holder scheduled for cleanup after the target.

The test-only [Rust adapter](oracle/matched/flow.rs) now allows the
original lowerer's nonempty destructor read sets through to `PV02`.
The provisional liveness probe and final feedback use their respective
layouts. The [graph fixtures](../../compiler/src/probes/validation_test.cl) include joins,
back edges, failure during reassignment and cyclic reborrows with slot
IDs on either side of two 64-bit word boundaries.

Run `verification.py`, `lab.py module-check`, `native.py` and
`standalone.py` as above, then run the receipt checks from the repository root.

```sh
python3 -B performance/puro-compiler/verify_evidence.py
```

The [receipt checker](verify_evidence.py) verifies the source and binary
hashes, coverage of the compiler entry points and accepted inventory,
and every new provenance fixture. It reruns both public Rust compilers
with `check` and both Clust drivers with `writes`. Status and diagnostic
bytes must match across all four. The success summaries of `writes` are
compared with the corresponding Rust adapter. These comparisons do not
establish public `check` parity for the port.

The [provenance run](checkpoints/c5/provenance.json) matched 27,083
requests in each mode. All 24,632 distinct inputs shared with the
previous run retained their exact outputs. The [file checks](checkpoints/c5/provenance-commands.json)
covered 2,531 commands and the [graph suite](checkpoints/c5/provenance-graphs.json)
passed 130 checks. All [103 accepted roots](checkpoints/c5/provenance-inventory.json)
matched the reference. The [public controls](checkpoints/c5/provenance-controls.json)
included 168 successes and 161 rejections.

That run pinned 167 examples. Of these, 89 cover joins,
reassignment and loops, 52 cover stored or returned components, ten
use function values and 16 vary destructor reads. Their expected error
counts and write counts are checked independently of the Rust adapter.
The extra public controls vary owner initialization order and call
nesting across 126 more cleanup examples and 36 more loop examples.
The controls omit two repeated programs already in the pinned set.

### Multiple targets of a function value

An indirect call can borrow either argument even though each possible
callee borrows just one. In this example the write conflicts with the
later use of `y`. Moving the write below the last read makes it legal.

```clust
class C {
    pub x: i32;
    new() { self.x = 0; }
}
fn first(a: C, b: C): C { return a; }
fn last(a: C, b: C): C { return b; }

fn read(k: bool): i32 {
    var a = C.new();
    var b = C.new();
    let h = if k { first } else { last };
    let y = h(a, b);
    b.x = 1;
    return y.x;
}
```

[Source sets](../../compiler/src/check/entries.cl) collect concrete function IDs through
conditionals, copies and assignments. A mutable binding has a single
static contract. Assigning a new function can therefore change a call
earlier in the same body, including a call on a loop back edge. The
[body checker](../../compiler/src/check/bodies.cl) remembers newly discovered declaration
IDs at the binding span and retries with the old speculative jobs
discarded. IDs allocated by those jobs cannot be reused across a retry.

The [specialization key](../../compiler/src/check/specialize.cl) includes the ordered
source set of each callable argument. The order follows the reference
compiler's lexical ordering of declaration spans. Two assignments of
the same function produce one target. Two equal signatures can still
represent different choices of returned argument. The same source set
participates in matching the inferred result to a specialized entry.

The [call graph](../../compiler/src/mir/flow.cl) preserves all target edges. The
[structural checks](../../compiler/src/mir/structure.cl) validate every target and
argument convention. The result pass substitutes actual arguments
after skipping the callable operand. All possible owners of a borrowed
result belong to one loan at the call site. A conflict names each
possible target and the later use that keeps the borrow live.

The [64 additional cases](projects.py) cover two or three callees,
opposite branch orders, repeated targets, mutable bindings, calls
through parameters and last use. The [control generator](verify_evidence.py)
also makes 144 pairs of calls to the same higher-order function,
changing the argument functions and which result is observed.
The graph suite includes malformed lists, overflow and an invalid
second target following a valid first one.

The [previous binaries](checkpoints/c5/callable-unions-before.json)
were retained from the provenance run. Both produced the same
`PF02` output for each of the 64 new inputs. They missed 30 required
rejections, omitted one additional diagnostic on a rejected program,
differed in the diagnostics on seven others and produced two incorrect
success summaries. The other 24 outputs already matched. To compare
the runs, join the input hashes in this file with `input_sha256` in
the framed comparison and compare `reference_sha256` with
`stdout_sha256`. All 64 outputs must match the reference.

The [framed comparison](checkpoints/c5/callable-unions.json) matched
27,723 inputs per mode. The 26,305 distinct inputs shared with the
provenance run kept the same outputs. Of 403 independent feedback
expectations, 200 passed with 257 published dependencies and 203
produced the expected diagnostic sequences. The provisional graphs
contained 198,690 blocks for the compiler and 195,054 for the driver.
The [file run](checkpoints/c5/callable-unions-commands.json) matched
2,659 commands and the [graph suite](checkpoints/c5/callable-unions-graphs.json)
passed 137 checks per mode. All [103 accepted roots](checkpoints/c5/callable-unions-inventory.json)
matched the reference. The separate [public comparison](checkpoints/c5/callable-unions-controls.json)
covered 537 programs, including 260 successes and 277 rejections.
It also records the ten phase digests for each of the 144 paired calls.

### C4 and C5 file checking

The experimental [file driver](../../compiler/src/driver/driver.cl) accepts `check file.cl`.
The Rust host builds the driver and [io.c](io.c) supplies the file and
argument interface. The running Clust checker resolves modules, checks
bodies, converges contracts and verifies the final graphs in-process.
The `hir`, `mir`, `origins` and `writes` commands still expose separate
diagnostic probes. Only `check` reports `type check passed`.

[Constant evaluation](../../compiler/src/check/constants.cl) checks branch types before
selecting the value, short-circuits logical operations and resolves
lengths through named constants. [Decimal literals](../../compiler/src/check/decimal.cl)
round directly to the target significand. The [boundary tests](verify_evidence.py)
construct exact midpoints with integer arithmetic, then move one unit
in decimal place 1,500 to either side. They check the raw literal bits
in the Rust typed tree and compare the entire tree in both Clust modes.

[Interface checks](../../compiler/src/coli/claims.cl) cover unused signatures, bounds and
the scope of defaults. [Specialization](../../compiler/src/check/specialize.cl) preserves
callable identities across retries. The [body checker](../../compiler/src/check/bodies.cl)
tracks result layouts and delays higher-order calls until their targets
are available. [Write inference](../../compiler/src/coli/returns.cl) maps indirect arguments
back to caller places, excluding the function operand.

After convergence, [Checked](../../compiler/src/coli/validation.cl) lowers fresh graphs and
validates their structure before analyses use local and block indices.
The object owns its graphs, returned loans, storage writes, effects and
evidence. Its constructor accepts no serialized approval or supplied
proof tables. The verifier checks [constructor and destructor rules](../../compiler/src/coli/construction_state.cl),
[call layouts](../../compiler/src/mir/structure.cl), loan conflicts, cleanup on exits
and [values live across suspension](../../compiler/src/coli/suspension.cl). A conditional
index check retains both operands and identifies the function, call,
loan and access. The baseline emitter uses that evidence to insert
runtime guards and recheck changed graphs.

To repeat the comparison, prepare the host and inventory with
`lab.py host-check` as described above. Run these commands from the
repository root without changing the sources between steps.

```sh
python3 -B performance/puro-compiler/semantics/verify.py &&
python3 -B performance/puro-compiler/semantics/calls.py &&
python3 -B performance/puro-compiler/lab.py module-check &&
python3 -B performance/puro-compiler/verification.py &&
python3 -B performance/puro-compiler/native.py &&
python3 -B performance/puro-compiler/standalone.py &&
python3 -B performance/puro-compiler/verify_evidence.py &&
python3 -B performance/puro-compiler/public_check.py
```

For a single program after the build, run

```sh
target/puro-compiler/native-frontend/optimize check examples/arithmetic/main.cl
```

The [public comparison](public_check.py) runs the host and both native
drivers in the same directory with the same argument. It compares exit
status, stdout and stderr byte for byte before replacing temporary roots
in the receipt. It includes the rejected inventory roots, multi-file
modules, missing files, invalid UTF-8, and the compiler, driver and
verification fixture sources. It also checks the assembled PostgreSQL
and HTTP Todo inputs, which have ten separate phase comparisons each.
The current-syntax group repeats extracted
snippet tests after changing the result delimiter. Counts describe
requests and can include the same program in multiple groups.

The [primitive comparisons](checkpoints/c4/verified-check-primitives.json)
cover 150,318 cases per mode. The [call graph tests](checkpoints/c5/verified-check-calls.json)
cover all 65,536 four-node graphs, 512 random graphs, three chains up to
16,384 vertices and seven boundary inputs. The [verification suite](checkpoints/c5/verified-check-graphs.json)
includes 35 structural, 55 cleanup, 19 call, 35 provenance, 25 suspension,
eight contract and four guard checks per mode.

The [framed run](checkpoints/c5/verified-check.json) matched 28,367
requests in each mode. All 26,935 distinct inputs shared with the
previous run retained their outputs. The compiler and driver produced
212,476 and 209,115 blocks respectively. The 467 independently specified
feedback outcomes included 241 successes with 257 published dependencies
and 226 rejections with exact diagnostic sequences. The [file probes](checkpoints/c5/verified-check-commands.json)
matched 2,663 commands per mode.

The [public check run](checkpoints/c5/verified-check-public.json)
matched 5,343 commands per mode, including 2,206 successes and 3,137
failures. The four inventory failures were the two conflicting loans
and two standalone fragments of the Todo applications. Both assembled
applications passed. The [inventory comparison](checkpoints/c5/verified-check-inventory.json)
also checks ten phase records and five file summaries for each of the
103 roots accepted by Rust.

The comparisons cover the recorded corpus on macOS ARM64. For the extra
named array constant with a forward length reference, the Rust test
adapter cannot encode aggregate values in `PY01`, `PM02` or `PN02`.
The [controls](checkpoints/c5/verified-check-controls.json) record those
three unavailable views separately from the eight compared views and
the public result. Do not infer bitwise agreement on unencoded constant
payloads, untested diagnostics or emitted programs. These C5 results cover
checking through verified MIR.

## C6 baseline LLVM and native builds

The [file driver](../../compiler/src/driver/driver.cl) implements `emit-llvm` and native
`build` for a file root. It accepts `--release`, explicit overflow
checks and, for builds, `-o`, `--emit=object` and `--emit=staticlib`.
The default artifact is an executable. The C6 application target is
always the baseline. The two compiler builds differ in how Rust
compiled the driver itself. Both use the same host runtime archive.
Application compilation has no Rust fallback.

After the host comparison, reproduce the checks from the repository root.

```sh
python3 -B performance/puro-compiler/c6_compare.py &&
python3 -B performance/puro-compiler/c6_native.py &&
python3 -B performance/puro-compiler/public_check.py --baseline &&
python3 -B performance/puro-compiler/verification.py --baseline &&
python3 -B performance/puro-compiler/c6_smoke.py
```

[The differential runner](c6_compare.py) builds the same file driver twice
with release optimizations and overflow checks enabled. It feeds each IR
stream directly to Clang at `-O3` and links the [POSIX adapter](io.c).
The adapter reads arguments and files, detects the target architecture,
starts Clang or the archiver with an argument vector and publishes output
by rename from a private temporary directory. Clust selects the flags,
libraries and runtime. [The build record](checkpoints/c6/build.json)
identifies the host, runtime, sources, LLVM streams, objects and binaries.
Use `c6_compare.py --reuse` to rerun comparisons after verifying those
inputs and the executable hashes.

For example, build the resource continuation example in a fresh directory.

```sh
out=$(mktemp -d) &&
CLUST_RUNTIME_LIB="$PWD/target/release/libclust_runtime.a" \
  target/puro-compiler/baseline-driver/optimize build \
  examples/clust_continuations_resources/main.cl --release -o "$out/program" &&
"$out/program"
```

### How emission uses verification

[Checked](../../compiler/src/coli/validation.cl) retains the verified graphs, function
contracts and ordered guard sites. [ABI lowering](../../compiler/src/llvm/ir_abi.cl) uses
these sites to check index exclusivity before argument transfer. It
creates fresh graphs for changed signatures, copies small mutable values
in and writes them back on success. It checks structure, calls, moves,
initialization, cleanup and suspension again before emission.

[Module traversal](../../compiler/src/llvm/ir_emit.cl) starts with entry points and discovers
reachable bodies, foreign wrappers, function values and destructors.
[The writer](../../compiler/src/llvm/ir_module.cl) numbers program literals before diagnostic
strings and preserves the original panic location. [Cleanup](../../compiler/src/llvm/ir_cleanup.cl)
uses initialization order. [Field masks](../../compiler/src/llvm/ir_fields.cl) protect partially
built classes. [Move flags](../../compiler/src/llvm/ir_partial.cl) follow individual tuple,
enum and array components, including computed indices into small fixed
arrays. [Frame layouts](../../compiler/src/llvm/ir_frames.cl) preserve those flags and stage
owning child results across suspension. Indirect calls can select a
synchronous entry or a continuation.

The port includes the baseline [String](../../compiler/src/llvm/ir_string.cl) and
[vector](../../compiler/src/llvm/ir_collections.cl) operations, [weak identity](../../compiler/src/llvm/ir_weak.cl),
[shared values](../../compiler/src/llvm/ir_shared.cl), [worker requests](../../compiler/src/llvm/ir_worker.cl)
and [C ABI wrappers](../../compiler/src/llvm/ir_foreign.cl). The [embedded LLVM helpers](../../compiler/src/llvm/ir_runtime.cl)
contain the UTF-8 boundary, append and push routines and the weak registry.
[Loop hints](../../compiler/src/llvm/ir_loops.cl) follow the baseline wrapping arithmetic
rules. Checked arithmetic retains its fault paths.

### Comparison scope

[Checked](checkpoints/c6/checked.json) and [wrapping](checkpoints/c6/wrapping.json)
runs compare the exact status, stdout and stderr with R for each driver.
Each covers the 107 pinned roots and both assembled Todo inputs. For each
combination, Clang assembled 101 modules and both driver builds produced
identical objects. Eight inputs were refused. Four fail checking, including
the two standalone Todo fragments. Four pass checking and fail native
emission, covering polymorphic weak identity, file read, file write and TCP
echo. Raw streams and any diffs stay under `target/puro-compiler/baseline/`.

[Native tests](c6_native.py) check IR before linking and compare program
output, exit status, fault locations and cleanup traces with R and
independent expectations. They also link a C client with each library
format, exercise rejected builds and verify that failed tools preserve
an existing output. Native refusals use the Rust `emit-llvm` result
because the Rust build command can fall back to another backend.
The [execution record](checkpoints/c6/native.json) preserves the result
and both streams for applications, C clients and native refusals. Only the
receipt replaces temporary paths after the exact comparison. The
[graph rerun](checkpoints/c6/graphs.json) covers all 181 verification
cases per mode. The [writer test](c6_smoke.py) exercises exact floating
point constants, 128-bit formatting, embedded zero bytes and overflow.
[The public check rerun](checkpoints/c6/public-check.json) covers the
compiler sources and earlier semantic regressions.

These historical C6 results apply to the recorded macOS ARM64 corpus.
The C6 Todo tests covered emission and assembly. Use the C6 snapshot to
reproduce those commands with the original driver and 181 graph tests.
The current driver and expanded tests are described below.

## C7 and C8 reproduction

Use the repository root, Python 3.9 or later with assertions enabled,
the cached Rust dependencies and the macOS ARM64 toolchain recorded in
the [build receipt](checkpoints/c8/build.json). The first command prepares
C0, checks R and creates the pinned inventory and assembled Todo roots.
If they already exist, start at the bootstrap step. The runner checks the
[matched host](checkpoints/c5/verification-host.json), including the exact
binary, source and runtime hashes. A new toolchain needs a separately
verified control.

```sh
lab=performance/puro-compiler
python3 -B "$lab/lab.py" host-check &&
work=$(mktemp -d "$PWD/target/puro-compiler/bootstrap.XXXXXXXX") &&
python3 -B "$lab/c8_bootstrap.py" --work "$work" &&
python3 -B "$lab/c7_compare.py" --work "$work" &&
python3 -B "$lab/c8_self.py" --work "$work" &&
python3 -B "$lab/public_check.py" --bootstrap "$work" &&
python3 -B "$lab/c8_verify.py" --work "$work"
```

The build produces a usable compiler in `$work/S3/driver`. This example
exercises module loading, native emission, runtime linking and execution.
To use the compiler without the environment variable, put a copy of
the matching runtime archive beside the executable.

```sh
CLUST_PURO=optimize CLUST_RUNTIME_LIB="$PWD/target/release/libclust_runtime.a" \
  "$work/S3/driver" run examples/clust_continuations_resources/main.cl \
  --release --overflow-checks=on
```

### PURO planning and verification

[Planning](../../compiler/src/puro/puro.cl) reads the semantic graphs with their result
loans before copy-in/out changes the ABI. A [fixed point](../../compiler/src/puro/puro_demand.cl)
propagates demands, effects and obligations. `CLUST_PURO=off` bypasses
planning, `analyze` reports the analysis and keeps baseline emission,
and `optimize` selects physical candidates. An unset mode selects
`optimize`. Set `CLUST_PURO_EXPLAIN=1` to see the decisions on stderr.

- [Bounded search](../../compiler/src/puro/puro_search.cl) groups alternatives per owner.
  It retains deterministic tie breaking, a 512-unit region budget and
  a 4,096-unit inline budget. [Tuple layouts](../../compiler/src/puro/puro_tuples.cl)
  account for connected callers. [Child frame slots](../../compiler/src/puro/puro_frames.cl)
  respect suspension and cleanup.
- [Byte operations](../../compiler/src/puro/puro_bytes.cl) and [loop recognition](../../compiler/src/puro/puro_scan.cl)
  restrict substitution to proven recurrences. [Wrapping sums](../../compiler/src/puro/puro_reduce.cl)
  require [translation validation](../../compiler/src/puro/puro_proof.cl) within 8,192 steps.
  [Checked ranges](../../compiler/src/puro/puro_ranges.cl) bound induction, peeling and unrolling.
  [Conditional updates](../../compiler/src/puro/puro_conditional.cl) protect the original fault path.
- [Regions](../../compiler/src/puro/puro_regions.cl) follow fresh owners to their uses.
  They can reserve on first push, borrow byte ranges, move bounded storage
  to the stack or retire copied buffers before suspension. [Streaming](../../compiler/src/puro/puro_stream.cl)
  updates one scalar per distinct demand. A checked sum with an unknown
  bound retains its first overflow until the original query. A local
  reduction requires an unobserved index and a side-effect-free unit step.
- [Parameter effects](../../compiler/src/puro/puro_fields.cl) and [connected readers](../../compiler/src/puro/puro_network.cl)
  determine which leaves must survive. [Packed rows](../../compiler/src/puro/puro_columns.cl)
  require a direct proof from helper bodies as well as a matching path
  summary for mutable access. [Write-back](../../compiler/src/llvm/ir_columns.cl) stores only
  those leaves, before the helper's unwind branch. The [arena](../../compiler/src/puro/puro_arena.cl)
  keeps backing memory live through the last write. [Weak identity](../../compiler/src/puro/puro_identity.cl)
  has separate placement checks.

[Physical lowering](../../compiler/src/llvm/ir_abi.cl) verifies structure, calls, moves,
initialization, cleanup and suspension again. Storage is revalidated
after ABI lowering. If a candidate fails, shared slots, masks, offsets
and dependent hints are discarded. A final emission retry starts with
a fresh native module. No application or compiler source is passed to
the Rust backend.

### Driver and bootstrap boundary

The [driver](../../compiler/src/driver/driver.cl) implements `syntax`, `check`, `emit-llvm`,
native `build` and `run` for files, directories and explicit manifests.
The [manifest reader](../../compiler/src/driver/manifest.cl) covers the application schema
for `package.name`, `package.entry` and `ffi.library_paths`. It supports
quoted keys, escapes, dotted keys, inline tables and multiline arrays.
General TOML features such as multiline strings and exact parser
diagnostics for malformed TOML are outside the tested scope.
[Native tools](../../compiler/src/driver/native_tools.cl) select target flags, artifacts and
link inputs. The [POSIX adapter](io.c) handles files, arguments, process
launch and publication of artifacts. It uses argument vectors and
private temporary paths. Async applications require the prebuilt
`libclust_runtime.a` beside the compiler or via `CLUST_RUNTIME_LIB`.
Static archives require `ar`. The external LLVM compiler and linker are
provided by Clang and the platform toolchain.

[Bootstrap](c8_bootstrap.py) freezes one tree and uses R twice to build
C-off and C-on. C-on compiles that tree to S2 and S2 compiles it again
to S3. All use `--release --overflow-checks=on`. The last two emissions
use target `optimize` and run with a nonexistent tool search path.
Python invokes Clang separately to assemble LLVM from stdin and link
the same C adapter. The compiler itself needs no async runtime. Neither
self-build invokes R, Cargo or rustc. An edited copy changes the success
message of `check`. The rebuilt generations must both expose the new
message on a fresh fixture and reproduce each other byte for byte.

### What the checks establish

[The mode comparison](c7_compare.py) tests the 107 pinned roots and both
assembled Todo sources on each of the four compiler binaries. For each
overflow setting and each target mode it compares status, LLVM and
diagnostics to R twice, once with explanations enabled. It also checks
the off/analyze IR invariant and default/optimize equivalence. No IDs,
paths or instructions in the compared streams are normalized. The
[corpus receipt](checkpoints/c7/corpus.json) identifies the [per-input
inventory](checkpoints/c7/inventory.json). Distinct LLVM modules for
each root are assembled. Objects and any raw differences remain under
the work directory.

[The compiler-input comparison](c8_self.py) enables explanations in
separate R and C-on emissions. It requires both LLVM streams to match
the clean optimized build and compares the complete stderr streams.
[The compiler trace](checkpoints/c7/self.json) records the digests and
inline decisions. The host-mode comparison in the execution receipt
counts differing lines between R's two raw LLVM files and retains up
to ten examples. This is a comparison of generated code. It does not
establish an improvement in time or memory.

[Execution checks](c8_verify.py) test each generation independently.
They cover [file builds](c6_native.py) in both native target modes,
[projects and CLI](c8_cli.py), and [corrupted proofs and graphs](../../compiler/src/probes/validation_test.cl).
On macOS a linked C client checks the actual child argument vector.
The [application checks](c8_applications.py) exercise the database kernels
with five seeds, guarded arithmetic and ordered failures. Both Todo
applications execute real Clust request handling with [deterministic
C peers](fixtures/todo_client.c) for transport and PostgreSQL. They do
not contact a live server. [Additional region cases](c7_regressions.py)
exercise local folds, index and effect barriers, direct and delegated
writes, repeated mutable uses and unwinding. A [test-only Rust oracle](oracle/execution.rs)
runs both HIR and MIR interpreters on five pure programs. Only this
separate test uses rustc after bootstrap.

To overlap tests with a build, invoke `c8_verify.py --work "$work" --stage NAME`
once each stage has its receipt. Collect all four with `--reuse` after
the full build. The [execution receipt](checkpoints/c8/tests.json)
includes stage hashes and the exact fixed-point comparison. Individual
reports for [C-off](checkpoints/c8/C-off-tests.json),
[C-on](checkpoints/c8/C-on-tests.json), [S2](checkpoints/c8/S2-tests.json)
and [S3](checkpoints/c8/S3-tests.json) include native exit codes, fault
locations and cleanup traces. The [public check receipt](checkpoints/c8/public-check.json)
covers the two builds produced by R, including the compiler sources
themselves.

Results are scoped to this native application compiler, toolchain and
corpus. The production driver remains in Rust. Bounded `eval`, the
historical Rust emitter and fallback, legacy interop, LSP, editor
plugins and rewriting the runtime are separate work. The correctness
runs do not measure performance.
