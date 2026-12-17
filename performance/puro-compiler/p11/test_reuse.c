// Check the guard independently of the emitted compiler and its drop glue.
#include "reuse.c"

typedef struct {
    Graph checked[2], output[2];
    Block block;
    Node functions[2];
    Byte views[2];
    Vec a, f, v, p;
    U i, stamp;
} Fixture;

static void reset(Fixture *x) {
    memset(x, 0, sizeof(*x));
    x->checked[1].mask = 51188;
    x->checked[1].blocks = (Vec){&x->block, 1, 1};
    x->views[0] = 1;
    x->a = (Vec){x->checked, 2, 2};
    x->f = (Vec){x->functions, 2, 2};
    x->v = (Vec){x->views, 2, 2};
    x->p = (Vec){x->output, 1, 2};
    x->i = 1;
}

static const Graph *reuse(Fixture *x) {
    Fixture before;
    memcpy(&before, x, sizeof(*x));
    const Graph *g = p11_reuse(&x->a, &x->f, &x->v, &x->p, x->i, x->stamp);
    assert(!memcmp(&before, x, sizeof(*x)));
    return g;
}

#define REJECT(change) do { reset(&x); change; assert(!reuse(&x)); ++rejected; } while (0)

int main(void) {
    Fixture x;
    reset(&x);
    assert(reuse(&x) == &x.checked[1]);
    x.i = 0;
    x.p = (Vec){0};
    x.checked[0] = x.checked[1];
    x.views[0] = 0;
    assert(reuse(&x) == &x.checked[0]);
    U rejected = 0;
    REJECT(x.views[1] = 1);
    REJECT(x.views[1] = 2);
    REJECT(x.stamp = 1);
    REJECT(x.i = 2);
    REJECT(x.a.n = 1);
    REJECT(x.v.n = 1);
    REJECT(x.f.n = 1);
    REJECT(x.p.n = 0);
    REJECT(x.p.p = x.a.p);
    REJECT(x.a.p = NULL);
    REJECT(x.f.p = NULL);
    REJECT(x.v.p = NULL);
    REJECT(x.p.p = NULL);
    REJECT(x.a.cap = 1);
    REJECT(x.v.cap = 1);
    REJECT(x.f.cap = 1);
    REJECT(x.p.cap = 0);
    REJECT(x.checked[1].mask = 0);
    REJECT(x.checked[1].mask ^= 16);
    REJECT(x.checked[1].result_access = 1);
    REJECT(x.checked[1].result_access = 2);
    REJECT(x.checked[1].blocks.p = NULL);
    REJECT(x.checked[1].blocks.n = 0);
    REJECT(x.checked[1].blocks.n = 2);
    REJECT(x.checked[1].entry = 1);
    REJECT(x.checked[1].scopes.n = 1);
    REJECT(x.checked[1].loops.n = 1);
    printf("Accepted first and later slots, rejected %zu invalid admissions\n", rejected);
}
