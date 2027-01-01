# Clust examples

Run `clust check examples/clust_counter/main.cl` or `clust run examples/clust_counter/main.cl` from the repository root. Several examples return a computed value as the process exit code. The counter returns 5.

Start with [method declarations](clust_counter/main.cl), [automatic copies](classes/main.cl), [array aliases and explicit copies](typed_array/main.cl), [UTF-8 strings](clust_string/main.cl) and [tasks sharing a counter](clust_async/main.cl). The table links the documentation to the source files.

Run `clust run examples/application_semantics/main.cl` to try the [default object and task rules](../docs/semantics/behavior.md#assignment-and-authority). The example checks identity through a factory and a getter, both paths of a conditional setter, rebinding in an inner scope and selection between two objects. It also checks indexed mutation, an independent array snapshot and `[Copy]` assignment.

Run `clust run examples/linked_tasks/main.cl` to see two tasks update different fields while their parent finishes a separate task. The parent reads the first result before the second `join()`. Moving the read of `drafts.second.done` above that wait produces `E0950`. Both examples exit with code `0` when their assertions pass.

## Console programs

Build the CLI and runtime with `cargo build --release --locked -p clust -p clust-runtime` and add `target/release` to PATH. Each example uses only the [public console APIs](../docs/stdlib-console.md). The first three accept standard input when the file is omitted or supplied as `-`.

| Command | Behavior |
| --- | --- |
| [cat](cat/main.cl) · `clust run examples/cat/main.cl -- README.md SPEC.md` | Copy one or more files byte for byte. |
| [wc](wc/main.cl) · `clust run examples/wc/main.cl -- SPEC.md` | Count LF bytes, words separated by ASCII whitespace and total bytes. |
| [grep](grep/main.cl) · `clust run examples/grep/main.cl -- "pub fn" stdlib/io.cl` | Print lines containing a literal substring. Exit with 0 for matches, 1 for no matches and 2 for errors. |
| [ls](ls/main.cl) · `clust run examples/ls/main.cl -- stdlib` | List a directory in host order, including hidden names. The default directory is the current one. |

## CSV report

Run `clust run examples/data_report/report.cl -- examples/data_report/events.csv target/report.html.gz` from the repository root. The [report example](data_report/report.cl) validates timestamps and operations, uses bound SQLite parameters, generates an escaped HTML summary and prints per-stage timings as JSON. Read the output with `gzip -cd target/report.html.gz`. See [runtime prerequisites](../docs/stdlib-extended.md#installation-and-example).

## REST service

Run `clust run examples/rest_api/server.cl -- --allow-shutdown` to start the [counter service](rest_api/server.cl) on an ephemeral loopback port. Follow the [request examples](../docs/stdlib-network.md#run-a-rest-service) to read, replace and reset a value and then drain the server. Without the flag the shutdown route is disabled.

## Compiler coverage

Use the same runtime selection for `check`, `build` and `run`. Build the [Clust runtime](../runtime/README.md#native-clust-runtime) and set `CLUST_RUNTIME=clust` for native LLVM with [file_read](file_read/main.cl), [file_write](file_write/main.cl) and [tcp_echo](tcp_echo/main.cl). These examples also support the Rust fallback. For file reads, run `printf 'Clust\n' > sample.txt` in a temporary working directory before starting the executable. TCP echo needs permission to bind a local port.

[clust_weak_identity](clust_weak_identity/main.cl) uses the same observed object through its concrete and base types.

For example, `clust run examples/clust_weak_identity/main.cl` prints 1 and 9 on separate lines and returns 14.

## Example index

| Target example | Runnable profile |
| --- | --- |
| [application_semantics](../docs/target-examples/application_semantics.cl) | [Native and Rust](application_semantics/main.cl) |
| [linked_tasks](../docs/target-examples/linked_tasks.cl) | [Native and Rust](linked_tasks/main.cl) |
| [arithmetic](../docs/target-examples/arithmetic.cl) | [Current compiler](arithmetic/main.cl) |
| [ffi](../docs/target-examples/ffi.cl) | [Current compiler](ffi/main.cl) |
| [file_read](../docs/target-examples/file_read.cl) | [Clust runtime or Rust fallback](file_read/main.cl) |
| [file_write](../docs/target-examples/file_write.cl) | [Clust runtime or Rust fallback](file_write/main.cl) |
| [tcp_echo](../docs/target-examples/tcp_echo.cl) | [Clust runtime or Rust fallback](tcp_echo/main.cl) |
| [borrowed_callables](../docs/target-examples/borrowed_callables.cl) | [Current compiler](borrowed_callables/main.cl) |
| [borrowed_classes](../docs/target-examples/borrowed_classes.cl) | [Current compiler](borrowed_classes/main.cl) |
| [borrowed_results](../docs/target-examples/borrowed_results.cl) | [Current compiler](borrowed_results/main.cl) |
| [borrowed_storage](../docs/target-examples/borrowed_storage.cl) | [Current compiler](borrowed_storage/main.cl) |
| [borrowed_storage_write](../docs/target-examples/borrowed_storage_write.cl) | [Current compiler](borrowed_storage_write/main.cl) |
| [classes](../docs/target-examples/classes.cl) | [Current compiler](classes/main.cl) |
| [clust_animals](../docs/target-examples/clust_animals.cl) | [Current compiler](clust_animals/main.cl) |
| [clust_async](../docs/target-examples/clust_async.cl) | [Current compiler](clust_async/main.cl) |
| [clust_captures](../docs/target-examples/clust_captures.cl) | [Current compiler](clust_captures/main.cl) |
| [clust_closures](../docs/target-examples/clust_closures.cl) | [Current compiler](clust_closures/main.cl) |
| [clust_continuations](../docs/target-examples/clust_continuations.cl) | [Current compiler](clust_continuations/main.cl) |
| [clust_continuations_resources](../docs/target-examples/clust_continuations_resources.cl) | [Current compiler](clust_continuations_resources/main.cl) |
| [clust_counter](../docs/target-examples/clust_counter.cl) | [Current compiler](clust_counter/main.cl) |
| [clust_defaults](../docs/target-examples/clust_defaults.cl) | [Current compiler](clust_defaults/main.cl) |
| [clust_dynamic](../docs/target-examples/clust_dynamic.cl) | [Current compiler](clust_dynamic/main.cl) |
| [clust_generic_dynamic](../docs/target-examples/clust_generic_dynamic.cl) | [Current compiler](clust_generic_dynamic/main.cl) |
| [clust_generic_inheritance](../docs/target-examples/clust_generic_inheritance.cl) | [Current compiler](clust_generic_inheritance/main.cl) |
| [clust_iteration](../docs/target-examples/clust_iteration.cl) | [Current compiler](clust_iteration/main.cl) |
| [clust_results](../docs/target-examples/clust_results.cl) | [Current compiler](clust_results/main.cl) |
| [clust_rust](../docs/target-examples/clust_rust.cl) | [Current compiler](clust_rust/main.cl) |
| [clust_string](../docs/target-examples/clust_string.cl) | [Current compiler](clust_string/main.cl) |
| [clust_vec](../docs/target-examples/clust_vec.cl) | [Current compiler](clust_vec/main.cl) |
| [clust_weak](../docs/target-examples/clust_weak.cl) | [Current compiler](clust_weak/main.cl) |
| [clust_weak_backedge](../docs/target-examples/clust_weak_backedge.cl) | [Current compiler](clust_weak_backedge/main.cl) |
| [clust_weak_identity](../docs/target-examples/clust_weak_identity.cl) | [Native and Rust](clust_weak_identity/main.cl) |
| [destructors](../docs/target-examples/destructors.cl) | [Current compiler](destructors/main.cl) |
| [enum_refinement](../docs/target-examples/enum_refinement.cl) | [Current compiler](enum_refinement/main.cl) |
| [function_values](../docs/target-examples/function_values.cl) | [Current compiler](function_values/main.cl) |
| [interfaces](../docs/target-examples/interfaces.cl) | [Current compiler](interfaces/main.cl) |
| [mixed_rust](../docs/target-examples/mixed_rust.cl) | [Current compiler](mixed_rust/main.cl) |
| [owned_buffer](../docs/target-examples/owned_buffer.cl) | [Current compiler](owned_buffer/main.cl) |
| [private_members](../docs/target-examples/private_members.cl) | [Current compiler](private_members/main.cl) |
| [scalar_buffer](../docs/target-examples/scalar_buffer.cl) | [Current compiler](scalar_buffer/main.cl) |
| [storage_modes](../docs/target-examples/storage_modes.cl) | [Current compiler](storage_modes/main.cl) |
| [typed_array](../docs/target-examples/typed_array.cl) | [Current compiler](typed_array/main.cl) |
| [unsafe](../docs/target-examples/unsafe.cl) | [Current compiler](unsafe/main.cl) |
| [views](../docs/target-examples/views.cl) | [Current compiler](views/main.cl) |
| [virtual_methods](../docs/target-examples/virtual_methods.cl) | [Current compiler](virtual_methods/main.cl) |

## Performance workloads

| Target workload | Benchmark input for the current compiler |
| --- | --- |
| [array_sum](../docs/target-examples/bench/array_sum.cl) | [Current compiler](../performance/bench/array_sum.cl) |
| [class_alloc](../docs/target-examples/bench/class_alloc.cl) | [Current compiler](../performance/bench/class_alloc.cl) |
| [class_alloc_elidable](../docs/target-examples/bench/class_alloc_elidable.cl) | [Current compiler](../performance/bench/class_alloc_elidable.cl) |
| [collatz](../docs/target-examples/bench/collatz.cl) | [Current compiler](../performance/bench/collatz.cl) |
| [fib](../docs/target-examples/bench/fib.cl) | [Current compiler](../performance/bench/fib.cl) |
| [lcg](../docs/target-examples/bench/lcg.cl) | [Current compiler](../performance/bench/lcg.cl) |
| [point_step](../docs/target-examples/bench/point_step.cl) | [Current compiler](../performance/bench/point_step.cl) |
