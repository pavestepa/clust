# Calling Rust from Clust

**Historical implementation record.** The [replacement plan](language-transition.md) retires application Rust imports, limits the bootstrap bridge to std and specifies foreign calls through FFI. The milestones and examples below describe the earlier direction.

Place `math.rs` beside `main.cl`. A module can also live in `math/mod.rs`.
Each name must identify exactly one module. Rust resolves children of Rust
modules with its usual file layout.

```rust
// math.rs
pub fn twice(n: i32) -> i32 { n * 2 }
```

```clust
// main.cl
mod math;
fn main() -> i32 { return math.twice(21); }
```

Run `clust run main.cl`. The executable exits with status 42. To consume a
crate, add a Cargo dependency under `[dependencies]` in `Clust.toml` and run
`clust run .`. For example, `api = { package = "my-api", path = "../api" }`
makes `api.twice(21)` available if the library exports that function.
Cargo builds offline, so registry dependencies must already be cached.

## Native representations

| Rust API | Clust call behavior |
| --- | --- |
| `T` | Pass the Rust value directly. Copy types can be reused. Moving a non-Copy value transfers destruction responsibility. |
| `&T`, `&mut T` | Pass the expression as an argument. The compiler can insert a borrow. Exclusive access requires writable storage, such as a local declared with `var`. |
| Borrowed result | The Rust signature determines which input can own the referenced data. Mutation, moves and task escape are checked against the live borrow. |
| `String`, `Vec<T>`, `Option<T>`, `Result<T,E>` | These are the actual Rust types in native code. Use their methods and explicit constructors for conversions, such as `String.from("hello")`. |
| Private struct or enum | Its layout and destructor belong to the defining Rust crate. Use its public constructors, methods and constants. |
| Associated items and trait methods | Write `Type.item` for an associated item, `value.method()` for an instance method and `use api.TraitName;` to bring a trait into scope. |
| Async | Await a returned future with `.await`. A borrowed future may run within the owner's lifetime. Tokio spawn requires a Send, static future. |
| Attributes and macros | Use `#[derive(Clone, Debug)]` on a native data class. Attribute and function-like macros use dotted crate paths. Invocation payloads use Rust macro syntax. |

Explicit Clust imports `core.option.Option` and `core.result.Result` use the
same native enum representations. `core.vec.Vec` and `core.string.String` use
typed wrappers in the mixed profile to preserve Clust operations such as
`reserve(capacity)` and `String.new(text)`. Their backing storage belongs to a
Rust Vec or String. At a native call the adapter can borrow the storage or
transfer the container by value without copying its allocation. Use
`from_native` and `into_native` when converting explicitly, including typed
assignments. For non-Copy vector elements use a borrowed index or Rust's
`get` method. The mixed profile's value-returning `at` requires Copy.

See the historical [handle example](../cli/tests/fixtures/legacy_mixed_main.cl) and its
[Rust implementation](../cli/tests/fixtures/legacy_mixed_device.rs). The exit code is 7,
the string length after mutation plus one destructor invocation.

## A real Cargo derive

With the following dependencies in `Clust.toml`, Serde can implement both
serialization traits on the Clust data class.

```toml
[dependencies]
serde = { version = "1", features = ["derive"] }
serde_json = "1"
```

```clust
#[derive(serde.Serialize, serde.Deserialize)]
class Message {
    pub value: i32
    new(n: i32) { self.value = n; }
}

fn main() -> i32 {
    let message = Message.new(42);
    let json = serde_json.to_string(message).unwrap();
    println(json);
    let result = serde_json.from_str<Message>(json).unwrap();
    return result.value;
}
```

Running the project prints `{"value":42}` and exits with status 42. The first
call borrows the message. The second borrows the resulting string as a slice
and returns an owned Message inside a Rust Result.

## Compilation boundaries

Local modules exporting simple scalar functions can use the full synchronous
Clust frontend, including inheritance. Rich Rust APIs use the native mixed
profile. It supports data classes with field-initializing constructors,
methods, generic parameters and destructors. Combining rich imports with
Clust inheritance, dynamic interfaces or weak references requires further
compiler integration. Other representation changes require an explicit
conversion. Unsafe operations belong inside a Rust API with a
safe public contract.

`check`, `build`, `run` and `emit-rust` use Cargo for mixed applications.
Use `run` for execution. The reference interpreter cannot execute native Rust.
The CLI obtains expanded function signatures from rustdoc JSON. The rustdoc
subprocess enables its unstable JSON flag. The application uses the selected
Rust compiler normally. Rustdoc schema changes can require an importer update.
Some diagnostics refer to generated Rust. The LSP does not yet index these
expanded APIs for completion or navigation.

