## Resolution

Astra implemented `core.char.from_u32` returning `Option<char>`. The underlying
total scalar primitive maps invalid inputs to U+FFFD. The public function
rejects them before construction. Arbitrary integer casts remain invalid.
The [new fixture](../../fixtures/scalars.cl) passed in both interpreters and
both checked native modes. The [matched inventory](resolution.json) retained
99 successes. All [173 source cases](diagnostics.json) now cover synthetic
spans, joins, saturation, origins and rendered diagnostics on valid requests.
Typed empty arrays and explicit constructor arguments resolve staging errors.
Constructing notes at their owner avoids transferring a borrowed parameter.

# C1-002. Dynamic Unicode scalar construction

**Original failure.** The current diagnostic slice requires creating an owned UTF-8
string from Unicode scalar values computed at runtime. The native source
reader and location comparison have already passed. No host changes were
made in this slice.

## Verified source slice

The [location report](../c1-source/locations.json) records 54 accepted and
119 rejected PC01 inputs, including boundary scalar encodings, CR/LF/CRLF,
BOM, embedded zero bytes, invalid UTF-8, invalid lengths and seeded inputs.
Both fully native binaries matched the Rust source-only records and exit
status. The frozen default lexer oracle still passes. The host source and
binary hashes match C1-001. The `c1-source-green.tar.gz` overlay has been
restored and verified over the pinned Rust revision.

## Reproduction

Run in the experiment checkout from its root:

```sh
export CLUST_RUSTC=/missing CLUST_CARGO=/missing
for mode in off optimize
do
  CLUST_PURO="$mode" target/release/clust check performance/puro-compiler/checkpoints/c1-002/unicode-scalar.cl --release --overflow-checks=on
done
```

The [fixture](unicode-scalar.cl) appends a computed Unicode scalar (U+1F600)
to an owned String and checks all four UTF-8 bytes. The intended behavior is
a successful native build followed by exit status zero. Syntax succeeds,
checking fails at line 4, column 22 with E0312 (invalid cast). Direct native IR
emission fails with the same diagnostic in both modes. Raw streams, invocation
flags, hashes and exact statuses are in [failure.json](failure.json).
There is no native executable for this fixture.

The existing [cast checker](../../../../compiler/core/src/check/expressions/cast_expression.rs)
permits only `u8` to `char` in the integer-to-character direction.
The [String implementation](../../../../stdlib/string.cl) accepts a `char`
for dynamic scalar insertion; it has no public integer or validated UTF-8
byte conversion entry. The Rust [lexer escape decoder](../../../../compiler/frontend/src/lexer/strings.rs)
uses `char::from_u32` to accept valid Unicode scalars and reject surrogates
and values above U+10FFFF. The native port also requires that distinction
when appending a dynamically read source path to a diagnostic.

The unfinished work adds saturating span arithmetic, UTF-8 scalar decoding,
a Diagnostic type with owning notes, diagnostic rendering and probe calls.
It has not reached execution. Its additional diagnostics are preserved in
the report. Explicit array type annotations and staging scalar arguments
may resolve two of those errors. A consuming-parameter error also needs
review after the primary blocker is resolved. No check or benchmark result
for these unfinished types is claimed.

## Original decision

Recommended host extension: provide a safe scalar conversion such as
`core.char.from_u32(value: u32): Option<char>`. It must accept values from
U+0000 through U+10FFFF except U+D800 through U+DFFF, preserve the validity
invariant of `char`, handle invalid input without manufacturing a character,
and pass both interpreters and direct LLVM with PURO off and on. A checked
integer-to-char cast with an explicit failure contract could also supply the
necessary primitive. The Option form directly matches the Rust lexer API.

An alternative is to redesign the port's text representation around owned
validated byte arrays, including character values represented by scalar
integers. This would require recording a different storage model and matched
Rust controls. The original C1 token contract uses owning `String` values.

The original slice paused here. The resolution above supersedes this handoff.
