// Diagnostic binary only. Keep the existing request accounting, and
// include the incoming live payload in each phase's high-water mark.
#include <assert.h>
#define probe_realloc counted_resize
#include "../../logquery/probe.c"
#undef probe_realloc

enum { PHASES = 5 };
static size_t stage, maxima[PHASES];
static unsigned visits[PHASES];

void p13_mark(unsigned id) {
    assert(id > 0 && id < PHASES);
    stage = id;
    ++visits[id];
    if (maxima[id] < live) maxima[id] = live;
}

void *probe_realloc(void *ptr, size_t n) {
    void *result = counted_resize(ptr, n);
    if (maxima[stage] < live) maxima[stage] = live;
    return result;
}

__attribute__((destructor)) static void windows(void) {
    size_t highest = 0;
    fputs("P13", stderr);
    for (size_t i = 0; i < PHASES; ++i) {
        if (highest < maxima[i]) highest = maxima[i];
        fprintf(stderr, " %zu", maxima[i]);
    }
    for (size_t i = 1; i < PHASES; ++i) fprintf(stderr, " %u", visits[i]);
    fputc('\n', stderr);
    assert(highest == peak && !live);
}
