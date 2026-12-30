#define _POSIX_C_SOURCE 200809L
#include "native.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static uint64_t now(void) {
    struct timespec t;
    assert(!clock_gettime(CLOCK_MONOTONIC, &t));
    return (uint64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

int main(int argc, char **argv) {
    assert(argc == 3);
    enum { N = 8192 };
    int32_t keys[N];
    size_t rounds = strtoul(argv[2], NULL, 10);
    for (int32_t i = 0; i < N; ++i) keys[i] = atoi(argv[1]) ? -1 - 127 * i : i;
    uint64_t start = now();
    ClustTable *t = clust_table_new(NULL);
    assert(t);
    for (size_t j = 0; j < rounds; ++j) {
        for (size_t i = 0; i < N; ++i) assert(!clust_table_put(t, keys[i], &keys[i]));
        for (size_t i = 0; i < N; ++i) {
            size_t k = (i * 197 + j) % N;
            assert(clust_table_get(t, keys[k]) == &keys[k]);
        }
        for (size_t i = 0; i < N; ++i) assert(clust_table_remove(t, keys[i]) == &keys[i]);
    }
    clust_table_drop(t);
    printf("%llu 0 0\n", (unsigned long long)(now() - start));
}
