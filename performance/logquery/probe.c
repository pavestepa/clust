// Untimed Clust vector probe. Only IR references to realloc and free are
// redirected. The header records the requested size, excluding allocator costs.
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

typedef union {
    max_align_t alignment;
    size_t size;
} Header;
static size_t requests, requested, peak, live;

void *probe_realloc(void *ptr, size_t n) {
    Header *base = ptr ? (Header *)ptr - 1 : NULL;
    size_t previous = base ? base->size : 0;
    if (n > (size_t)-1 - sizeof(Header)) abort();
    Header *next = realloc(base, sizeof(Header) + n);
    if (!next) abort();
    next->size = n;
    requests++;
    requested += n;
    live = live - previous + n;
    if (peak < live) peak = live;
    return next + 1;
}

void probe_free(void *ptr) {
    if (!ptr) return;
    Header *base = (Header *)ptr - 1;
    live -= base->size;
    free(base);
}

__attribute__((destructor)) static void report(void) {
    fprintf(stderr, "%zu %zu %zu %zu\n", requests, requested, peak, live);
}

int snapshot(void) {
    fprintf(stderr, "%zu ", live);
    return 0;
}
