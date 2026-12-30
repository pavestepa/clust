// Match runtime/examples/readiness_cost.rs. Each lane circulates one byte
// through wait, receive and send. An idle reader is cancelled at shutdown.
#define _POSIX_C_SOURCE 200809L
#include "native.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

typedef struct {
    int pair[2], pc;
    size_t left;
    ClustTransfer op;
    int64_t n;
    uint8_t byte;
} Lane;

typedef struct {
    size_t count, launched, joined;
    Lane **lanes;
    void **tasks;
    uint64_t answer;
} Server;

static uint64_t now(void) {
    struct timespec t;
    assert(!clock_gettime(CLOCK_MONOTONIC, &t));
    return (uint64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

static uint32_t cycle(void *data, bool *fault, void *result, Request *req) {
    Lane *lane = data;
    if (*fault || (lane->pc == 0 && !lane->left)) {
        close(lane->pair[0]);
        close(lane->pair[1]);
        *(uint64_t *)result = 1;
        return 0;
    }
    if (lane->pc == 0) {
        lane->op = (ClustTransfer){CLUST_WAIT_READ, lane->pair[0], 0, NULL, 0};
        lane->pc = 1;
    } else if (lane->pc == 1) {
        assert(lane->n == 0);
        lane->op = (ClustTransfer){CLUST_RECV, lane->pair[0], 0, &lane->byte, 1};
        lane->pc = 2;
    } else if (lane->pc == 2) {
        assert(lane->n == 1 && lane->byte == 42);
        lane->op = (ClustTransfer){CLUST_SEND, lane->pair[1], 0, &lane->byte, 1};
        lane->pc = 3;
    } else {
        assert(lane->n == 1 && lane->left);
        --lane->left;
        lane->pc = 0;
        return cycle(data, fault, result, req);
    }
    *req = (Request){0, &lane->op, NULL, &lane->n};
    return 9;
}

static uint32_t serve(void *data, bool *fault, void *result, Request *req) {
    Server *s = data;
    assert(!result && !*fault);
    if (s->launched <= s->count) {
        size_t i = s->launched++;
        *req = (Request){8, s->lanes[i], cycle, &s->tasks[i]};
        return 4;
    }
    if (s->joined < s->count) {
        req->child = s->tasks[++s->joined];
        req->result = &s->answer;
        return 5;
    }
    clust_task_drop_v1(&s->tasks[0]);
    return 0;
}

int main(int argc, char **argv) {
    assert(argc == 3);
    size_t n = strtoul(argv[1], NULL, 10), total = strtoul(argv[2], NULL, 10);
    assert(n && n < 256 && total && total % n == 0);
    Server s = {.count = n, .tasks = calloc(n + 1, sizeof(void *)),
                .lanes = calloc(n + 1, sizeof(Lane *))};
    for (size_t i = 0; i <= n; ++i) {
        Lane *lane = s.lanes[i] = calloc(1, sizeof(Lane));
        lane->left = total / n;
        assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, lane->pair));
        if (i) assert(write(lane->pair[1], "*", 1) == 1);
    }
    bool fault = false;
    uint64_t start = now();
    clust_runtime_root_v3(&s, &fault, NULL, serve);
    uint64_t elapsed = now() - start;
    assert(!fault && s.answer == 1);
    printf("%zu,%zu,%llu\n", n, total, (unsigned long long)elapsed);
    free(s.lanes);
    free(s.tasks);
}
