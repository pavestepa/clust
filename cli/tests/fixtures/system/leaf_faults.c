// The instrumented Clust object alone calls these hooks. The memory
// sanitizer and the C host keep their normal allocation functions.
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

extern void *clust_worker_packet_v1(size_t);
extern const uint8_t *clust_text_join_v1(const uint8_t *, size_t, const uint8_t *, size_t);
extern void clust_text_finish_v1(void);
extern void *clust_shared_new_v1(const uint64_t *, size_t);
extern void clust_shared_retain_v1(void *);
extern void clust_shared_drop_v1(void *const *);

static unsigned calls, allocated, freed;
static int reject;

void *probe_malloc(size_t size) {
    ++calls;
    if (reject) return NULL;
    void *ptr = malloc(size);
    if (!ptr) abort();
    ++allocated;
    return ptr;
}

void *probe_calloc(size_t count, size_t size) {
    if (count != 1 || size != 1) abort();
    ++calls;
    return NULL;
}

void probe_free(void *ptr) {
    if (!ptr || ++freed > allocated) abort();
    free(ptr);
}

int main(void) {
    const uint8_t *a = (const uint8_t *)"abc";
    const uint8_t *p = clust_text_join_v1(a, 2, a + 2, 1);
    if (!p || memcmp(p, a, 3)) return 1;
    reject = 1;
    if (clust_text_join_v1(a, 1, a, 1) || clust_worker_packet_v1(0)) return 2;
    if (calls != 3 || allocated != 1 || freed != 0 || memcmp(p, a, 3)) return 3;
    // Reject invalid sizes before allocating or touching either range.
    if (clust_text_join_v1(a, SIZE_MAX, a, 2) ||
        clust_text_join_v1(a, 3, a, SIZE_MAX) ||
        clust_text_join_v1(a, INT64_MAX, a, 0) || calls != 3) return 4;
    reject = 0;
    clust_text_finish_v1();
    clust_text_finish_v1();
    if (freed != 1) return 5;

    const uint64_t words[] = {42, 43, 44};
    for (size_t n = 1; n <= 3; ++n) {
        void *first = clust_shared_new_v1(words, n);
        clust_shared_retain_v1(first);
        void *last = first;
        clust_shared_drop_v1(&first);
        if (freed != n) return 6;
        clust_shared_drop_v1(&last);
        if (freed != n + 1) return 7;
    }
    return allocated == 4 && freed == allocated ? 0 : 8;
}
