# Command line and project inputs

Start at [driver.cl](driver.cl). The exported `clust_frontend` reads one command and coordinates resolution, checking and emission. [manifest.cl](manifest.cl) resolves the package entry and FFI search paths. [native_tools.cl](native_tools.cl) constructs Clang and archiver arguments, protects source files and translates process results. File access crosses the [POSIX adapter](../../io.c) through [disk.cl](disk.cl).

[All compiler phases](../README.md)
