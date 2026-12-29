// One unmodified host object exercises both implementations of the v1 ABI.
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

extern void *clust_worker_packet_v1(size_t);
extern const uint8_t *clust_text_join_v1(const uint8_t *, size_t, const uint8_t *, size_t);
extern void clust_text_finish_v1(void);
extern void *clust_shared_new_v1(const uint64_t *, size_t);
extern void clust_shared_load_v1(void *, uint64_t *, size_t);
extern uint8_t clust_shared_commit_v1(void *, const uint64_t *, size_t);
extern void clust_shared_retain_v1(void *);
extern void clust_shared_drop_v1(void *const *);

static void packets(void) {
    for (size_t size = 0; size <= 4096; ++size) {
        uint8_t *p = clust_worker_packet_v1(size);
        if (!p) abort();
        for (size_t i = 0; i < (size ? size : 1); ++i) {
            if (p[i]) abort();
            p[i] = 1;
        }
        free(p);
    }
}

static const uint8_t prefix[] = {'a', 0, 'b'};
static const uint8_t suffix[] = {0xc3, 0xa9};
static const uint8_t joined[] = {'a', 0, 'b', 0xc3, 0xa9};

static const uint8_t *join_text(void) {
    const uint8_t *p = clust_text_join_v1(prefix, sizeof prefix, suffix, sizeof suffix);
    if (!p || memcmp(p, joined, sizeof joined)) abort();
    return p;
}

enum { WORKERS = 4, STEPS = 2000, MAX_LANES = 7 };
typedef struct {
    void *cell;
    size_t count;
    const uint8_t *first;
} Worker;

static void *increment(void *context) {
    Worker *w = context;
    const size_t n = w->count;
    uint64_t values[MAX_LANES * 2];
    for (int step = 0; step < STEPS; ++step) {
        for (;;) {
            clust_shared_load_v1(w->cell, values, n);
            for (size_t i = 0; i < n; ++i) {
                if (values[i] != values[0] + i) abort();
                values[i + n] = values[i] + 1;
            }
            if (clust_shared_commit_v1(w->cell, values, n)) break;
        }
        const uint8_t *p = join_text();
        if (step == 0) w->first = p;
    }
    clust_shared_drop_v1(&w->cell);
    return NULL;
}

static void exercise(size_t n) {
    uint64_t row[MAX_LANES * 2] = {0};
    for (size_t i = 0; i < n; ++i) row[i] = i;
    void *cell = clust_shared_new_v1(row, n);
    if (!cell) abort();
    // A mismatch in the last lane must leave even the first lane untouched.
    ++row[n - 1];
    row[n] = UINT64_MAX;
    if (clust_shared_commit_v1(cell, row, n)) abort();
    clust_shared_load_v1(cell, row, n);
    for (size_t i = 0; i < n; ++i) if (row[i] != i) abort();

    pthread_t threads[WORKERS];
    Worker workers[WORKERS];
    for (int i = 0; i < WORKERS; ++i) {
        clust_shared_retain_v1(cell);
        workers[i] = (Worker){.cell = cell, .count = n};
        if (pthread_create(&threads[i], NULL, increment, &workers[i])) abort();
    }
    for (int i = 0; i < WORKERS; ++i) {
        if (pthread_join(threads[i], NULL)) abort();
        if (memcmp(workers[i].first, joined, sizeof joined)) abort();
    }
    clust_shared_load_v1(cell, row, n);
    for (size_t i = 0; i < n; ++i) if (row[i] != WORKERS * STEPS + i) abort();
    clust_shared_drop_v1(&cell);
}

int main(void) {
    alarm(60);
    packets();
    clust_text_finish_v1();
    if (!clust_text_join_v1(prefix, 0, suffix, 0)) abort();
    const uint8_t *p = join_text();
    const uint8_t *nested = clust_text_join_v1(p, 3, p + 3, 2);
    exercise(1);
    exercise(2);
    exercise(MAX_LANES);
    if (!nested || memcmp(p, joined, sizeof joined) || memcmp(nested, joined, sizeof joined)) abort();
    clust_text_finish_v1();
    clust_text_finish_v1();
    join_text();
    clust_text_finish_v1();
    alarm(0);
    puts("4097 packets, 24000 commits, 24004 joins");
    return 0;
}
