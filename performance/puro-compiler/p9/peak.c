// Track allocation lifetimes on the synchronous compiler's call stack.
// Recover the exact first peak lazily at the next resize or release.
#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "sites.h"
#include "phases.h"

typedef struct {
    size_t site, seq, phase, owner, start, live_at_entry;
} Frame;

typedef union {
    max_align_t align;
    struct {
        size_t size, origin, last, phase, born, parent, seq, phase_seq;
    } h;
} Header;

typedef struct {
    size_t blocks, bytes, largest, escaped, small, already_born, before_next, transient;
} Count;

static Frame stack[8192], active[8192];
static size_t depth, sequence, requests, total, peak, live, stamp, target, captured;
static size_t peak_depth, peak_seq, peak_blocks, blocks, high_blocks;
static Count origin[SITES+1], last[SITES+1], phase[SITES+1];
static size_t phase_peak[SITES+1], born[SITES+1], local[SITES+1], local_bytes[SITES+1];

__attribute__((constructor)) static void init(void) {
    const char *goal = getenv("PURO_P9_PEAK");
    assert(goal);
    target = strtoull(goal, NULL, 10);
}

void p9_enter(uint32_t id) {
    assert(id && id <= SITES && depth+1 < 8192);
    Frame caller = stack[depth];
    ++depth;
    stack[depth] = (Frame){id, ++sequence, driver[id] ? depth : caller.phase,
                           core[id] && caller.owner ? caller.owner : depth, requests, live};
    if (driver[id]) phase_peak[id] = live;
}

void p9_leave(uint32_t id) {
    assert(depth && stack[depth].site == id);
    Frame f = stack[depth--];
    if (driver[id] && requests != f.start) {
        fprintf(stderr, "P %u %zu %zu %zu %zu %zu %zu\n", id, f.seq, f.start, requests,
                f.live_at_entry, phase_peak[id], live);
    }
}

static void record(Count *c, size_t n, int escaped, int earlier, int same, int short_lived) {
    ++c->blocks;
    c->bytes += n;
    if (c->largest < n) c->largest = n;
    if (escaped) c->escaped += n;
    if (n <= 256) c->small += n;
    if (earlier) c->already_born += n;
    if (same) c->before_next += n;
    if (short_lived) c->transient += n;
}

static void remove_block(Header *p) {
    size_t n = p->h.size;
    assert(live >= n);
    live -= n;
    if (!stamp || p->h.born > stamp) return;
    // At the first change after the peak this header describes exactly
    // the version that was live then. A new resize receives a new stamp.
    captured += n;
    int escaped = p->h.parent > peak_depth || active[p->h.parent].seq != p->h.seq;
    int earlier = p->h.phase_seq != peak_seq;
    int same = peak_seq && stack[stack[depth].phase].seq == peak_seq;
    int short_lived = requests == stamp;
    record(&origin[p->h.origin], n, escaped, earlier, same, short_lived);
    record(&last[p->h.last], n, escaped, earlier, same, short_lived);
    record(&phase[p->h.phase], n, escaped, earlier, same, short_lived);
}

static void *resize(void *ptr, size_t n, size_t site, size_t parent) {
    assert(n && n <= SIZE_MAX - sizeof(Header) && site > 0 && site <= SITES);
    Header *old = ptr ? (Header *)ptr-1 : NULL;
    int fresh = old == NULL;
    if (old) remove_block(old);
    Header *p = realloc(old, sizeof(*p)+n);
    if (!p) abort();
    size_t outer = stack[depth].phase;
    if (fresh) {
        p->h.origin = site;
        p->h.phase = stack[outer].site;
        p->h.phase_seq = stack[outer].seq;
        p->h.parent = parent;
        p->h.seq = stack[parent].seq;
        ++born[p->h.phase];
        if (++blocks > high_blocks) high_blocks = blocks;
    }
    p->h.born = ++requests;
    p->h.size = n;
    p->h.last = site;
    live += n;
    total += n;
    size_t phase_id = stack[outer].site;
    if (live > phase_peak[phase_id]) phase_peak[phase_id] = live;
    if (live > peak) peak = live;
    if (live == target && !stamp) {
        stamp = requests;
        peak_seq = stack[outer].seq;
        peak_depth = depth;
        peak_blocks = blocks;
        memcpy(active, stack, sizeof(Frame)*(depth+1));
        fprintf(stderr,"K %zu %zu %zu %zu", stamp, peak_blocks, phase_id, site);
        for (size_t i=1; i<=depth; ++i) fprintf(stderr," %zu", stack[i].site);
        fputc('\n',stderr);
    }
    return p+1;
}

void *p9_realloc(void *ptr, size_t n) {
    size_t caller = stack[depth].owner;
    assert(caller);
    return resize(ptr,n,stack[caller].site,caller-1);
}

void *p9_seed(uint32_t id, size_t n) {
    return resize(NULL,n,id,depth);
}

void p9_free(void *ptr) {
    if (!ptr) return;
    Header *p = (Header *)ptr-1;
    remove_block(p);
    if (p->h.phase_seq && stack[stack[depth].phase].seq == p->h.phase_seq) {
        ++local[p->h.phase];
        local_bytes[p->h.phase] += p->h.size;
    }
    assert(blocks);
    --blocks;
    free(p);
}

static void dump(char type, size_t id, Count c) {
    if (c.blocks) fprintf(stderr,"%c %zu %zu %zu %zu %zu %zu %zu %zu %zu\n",
        type,id,c.blocks,c.bytes,c.largest,c.escaped,c.small,c.already_born,c.before_next,c.transient);
}

__attribute__((destructor)) static void finish(void) {
    fprintf(stderr,"T %zu %zu %zu %zu %zu %zu\n",requests,total,peak,live,high_blocks,captured);
    assert(!depth && !live && !blocks && stamp && target==peak && captured==peak);
    for (size_t i=0;i<=SITES;++i) {
        dump('O',i,origin[i]);
        dump('L',i,last[i]);
        dump('D',i,phase[i]);
        if (born[i]) fprintf(stderr,"B %zu %zu %zu %zu\n",i,born[i],local[i],local_bytes[i]);
    }
}