## Archived CLI profiles

These profiles were moved here from the CLI guide. They are accepted only by the opt-in legacy test runner.

### Historical Rust adapters

The following archived example is accepted only by the opt-in legacy test runner. It is not a supported application syntax. Direct module and crate calls are documented in the [historical native Rust guide](rust-interop.md).

Declare an explicit Rust function path and its Clust signature. Clust paths use dots, including the `rust` attribute. The backend emits Rust path separators when generating the call.

```clust
#[rust("support.increment")]
#[safety("value must be nonnegative")]
extern "Rust" unsafe fn increment(value: i32) -> i32;

fn main() -> i32 {
    return increment(6);
}
```

The Rust implementation belongs to the `support` dependency. The caller uses ordinary syntax. Generated Rust contains the required unsafe call region and preserves the optional safety text. The declaration must match the Rust API; rustc checks the actual call signature. Unsafe preconditions remain the caller's responsibility. Safe imports use the same declaration without `unsafe` or `safety`.

The implemented boundary is deliberately limited to immutable scalar value parameters and scalar results: integers, floats, bool, char, unit and static `str`. Classes, references, mutable parameters and raw pointers are rejected at this boundary. No Clust owner or borrow may cross it implicitly. Adapter functions can be used as ordinary function values. Rust panics are caught and converted into the compiler's unwind path; initialized Clust resources are cleaned up, and a second panic during cleanup aborts.

For opaque owned objects or borrowed results use the native mixed profile.

### Historical Tokio applications

The isolated historical test runner retains the former scalar async backend. Use
`async fn main()` with a unit or i32 result. Call an async function to create a
future and use `.await` to resume when it completes. The CLI supports syntax,
check, emit-rust, build and run for these applications. Native execution uses
Tokio's multithreaded scheduler. Cargo needs the Tokio dependency cached for
offline builds. The historical program is preserved in [the test fixture](../cli/tests/fixtures/legacy_tokio.cl). Ordinary Clust applications reject the old async syntax.

- `spawn(future)` schedules an owned Send future. `task.join().await` consumes
  its handle and returns its result or propagates task failure as a panic.
  Dropping the handle requests cancellation. `task.cancel().await` waits for
  termination. Cancellation is cooperative at suspension points.
- `channel(capacity)` returns a cloneable sender and one receiver. Capacity must
  be positive. Sending awaits capacity and returns a Result. Receiving through
  a mutable receiver returns an Option. Closing the receiver rejects new sends
  and permits draining buffered messages.
- `actor(initial, capacity, handler)` starts a task with private state and a
  bounded mailbox. Each synchronous handler consumes a state and a message and
  returns the next state. Senders enqueue messages using `actor.sender()`.
  Release external senders before awaiting `actor.finish()`, which drains the
  mailbox and returns the final state. Dropping the actor requests cancellation.
- `mutex(initial)` returns a cloneable handle. For Copy state, `read().await`
  takes a snapshot and `update(message, handler).await` applies a synchronous
  state transition under exclusive access. The guard stays inside the runtime.

The async source subset supports top-level functions in the entry file, scalar
values, tuples, and owned runtime handles. The Rust backend checks task transfers
and lifetimes. Classes, Clust modules, COLI borrowing, destructors and Rust
adapters currently require the synchronous pipeline. Async check diagnostics from
Cargo refer to generated Rust. Reference eval and object emission are synchronous
only.


#### Parameters and pending futures

The async profile infers parameter contracts across direct function calls. An
ordinary parameter used only for borrowing operations (including forwarding to
another read-only parameter) borrows its handle. Passing a handle to a consuming
operation such as `drop`, returning it by value, or moving it into a local
binding uses an owned parameter. Scalar Copy parameters pass by value.
A `var` parameter borrows exclusively and requires writable storage at the call.

For example, `async fn read(value: Mutex<i32>) -> i32 { return value.read().await; }`
allows repeated `read(value).await` calls with the same mutex. Calling
`async fn next(var inbox: Receiver<i32>) -> i32` as `next(inbox)` borrows a
mutable receiver from future creation until completion or drop. A second
overlapping receive is rejected, including when neither future has been polled.

A direct `spawn(read(value))` moves the handle into a task which borrows it
internally. Use an explicit clone to retain a shareable handle in the caller.
A previously created borrowing future retains its original contract when passed
to spawn, which requires a Send, static future. A local exclusive borrow cannot
escape into a spawned task. Rust checks the generated references and their
lifetimes. This inference applies to the async profile's supported types.
