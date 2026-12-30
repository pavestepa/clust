// Redirect the provider's allocation calls only in this diagnostic build.
#include "native.h"
#include <assert.h>
#include <stdlib.h>

static size_t live, calls;
void *probe_calloc(size_t count, size_t width) {
    void *p = calloc(count, width);
    if (p) { ++live; ++calls; }
    return p;
}
void *probe_realloc(void *ptr, size_t bytes) {
    if (!ptr) ++live;
    ++calls;
    return realloc(ptr, bytes);
}
void probe_free(void *ptr) {
    if (ptr) { assert(live); --live; }
    free(ptr);
}
static uint32_t step(void *ptr, bool *fault, void *result, Request *req) {
    size_t *n = ptr;
    assert(!*fault && !result && !req->child);
    if (!*n) return 0;
    --*n;
    return 1;
}
static size_t count(size_t n) {
    calls = 0;
    bool fault = false;
    clust_runtime_root_v1(&n, &fault, NULL, step);
    assert(!fault && !n && !live);
    return calls;
}
int main(void) {
    size_t baseline = count(1);
    assert(baseline && baseline == count(65536));
}
