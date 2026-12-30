#define _POSIX_C_SOURCE 200809L
#include "native.h"
#include <assert.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

typedef struct {
    ClustTransfer op;
    int64_t n;
    uint8_t bytes[4096];
    size_t left;
} State;

static uint64_t now(void) {
    struct timespec t;
    assert(!clock_gettime(CLOCK_MONOTONIC, &t));
    return (uint64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

static uint32_t step(void *data, bool *fault, void *result, Request *req) {
    State *s = data;
    assert(!*fault && !result);
    if (s->n != -1) {
        assert(s->n == 4096);
        for (size_t i = 0; i < sizeof(s->bytes); ++i) assert(s->bytes[i] == 42);
    }
    if (!s->left) return 0;
    --s->left;
    *req = (Request){0, &s->op, NULL, &s->n};
    return 9;
}

int main(int argc, char **argv) {
    assert(argc == 3);
    int fd = open(argv[1], O_RDONLY);
    assert(fd >= 0);
    State s = {.n = -1, .left = strtoul(argv[2], NULL, 10)};
    s.op = (ClustTransfer){CLUST_READ_AT, fd, 0, s.bytes, sizeof(s.bytes)};
    bool fault = false;
    uint64_t start = now();
    clust_runtime_root_v3(&s, &fault, NULL, step);
    printf("%llu 0 0\n", (unsigned long long)(now() - start));
    assert(!fault && !s.left);
    close(fd);
}
