#define _POSIX_C_SOURCE 200809L
#include "native.h"
#include <assert.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

enum { WIDTH = 128 };
typedef struct {
    pthread_t owner;
    uint32_t mode, count, joined, cleaned, cancelled, answer;
    void *handles[WIDTH];
} Group;
typedef struct { Group *group; uint32_t id, pc, result; } Child;
typedef struct { uint32_t value, id; pthread_t owner; } Packet;
static _Atomic unsigned executed[WIDTH], replayed;

static uint32_t compute(void *data, bool *fault, void *result, Request *req) {
    Packet *p = data;
    assert(!result && !req);
    if (!fault) {
        assert(p->id == WIDTH - 1 && pthread_equal(pthread_self(), p->owner));
        ++replayed;
        return 0;
    }
    assert(!pthread_equal(pthread_self(), p->owner));
    assert(++executed[p->id] == 1);
    if (p->id % 4 == 0) {
        struct timespec delay = {0, 1000000};
        nanosleep(&delay, NULL);
    }
    p->value = p->id + 7;
    *fault = p->id == WIDTH - 1;
    return 0;
}

static uint32_t produce(void *data, bool *fault, void *result, Request *req) {
    Child *c = data;
    Group *g = c->group;
    assert(pthread_equal(pthread_self(), g->owner));
    if (!c->pc++) {
        if (g->mode == 0) {
            Packet *p = clust_worker_packet_v1(sizeof(*p));
            assert(p && !p->value);
            p->id = c->id;
            p->owner = g->owner;
            *req = (Request){sizeof(c->result), p, compute, &c->result};
            return 7;
        }
        req->delay = g->mode == 1 ? 30000 : 1 + c->id % 5;
        return 2;
    }
    if (*fault) ++g->cancelled;
    else {
        if (!g->mode) assert(c->result == c->id + 7);
        *(uint32_t *)result = c->id + 7;
    }
    ++g->cleaned;
    return 0;
}

static uint32_t root(void *data, bool *fault, void *result, Request *req) {
    Group *g = data;
    assert(!result && pthread_equal(pthread_self(), g->owner));
    if (g->count < WIDTH) {
        Child *c = calloc(1, sizeof(*c));
        c->group = g;
        c->id = g->count;
        *req = (Request){sizeof(g->answer), c, produce, &g->handles[g->count++]};
        return 4;
    }
    if (g->mode == 1) {
        for (int i = 0; i < WIDTH; ++i) clust_task_drop_v1(&g->handles[i]);
        return 0;
    }
    if (g->joined && !*fault) assert(g->answer == g->joined + 6);
    if (g->joined == WIDTH) return 0;
    assert(!*fault);
    req->child = g->handles[g->joined++];
    req->result = &g->answer;
    return 5;
}

typedef struct { unsigned depth, pc; } Level;
static uint32_t deeper(void *p, bool *fault, void *result, Request *req) {
    Level *l = p;
    assert(!*fault);
    if (!l->pc++ && l->depth) {
        Level *child = calloc(1, sizeof(*child));
        child->depth = l->depth - 1;
        *req = (Request){0, child, deeper, result};
        return 3;
    }
    if (l->pc == 1) return 1;
    ++*(unsigned *)result;
    return 0;
}

int main(void) {
    for (unsigned mode = 0; mode < 3; ++mode) {
        Group g = {.owner = pthread_self(), .mode = mode};
        bool fault = false;
        clust_runtime_root_v2(&g, &fault, NULL, root);
        assert(fault == (mode == 0));
        assert(g.cleaned == WIDTH && g.cancelled == (mode == 0 ? 1 : mode == 1 ? WIDTH : 0));
    }
    assert(replayed == 1);
    for (int i = 0; i < WIDTH; ++i) assert(executed[i] == 1);
    unsigned count = 0;
    bool fault = false;
    Level r = {2048, 0};
    clust_runtime_root_v1(&r, &fault, &count, deeper);
    assert(!fault && count == 2049);
    puts("worker, timer heap, drop, replay and deep stack passed");
}
