// Link the exact F2 service object, with no instrumentation or LTO. Both
// entries compute the same checksum. This deliberately excludes socket I/O.
#include <assert.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct {
    const uint8_t *input;
    size_t len;
    uint8_t *first;
    size_t first_capacity;
    uint8_t *second;
    size_t second_capacity;
    size_t used[2];
} Frame;

typedef struct {
    const uint8_t *data;
    size_t n;
} Source;

extern uint64_t copied_record(int64_t, size_t);
extern uint64_t direct(int64_t, size_t, Frame *) __asm__("_copied_record.clust.f2");

int32_t read_input(int64_t ctx, uint8_t *p, size_t n) {
    const Source *src = (const Source *)(intptr_t)ctx;
    assert(src->n == n);
    if (n) memcpy(p, src->data, n);
    return 0;
}
int32_t write_output(int64_t ctx, const uint8_t *p, size_t n) {
    (void)ctx;
    (void)p;
    (void)n;
    abort();
}
int32_t set_request(int64_t ctx, int32_t id, int32_t size) {
    (void)ctx;
    (void)id;
    (void)size;
    abort();
}

static uint64_t now(void) {
    struct timespec t;
    assert(!clock_gettime(CLOCK_MONOTONIC, &t));
    return (uint64_t)t.tv_sec * 1000000000 + (uint64_t)t.tv_nsec;
}

static void batch(const uint8_t *data, size_t n, unsigned round, unsigned position) {
    const unsigned count = 65536;
    const unsigned fast = ((round / 2) ^ round ^ position) & 1;
    uint64_t sum = 0, expected = 0;
    for (size_t j = 0; j < n; ++j) expected += (j + 1) * data[j];
    uint64_t start = now();
    if (fast) {
        for (unsigned i = 0; i < count; ++i) {
            Source scratch = {0};
            Frame frame = {data, n, NULL, 0, NULL, 0, {0, 0}};
            sum += direct((intptr_t)&scratch, n, &frame);
            assert(!frame.used[0] && !frame.used[1]);
        }
    } else {
        for (unsigned i = 0; i < count; ++i) {
            Source source = {data, n};
            sum += copied_record((intptr_t)&source, n);
        }
    }
    uint64_t ns = now() - start;
    assert(sum == expected * count);
    if (round) printf("%zu,%u,%u,%s,%u,%" PRIu64 "\n", n, round, position,
                      fast ? "direct" : "ordinary", count, ns);
}

int main(void) {
    uint8_t data[512];
    const size_t sizes[] = {0, 7, 16, 29, 63, 128, 511};
    for (size_t i = 0; i < sizeof(data); ++i) data[i] = (i * 13 + 1) % 251;
    puts("bytes,round,position,mode,calls,ns");
    for (unsigned r = 0; r <= 28; ++r)
        for (unsigned i = 0; i < 7; ++i)
            for (unsigned j = 0; j < 2; ++j)
                batch(data+1, sizes[(i+r)%7], r, j);
    return 0;
}
