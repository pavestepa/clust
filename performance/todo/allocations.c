// Separate untimed probe for requested Clust vector storage.
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

typedef union { max_align_t alignment; size_t bytes; } Prefix;
static size_t calls, requested, live, peak;

void *probe_alloc(void *old, size_t size) {
    Prefix *pointer = old ? (Prefix *)old - 1 : NULL;
    size_t before = pointer ? pointer->bytes : 0;
    Prefix *p = realloc(pointer, sizeof(Prefix) + size);
    if (!p) return NULL;
    p->bytes = size;
    calls++;
    requested += size;
    live = live - before + size;
    if (live > peak) peak = live;
    return p + 1;
}

void probe_free(void *ptr) {
    if (!ptr) return;
    Prefix *p = (Prefix *)ptr - 1;
    live -= p->bytes;
    free(p);
}

__attribute__((destructor)) static void report(void) {
    fprintf(stderr, "%zu %zu %zu %zu\n", calls, requested, peak, live);
}
