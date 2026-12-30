// The same object drives the reference and the replacement. No foreign task
// handle or borrowed stack address escapes a call to the root.
#define _DARWIN_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#include "native.h"
#include <assert.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef uint64_t (*Kernel)(const uint8_t *, size_t);
#ifdef KERNELS
extern uint64_t kv(const uint8_t *, size_t), mq(const uint8_t *, size_t),
    logs(const uint8_t *, size_t), world(const uint8_t *, size_t), graph(const uint8_t *, size_t);
#endif
static uint64_t clock_ns(void) {
#ifdef __APPLE__
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
#else
    struct timespec t;
    assert(!clock_gettime(CLOCK_MONOTONIC, &t));
    return (uint64_t)t.tv_sec * 1000000000 + t.tv_nsec;
#endif
}

enum { YIELD, SPAWN, STACK, TIMER, WORKER, KERNEL };
typedef struct {
    uint32_t mode, turns, i, pc;
    uint64_t value, expected;
    void *handle;
    pthread_t owner;
    uint8_t *data;
    size_t size;
    Kernel kernel;
    uint64_t *samples, start;
} State;

static uint32_t child(void *p, bool *fault, void *result, Request *req) {
    assert(!*fault && !req->resume && !req->child && !req->result && !req->delay);
    uint32_t *pc = p;
    if (!(*pc)++) return 1;
    *(uint64_t *)result = 42;
    return 0;
}

typedef struct {
    uint64_t value;
    pthread_t owner;
} Packet;

static uint32_t work(void *p, bool *fault, void *result, Request *req) {
    Packet *packet = p;
    assert(!req && !result && fault && !*fault && !pthread_equal(pthread_self(), packet->owner));
    packet->value = 42;
    return 0;
}

static uint32_t step(void *p, bool *fault, void *result, Request *req) {
    State *s = p;
    assert(!*fault && result == &s->value);
    if (s->mode == SPAWN && s->handle) {
        req->child = s->handle;
        s->handle = NULL;
        req->result = result;
        return 5;
    }
    if (s->i && (s->mode == SPAWN || s->mode == STACK || s->mode == WORKER)) {
        assert(s->value == 42 && pthread_equal(s->owner, pthread_self()));
        s->value = 0;
    }
    if (s->samples) {
        uint64_t now = clock_ns();
        if (s->i) s->samples[s->i - 1] = now - s->start;
        s->start = now;
    }
    if (s->i == s->turns) return 0;
    ++s->i;
    switch (s->mode) {
    case YIELD: return 1;
    case SPAWN:
        *req = (Request){sizeof(uint64_t), calloc(1, sizeof(uint32_t)), child, &s->handle};
        return 4;
    case STACK:
        s->pc = 0;
        *req = (Request){0, &s->pc, child, result};
        return 8;
    case TIMER: req->delay = 1; return 2;
    case WORKER: {
        Packet *packet = clust_worker_packet_v1(sizeof(*packet));
        assert(packet);
        packet->owner = s->owner;
        *req = (Request){sizeof(uint64_t), packet, work, result};
        return 7;
    }
    case KERNEL:
        assert(s->kernel(s->data, s->size) == s->expected);
        return 1;
    default: abort();
    }
}

static int order(const void *a, const void *b) {
    uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
    return (x > y) - (x < y);
}

int main(int argc, char **argv) {
    assert(argc >= 3);
    State s = {.mode = (uint32_t)atoi(argv[1]), .turns = (uint32_t)atoi(argv[2]),
               .owner = pthread_self()};
    assert(s.turns);
#ifdef KERNELS
    if (s.mode == KERNEL) {
        Kernel functions[] = {kv, mq, logs, world, graph};
        assert(argc == 6 && (unsigned)atoi(argv[3]) < 5);
        s.kernel = functions[atoi(argv[3])];
        FILE *input = fopen(argv[4], "rb");
        assert(input && !fseek(input, 0, SEEK_END));
        s.size = (size_t)ftell(input);
        rewind(input);
        s.data = malloc(s.size);
        assert(fread(s.data, 1, s.size, input) == s.size);
        fclose(input);
        s.expected = strtoull(argv[5], NULL, 10);
        assert(s.kernel(s.data, s.size) == s.expected);
    }
#endif
    if (getenv("MEASURE_LATENCY")) s.samples = calloc(s.turns, sizeof(uint64_t));
    bool fault = false;
    uint64_t start = clock_ns();
    clust_runtime_root_v2(&s, &fault, &s.value, step);
    uint64_t ns = clock_ns() - start;
    assert(!fault && s.i == s.turns);
    uint64_t p50 = 0, p99 = 0;
    if (s.samples) {
        qsort(s.samples, s.turns, sizeof(uint64_t), order);
        p50 = s.samples[s.turns / 2];
        p99 = s.samples[(size_t)s.turns * 99 / 100];
    }
    printf("%llu %llu %llu\n", (unsigned long long)ns, (unsigned long long)p50,
           (unsigned long long)p99);
    free(s.samples);
    free(s.data);
}
