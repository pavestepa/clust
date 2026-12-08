# Opaque handles through C FFI

The C provider allocates, uses and releases its private device in a single adapter call. Clust receives the scalar result.

On macOS or Linux, build the static library and then run Clust from this directory.

```sh
cc -c device.c -o device.o
ar rcs libdevice.a device.o
clust run .
```

The expected exit code is 7. The library's release counter is single-threaded.
The historical direct Rust example is preserved in the interoperability tests.
