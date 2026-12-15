// Linked only to the untimed child-frame probe. Runtime allocations do not
// enter this counter because the symbol is replaced only in the emitted IR.
#include <stdio.h>
#include <stdlib.h>

static size_t calls, bytes;

void *probe_calloc(size_t count, size_t size) {
    calls++;
    bytes += count * size;
    return calloc(count, size);
}

__attribute__((destructor)) static void report(void) {
    fprintf(stderr, "%zu %zu\n", calls, bytes);
}
