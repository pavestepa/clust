// Exercise the Clust ring protocol on hosts without Linux. Supply only
// mapped fields and syscall substitutes. No real kernel results are inferred.
#define _POSIX_C_SOURCE 200809L
#include "native.h"
#include <assert.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

typedef struct { uint64_t token; int32_t result; uint32_t flags; } Event;
typedef struct {
    uint32_t *sq_head, *sq_tail, *array, *dropped;
    uint32_t *cq_head, *cq_tail, *overflow;
    Event *events;
    uint32_t sq_mask, cq_mask;
} Map;
typedef struct { uint64_t token, target; uint32_t op; int fd; uint8_t *bytes; } Entry;

static uint32_t head, tail, cq_head, cq_tail, dropped, overflow, slots[4];
static Event events[8];
static Entry entries[4], pending;
static int pair[2], reverse, cleanups, interrupted, batches;
static Map map = {&head, &tail, slots, &dropped, &cq_head, &cq_tail, &overflow, events, 3, 7};
void *clust_ring_open(int *fd) {
    head = tail = cq_head = cq_tail = UINT32_MAX;
    assert(!pipe(pair));
    *fd = pair[0];
    return &map;
}
void clust_ring_close(void *ptr) {
    assert(ptr == &map && head == tail && cq_head == cq_tail);
    close(pair[0]);
    close(pair[1]);
}
void clust_ring_encode(void *ptr, uint32_t i, uint32_t op, int fd, uint8_t *data,
                       uint32_t len, uint64_t offset, uint64_t token) {
    assert(ptr == &map && i == (tail & 3) && ((op == 0 && len == 1) || op == 8));
    entries[i] = (Entry){token, offset, op, fd, data};
}
int32_t clust_ring_enter(void *ptr, uint32_t count) {
    assert(ptr == &map && tail - head == count);
    if (!interrupted++) return 0;
    if (count > 1) ++batches;
    Entry e = entries[slots[head++ & 3]];
    if (!e.op) {
        pending = e;
    } else {
        assert(pending.token == e.target && fcntl(pending.fd, F_GETFD) >= 0);
        *pending.bytes = 42; // Completion races with cancel, suppress the copy.
        Event control = {e.token, -2, 0}, target = {e.target, 1, 0};
        events[cq_tail++ & 7] = reverse ? control : target;
        events[cq_tail++ & 7] = reverse ? target : control;
    }
    return 1; // Partial submission when both entries are ready.
}

typedef struct {
    ClustTransfer op;
    int64_t n;
    uint8_t byte;
    int step;
    void *handle;
} State;
static uint32_t reader(void *p, bool *fault, void *result, Request *req) {
    State *s = p;
    (void)result;
    if (!s->step++) {
        s->op = (ClustTransfer){CLUST_RECV, pair[0], 0, &s->byte, 1};
        *req = (Request){0, &s->op, NULL, &s->n};
        return 9;
    }
    assert(*fault && !s->byte && !s->n);
    ++cleanups;
    return 0;
}
static uint32_t parent(void *p, bool *fault, void *result, Request *req) {
    State *s = p;
    assert(!*fault && !result);
    if (!s->step++) {
        *req = (Request){1, calloc(1, sizeof(State)), reader, &s->handle};
        return 4;
    }
    if (s->step == 2) { req->child = s->handle; return 6; }
    return 0;
}
int main(void) {
    for (reverse = 0; reverse < 2; ++reverse) {
        bool fault = false;
        State s = {0};
        clust_runtime_root_v3(&s, &fault, NULL, parent);
        assert(!fault && s.step == 3 && cleanups == reverse + 1);
    }
    assert(batches == 2 && head == 1 && cq_head == 1);
    puts("ring wrap, partial submit and both cancellation orders passed");
}
