// Read the actual view vector on both paths into plan. Keep function order.
#include "../p10/layout.h"

void p10_scan(const Vec *, const Vec *, int);

void p11_scan(const Vec *checked, const Vec *plans, const Vec *views, int rebuilt) {
    assert(checked->n == plans->n && checked->n == views->n);
    const Graph *a = checked->p, *b = plans->p;
    const Byte *flags = views->p;
    U counts[3] = {0};
    for (U i = 0; i < checked->n; ++i) {
        assert(a[i].result_access == 0 && b[i].result_access <= 2);
        assert((flags[i] & 1) == (b[i].result_access != 0));
        ++counts[b[i].result_access];
    }
    assert(rebuilt == (counts[1] + counts[2] != 0));
    fprintf(stderr, "A %zu %zu %zu\n", counts[0], counts[1], counts[2]);
    p10_scan(checked, plans, rebuilt);
    if (rebuilt) {
        for (U i = 0; i < plans->n; ++i)
            fprintf(stderr, "R %zu %u\n", i, (unsigned)b[i].result_access);
    }
}
