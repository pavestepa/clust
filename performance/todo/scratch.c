// Test control for the single-threaded native HTTP handler only.
// The harness replays bounded inputs. Fail the trial on any unsupported size,
// concurrent demand above four slots, invalid release or outstanding buffer.
#include <stddef.h>
#include <stdlib.h>

typedef union {
    max_align_t alignment;
    unsigned char data[4096];
} Slot;

static Slot slots[4];
static unsigned used;

void *probe_alloc(void *old, size_t size) {
    if (!size || size > sizeof(Slot)) abort();
    if (old) {
        // Every live slot already has its full backing store.
        for (unsigned i = 0; i < 4; ++i)
            if (old == &slots[i] && (used & (1u << i))) return old;
        abort();
    }
    for (unsigned i = 0; i < 4; ++i) {
        if (used & (1u << i)) continue;
        used |= 1u << i;
        return &slots[i];
    }
    abort();
}

void probe_free(void *ptr) {
    if (!ptr) return;
    for (unsigned i = 0; i < 4; ++i) {
        if (ptr == &slots[i] && (used & (1u << i))) {
            used &= ~(1u << i);
            return;
        }
    }
    abort();
}

__attribute__((destructor)) static void verify(void) {
    if (used) abort();
}
