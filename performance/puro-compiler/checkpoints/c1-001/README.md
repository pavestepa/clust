# C1-001. Native managed token storage

**Resolved on 16 December 2026.** The user approved support for native
managed aggregates and growable arrays with element destructors. The original
owned token representation now builds and executes. Continue from the
[current handoff](../../../../docs/native-compiler-checkpoints.md#compiler-in-clust-experiment).
The full C1 source model remains open.

## Verified host

Use the [resume commands](../../README.md#c1-host-and-resume-commands).
The [resolution manifest](resolution.json) identifies the changed compiler and test
sources over the pinned Rust revision, compiler and runtime hashes, input counts,
successful probes, example output and assembled Todo IR. The runtime hash is
unchanged. The reference frontend and frozen C0 tree stay untouched.

The native layout now embeds owned string and vector descriptors in aggregates.
Element cleanup follows the active variant, class field mask and initialized
prefix. Growth transfers ownership. Pop retires its slot. Failed insertion
destroys its argument. Clear leaves the allocation reusable. On replacement
the new value is committed before the old value is destroyed. PURO excludes
nested owners and observed identities from packed projections.

The ten [host regression tests](../../../../cli/tests/commands/managed_vectors.rs) compare destructor
traces with the evaluator and cover failed construction, bounds, clear, growth,
pop, replacement, unwinding, a second panic and observed concrete identity.
At the field-mask boundary, 64 fields work and the next width gives a
diagnostic before any invalid shift. A [test allocator](../../../../cli/tests/commands/managed_allocations.c) records
all generated buffer allocations in a token workload. In each mode the normal
run released every allocation. Denying each of 16 allocation requests in turn
produced status 101 and no outstanding allocation or invalid free. This is
specific to the tested workload. Inherited weak identity still requires a
concrete-target adapter and is refused during direct emission.

| Check on the same 107 inputs | Original C0 | Managed host |
| --- | ---: | ---: |
| Syntax | 107 | 107 |
| Type checking | 103 | 103 |
| Native LLVM per mode | 95 | 99 |

All 95 previously successful IR outputs matched byte for byte in each mode.
The four additional examples ran with checked arithmetic and Rust tools disabled.
Both assembled Todo inputs retained identical IR in all three modes. The
byte-buffer, owned-text and owned-token probes passed in both execution modes.
These results establish host capabilities only. The compiler port and its
performance measurements remain separate gates.

## Last passing scope before the incident

The frozen Rust revision is
`1fcb467c05262b6a9539cca29259ff76305bf66c`. A separate build of the compiler
and runtime completed with cached dependencies. The 96 reference tests passed.
Twice, all 107 standalone inputs reproduced the documented outcomes (107 grammar
successes, 103 type-check successes, 95 native IR successes per mode). Both
assembled Todo sources also emitted reproducible IR in all three modes. The
comparator rejected changed spans, missing notes, swapped edges and truncation.
Add/modify/delete snapshot restoration passed, as did native smoke execution.

The C1 byte-buffer capability probe ran four input cases under each of off and
optimize, with native emission and Rust tools disabled. The actual byte and line
counts matched all expected values. This is a partial capability check. Source
locations, complete lexer results, the port and performance tests remain unfinished.

The last passing command was:

```sh
python3 performance/puro-compiler/lab.py probe byte-buffer --frozen
```

## Original failure on C0

Run from the root of the experiment branch after the C0 preparation:

```sh
python3 performance/puro-compiler/lab.py probe owned-tokens --frozen
```

The [fixture](../../fixtures/owned-tokens.cl) constructs a dynamically extended
owned `String`, embeds it in a tagged token and appends the token to
`Array<Token>`. It then reads the payload and requires its length to be 11.
This directly exercises the reference lexer's `Vec<Token>` with
`TokenKind::Word(String)`, and its later ownership and cleanup requirements.

| Phase | Host PURO off | Host PURO optimize |
| --- | --- | --- |
| syntax | Exit 0 | Exit 0 |
| check | Exit 0 | Exit 0 |
| emit-llvm | Exit 1 | Exit 1 |
| Native build and run | Skipped | Skipped |

Expected native emission succeeds and the linked probe returns 0 with empty
output. Actual stderr in both modes is exactly:

```text
aggregate requires managed class storage
```

Stdout is empty. The first difference is the native emission exit status.
The [recorded probe](owned-tokens.json) preserves each invocation, flags,
hashes and diagnostic. The native tool environment used the matching prebuilt
runtime and nonexistent rustc and Cargo paths. Explain and timing flags were
unset. No Rust fallback or candidate binary was allowed.

The first version of the probe used lowercase `string`, which resolves to
`Type::Str` in the pinned checker. Its simple token storage passed, but direct
`Array<string>` failed at checking with E0900. Those are immutable-text controls
and are not evidence of owning text support. The probe was corrected to use
`core.string.String`, whose suffix can allocate and whose destructor releases
owned storage. This corrected the test representation, without changing compiler
code. The direct `Array<String>` fixture was prepared at the stop and subsequently passed on the updated host.

The pinned validator refused nested managed strings, vectors and tracked
class owners. Its vector emitter also rejected elements requiring drop glue.
Both refusals predated the experiment. The chosen resolution keeps the
original owning representation. A separate string pool would change the
allocation and lifetime model and require another matched Rust control.

## Preservation

Local verified archives (relative to this experiment directory):

| Point | Archive | SHA-256 |
| --- | --- | --- |
| C0 | `checkpoints/archives/c0-green.tar.gz` | `3680ff20c231665eab771ec8d1b24d92c8dc7ddfbb911dd24e20d6bba0677174` |
| C1 byte-buffer pass | `checkpoints/archives/c1-buffer-green.tar.gz` | `36b90803031cfb876518baee57c43bdc691e5a12b58c07acacc662a98182cb96` |

The C1 byte-buffer snapshot predates correction of the owned-token fixture.
The separate unfinished snapshot `checkpoints/archives/c1-001-blocked.tar.gz`
captures the corrected fixture, blocked handoff, runner and this incident.
Its `.tar.json` receipt beside the archive records all file hashes, modes,
base, archive hash and reconstruction verification. Archives remain local and
Git-ignored. All current files remain in the checkout.

The verified `checkpoints/archives/c1-managed-green.tar.gz` overlay includes
the host changes, tests, runner and documentation. Its adjacent receipt
records the hash and recovery check. This snapshot covers the host portion of C1.
