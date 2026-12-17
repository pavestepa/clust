// Called only in the verified, mixed-view planning loop of the reviewed modules.
// The caller copies the returned descriptor and clears its field ownership mask.
#include "../p10/layout.h"

_Static_assert(offsetof(Graph, result_access) == 8 && offsetof(Graph, mask) == 280,
               "builder access and ownership offsets");

static int valid(const Vec *v) {
    return v && v->n <= v->cap && (!v->cap || v->p);
}

static const Graph *eligible(const Vec *graphs, const Vec *functions,
                             const Vec *views, const Vec *plans, U i, U stamp) {
    if (stamp || !valid(graphs) || !valid(functions) || !valid(views) || !valid(plans) ||
        graphs->n != functions->n || graphs->n != views->n || i >= graphs->n ||
        plans->n != i || graphs->p == plans->p || ((const Byte *)views->p)[i] != 0)
        return NULL;
    const Graph *g = (const Graph *)graphs->p + i;
    if (g->result_access || g->mask != 51188 || !valid(&g->blocks) ||
        g->entry >= g->blocks.n || g->scopes.n || g->loops.n)
        return NULL;
    return g;
}

const Graph *p11_reuse(const Vec *graphs, const Vec *functions, const Vec *views,
                       const Vec *plans, U i, U stamp) {
    const Graph *g = eligible(graphs, functions, views, plans, i, stamp);
#ifdef P11_FORCE
    extern int p11_decline(void);
    if (g && p11_decline()) g = NULL;
#endif
#ifdef P11_AUDIT
    if (!i) fputs("P11 ", stderr);
    fputc(g ? '1' : '0', stderr);
    if (i + 1 == graphs->n) fputc('\n', stderr);
#endif
    return g;
}
