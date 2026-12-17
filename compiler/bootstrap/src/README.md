# Native invocation

[lib.rs](lib.rs) owns the narrow FFI boundary between the public CLI and [io.c](../../io.c). It converts OS arguments to a null-terminated vector, keeps their storage live for the call and serializes access to the adapter's process-local state. The optimizer override is passed as an argument so child processes keep their environment. The compiler result becomes the CLI exit code.
