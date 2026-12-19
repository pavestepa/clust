# Investigate compiler RSS on Darwin

[Results](../../results/2026-12-19/coli-local-aliases/rss/README.md) · [Parent experiment](../README.md)

Prepare the two release binaries, `alloc.o` probes, specialized `driver.ll` files, staged inputs and `old.json` and `new.json` inventories as in the parent experiment. Keep the same environment and checkout path for both revisions. On macOS ARM64, run the following from the repository root in order.

```sh
set -e
export MallocNanoZone=0
lab=performance/coli-local-aliases/rss
python3 -B "$lab/release.py" --pairs 12
python3 -B "$lab/probes.py"
python3 -B "$lab/summarize.py"
```

The input is the staged compiler IR smoke program with the compiler module overlay. Both tools check the same file with `--release --overflow-checks=on` and default PURO. Every invocation must print the normal success line. Diagnostic builds and full time series stay under `target/aliases/rss`. The last command rewrites the compact results under `performance/results/2026-12-19/coli-local-aliases/rss`.

## Measurement boundaries

1. [Release processes](release.py). Alternate old/new and new/old pairs. The parent records each child's peak RSS from `wait4`. The [observer](observe.c) reads `proc_pid_rusage` about every 10 ms until exit. Report the largest observed lifetime footprint counter and the footprint at the largest sampled RSS. A poll can miss a change just before exit. The two peaks can occur at different times. This series tests memory only.
2. [Allocation order](events.c). Link the redirected compiler object to a header-based counter. Number successful requests starting at one. Feed SHA-256 two little-endian 32-bit words per operation. The first is zero for a fresh buffer or the previous request ID for that buffer. The second is the requested size or `UINT32_MAX` for a non-null free. Each resize gets a new ID. This compares sizes, order and lifetimes without relying on pointer addresses. Null frees are ignored. The header changes size classes, so these runs contribute no RSS observations.
3. [Residency](resident.c). A separate executable forwards the original allocation sizes to libc and tracks usable sizes through `malloc_size`. Every 131,072 requests it samples `TASK_VM_INFO` and `malloc_zone_statistics`. The summary retains four records per process. These are the samples closest in request count to the exact payload peak and to entry into validation, the largest sampled RSS and the final record. The `maxrss` field is the running OS high-water mark. The `end` row includes the process peak even if sampling missed it. These processes use the standalone Clust frontend without the Rust CLI shell.
4. [Stage boundaries](stages.py). Insert markers before selected calls in a separate copy of the pinned candidate IR. Link it once per diagnostic. The event digest must agree with both unmarked builds and the two marked probes must reach every boundary at the same request count. In `phases.csv`, `live` and `peak` are requested payload at entry and its running maximum. `last_request_at_peak` assigns each buffer live at the global payload peak to the window of its last allocation or resize. The other columns come from the separate residency run. A window ends at the next marker and can include cleanup or caller work.

The marked event probe also brackets the first copy and later merges of `State.slots` in `returns.visit` and the allocation of the working copy in `returns.analyze`. The counts for these sites are a subset of the live peak. Unmarked objects do not call the site counter.

The final diagnostic control recompiles a private IR copy with just the physical reservation at the merge site changed from the next power of two to the exact bound times eight bytes. The logical capacity stays unchanged. Both probes must complete, match the original request and free counts and reach every marker at the same request ordinal. Different requested sizes are expected to change the event digest. This control measures payload and usable size on one input. It is excluded from the release comparison.

All memory values in the CSV files use bytes. The event probe covers allocator calls in the generated driver module. OS ledgers cover the process and account for reusable and compressed pages differently. The diagnostic executables run sequentially after the release series. The [summary](summarize.py) uses 20,000 paired bootstrap resamples with the parent experiment's fixed seed. It reports the median and the 2.5th and 97.5th percentiles in that order. The position comparison and the calculation excluding the first pair are sensitivity checks.
