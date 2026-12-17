// Diagnostic experiment only. No compiler transformations or retained values.
// The frozen compiler is synchronous. Slots belong to active caller frames.
#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "p7_core.h"
#include "p8_selection.h"

typedef union Buffer {
    max_align_t alignment;
    struct {
        size_t size, site, frame, serial;
    } h;
} Buffer;

typedef struct {
    size_t site, serial;
    Buffer *spare;
} Frame;

static Frame stack[8192];
static size_t depth, serial, count, requested, live, peak;
static size_t held, max_held, physical_peak, hits, reused;
static size_t site_hits[SITES + 1], site_bytes[SITES + 1];

static void discard(Frame *frame) {
    if (frame->spare) {
        assert(held >= frame->spare->h.size);
        held -= frame->spare->h.size;
        free(frame->spare);
        frame->spare = NULL;
    }
}

void p7_enter(uint32_t id) {
    assert(id && id <= SITES && depth + 1 < sizeof(stack) / sizeof(*stack));
    assert(!stack[depth + 1].spare);
    stack[++depth] = (Frame){id, ++serial, NULL};
}

void p7_leave(uint32_t id) {
    assert(depth && stack[depth].site == id);
    discard(&stack[depth--]);
}

void *p7_realloc(void *ptr, size_t n) {
    assert(depth && n && n <= SIZE_MAX - sizeof(Buffer));
    size_t caller = depth;
    while (caller > 1 && core[stack[caller].site]) --caller;
    size_t id = stack[caller].site;
    Frame *owner = &stack[caller - 1];
    Buffer *next;
    if (ptr) {
        Buffer *old = (Buffer *)ptr - 1;
        assert(live >= old->h.size);
        live -= old->h.size;
        next = realloc(old, sizeof(*next) + n);
        if (!next) abort();
        // A resized block never participates in the experiment.
        next->h.site = 0;
    } else {
        if (owner->spare && owner->spare->h.site == id && owner->spare->h.size == n) {
            assert(selected[id] && held >= n);
            next = owner->spare;
            owner->spare = NULL;
            held -= n;
            hits++;
            reused += n;
            site_hits[id]++;
            site_bytes[id] += n;
        } else {
            next = realloc(NULL, sizeof(*next) + n);
            if (!next) abort();
        }
        next->h.site = selected[id] ? id : 0;
        next->h.frame = caller - 1;
        next->h.serial = owner->serial;
    }
    next->h.size = n;
    count++;
    requested += n;
    live += n;
    if (live > peak) peak = live;
    if (live + held > physical_peak) physical_peak = live + held;
    return next + 1;
}

void p7_free(void *ptr) {
    if (!ptr) return;
    Buffer *b = (Buffer *)ptr - 1;
    assert(live >= b->h.size);
    live -= b->h.size;
    if (b->h.site && b->h.frame && b->h.frame <= depth &&
        stack[b->h.frame].serial == b->h.serial && b->h.size <= LIMIT) {
        Frame *owner = &stack[b->h.frame];
        discard(owner);
        if (held <= LIMIT - b->h.size) {
            owner->spare = b;
            held += b->h.size;
            if (held > max_held) max_held = held;
            return;
        }
    }
    free(b);
}

__attribute__((destructor)) static void report(void) {
    assert(!depth && !held && !live);
    fprintf(stderr,"%zu %zu %zu %zu %zu %zu %zu %zu\n",
            count,requested,peak,live,hits,reused,max_held,physical_peak);
    for (size_t id = 1; id <= SITES; ++id) {
        if (site_hits[id]) {
            fprintf(stderr,"%zu %zu %zu\n",id,site_hits[id],site_bytes[id]);
        }
    }
}
