# Opaque handles through C FFI

The provider allocates the handle and retains its private layout. A successful
make call returns one owned handle, and close consumes it. The caller checks
for allocation failure and uses a read pointer for the size operation.

On macOS or Linux, build the static library and then run Clust from this directory.

```sh
cc -c device.c -o device.o
ar rcs libdevice.a device.o
clust run .
```

The expected exit code is 7. The library's release counter is single-threaded.
The historical direct Rust example is preserved in the interoperability tests.
