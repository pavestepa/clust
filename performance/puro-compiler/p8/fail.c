// Exercise speculative reservation failure and check every physical lifetime.
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>

static size_t live, calls, rejected;

void *p8_realloc(void *ptr, size_t n) {
    ++calls;
    const char *limit = getenv("P8_FAIL_BYTES");
    if (limit && n == strtoull(limit, NULL, 10) && !rejected) {
        ++rejected;
        return NULL;
    }
    if (!ptr) ++live;
    void *result = realloc(ptr, n);
    assert(result);
    return result;
}

void p8_free(void *ptr) {
    if (ptr) {
        assert(live != 0);
        --live;
        free(ptr);
    }
}

__attribute__((destructor)) static void report(void) {
    assert(!live);
    fprintf(stderr, "P8 lifetime %zu %zu %zu\n", calls, rejected, live);
}
