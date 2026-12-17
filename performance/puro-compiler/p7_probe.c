// Diagnostic requested-byte counters for the synchronous C8 compiler.
// Charge the innermost application site on the instrumented call stack.
// Inclusive traffic is kept separately for tracing costs through helpers.
#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct {
    size_t calls, inclusive, nested_bytes;
    size_t fresh, fresh_bytes, resize, resize_bytes, largest;
    size_t live, peak, frees, local, repeat, repeat_bytes, released_bytes;
    size_t last_release_frame, last_release_size;
} Site;

typedef struct {
    size_t site, sequence, requests, bytes;
} Frame;

typedef union {
    max_align_t alignment;
    struct {
        size_t size, site, origin, parent, sequence;
    } info;
} Header;

// The generated table marks calls inside trusted library functions.
// Charge through these wrappers to the nearest application call site.
#include "p7_core.h"

static Site sites[SITES + 1];
static Frame stack[8192];
static size_t depth, sequence, requests, bytes, live, peak;

void p7_enter(uint32_t id) {
    assert(id && id <= SITES && depth + 1 < sizeof(stack) / sizeof(*stack));
    stack[++depth] = (Frame){id, ++sequence, requests, bytes};
    sites[id].calls++;
}

void p7_leave(uint32_t id) {
    assert(depth && stack[depth].site == id);
    Frame start = stack[depth--];
    sites[id].inclusive += requests - start.requests;
    sites[id].nested_bytes += bytes - start.bytes;
}

void *p7_realloc(void *ptr, size_t n) {
    assert(depth && n && n <= SIZE_MAX - sizeof(Header));
    size_t caller = depth;
    while (caller > 1 && core[stack[caller].site]) --caller;
    size_t id = stack[caller].site;
    Site *counter = &sites[id];
    Header *base = ptr ? (Header *)ptr - 1 : NULL;
    Header prev = {.info = {0}};
    if (base) prev = *base;
    Header *next = realloc(base, sizeof(Header) + n);
    if (!next) abort();
    if (prev.info.size) {
        size_t old = prev.info.size;
        assert(sites[prev.info.site].live >= old && live >= old);
        sites[prev.info.site].live -= old;
        live -= old;
        counter->resize++;
        counter->resize_bytes += n;
    } else {
        prev.info.origin = id;
        prev.info.parent = caller - 1;
        prev.info.sequence = stack[caller - 1].sequence;
        counter->fresh++;
        counter->fresh_bytes += n;
        // A conservative observed opportunity, never a proof for a rewrite.
        // Consume a free once, only within the same invocation of the caller.
        if (counter->last_release_size == n &&
            counter->last_release_frame == prev.info.sequence) {
            counter->repeat++;
            counter->repeat_bytes += n;
        }
        counter->last_release_size = 0;
    }
    prev.info.size = n;
    prev.info.site = id;
    next->info = prev.info;
    requests++;
    bytes += n;
    live += n;
    if (live > peak) peak = live;
    counter->live += n;
    if (counter->live > counter->peak) counter->peak = counter->live;
    if (n > counter->largest) counter->largest = n;
    return next + 1;
}

void p7_free(void *ptr) {
    if (!ptr) return;
    Header *base = (Header *)ptr - 1;
    size_t n = base->info.size;
    Site *last = &sites[base->info.site];
    Site *origin = &sites[base->info.origin];
    assert(last->live >= n && live >= n);
    last->live -= n;
    live -= n;
    origin->frees++;
    origin->released_bytes += n;
    if (depth >= base->info.parent && stack[base->info.parent].sequence == base->info.sequence) {
        origin->local++;
        origin->last_release_frame = base->info.sequence;
        origin->last_release_size = n;
    }
    free(base);
}

__attribute__((destructor)) static void report(void) {
    assert(!depth && !live);
    fprintf(stderr, "%zu %zu %zu %zu\n", requests, bytes, peak, live);
    for (size_t id = 1; id <= SITES; ++id) {
        Site *s = &sites[id];
        assert(!s->live && s->fresh == s->frees);
        if (!s->inclusive) continue;
        fprintf(stderr, "%zu %zu %zu %zu %zu %zu %zu %zu %zu %zu %zu %zu %zu %zu\n",
                id, s->calls, s->inclusive, s->nested_bytes, s->fresh, s->fresh_bytes,
                s->resize, s->resize_bytes, s->largest, s->peak, s->local, s->repeat, s->repeat_bytes, s->released_bytes);
    }
}
