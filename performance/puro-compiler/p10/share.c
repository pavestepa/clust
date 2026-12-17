// An exact value guard for the frozen aggregate layout. No hashing, writes,
// pointer interning or allocation. The caller retains the original owner.
#include "layout.h"

#ifdef P10_AUDIT
static U examined, matched;
__attribute__((destructor)) static void report(void) {
    fprintf(stderr,"P10 %zu %zu\n",examined,matched);
}
#endif

static int text(Text a, Text b) {
    U n=a.tag & (UINT64_MAX>>1);
    return n==(b.tag & (UINT64_MAX>>1)) && (!n || !memcmp(a.p,b.p,n));
}
static int span(Span a, Span b) {
    return a.file==b.file && a.start==b.start && a.end==b.end;
}
static int shape(Vec a, Vec b) {
    return a.n==b.n && a.cap==b.cap && a.n<=a.cap &&
           (!a.cap || (a.p && b.p && a.p!=b.p));
}
static int data(Vec a, Vec b, U width) {
    return shape(a,b) && (!a.n || !memcmp(a.p,b.p,a.n*width));
}
static int nodes(Vec a, Vec b, unsigned depth);
static int node(const Node *a, const Node *b, unsigned depth) {
    return a->kind==b->kind && a->flags==b->flags && span(a->span,b->span) &&
        a->slot==b->slot && a->layout==b->layout && a->declaration==b->declaration &&
        a->parameter==b->parameter && a->bits==b->bits && a->mask==b->mask &&
        text(a->name,b->name) && text(a->ty,b->ty) && nodes(a->children,b->children,depth);
}
static int nodes(Vec a, Vec b, unsigned depth) {
    if (!shape(a,b) || (a.n && !depth)) return 0;
    const Node *left=a.p,*right=b.p;
    for (U i=0;i<a.n;i++)
        if (!node(left+i,right+i,depth-1)) return 0;
    return 1;
}
static int block(const Block *a, const Block *b) {
    return a->kind==b->kind && span(a->span,b->span) && a->next==b->next &&
        a->other==b->other && a->op==b->op && a->slot==b->slot && a->mask==b->mask &&
        data(a->ends,b->ends,sizeof(U)) && node(&a->target,&b->target,64) &&
        nodes(a->args,b->args,64) && text(a->name,b->name);
}
static int same(const Graph *a, const Graph *b) {
    if (a->mask!=51188 || b->mask!=a->mask || a->entry!=b->entry ||
        a->result_access!=b->result_access || !text(a->result,b->result) ||
        a->layout!=b->layout || a->scope!=b->scope || a->first!=b->first ||
        a->current!=b->current || a->scopes.n || a->loops.n ||
        !shape(a->scopes,b->scopes) || !shape(a->loops,b->loops) ||
        !shape(a->blocks,b->blocks) || !a->blocks.n ||
        !data(a->parents,b->parents,8) || !data(a->construction,b->construction,1) ||
        !data(a->owners,b->owners,8) || !data(a->fields,b->fields,8) ||
        !data(a->parameters,b->parameters,8) || !nodes(a->locals,b->locals,64)) return 0;
    const Block *left=a->blocks.p,*right=b->blocks.p;
    for (U i=0;i<a->blocks.n;i++)
        if (!block(left+i,right+i)) return 0;
    return 1;
}

// The destination's last push has succeeded. Both descriptors and all
// elements still have their original ownership until this guard returns.
const Graph *p10_equal(const Vec *source, const Vec *dest) {
    if (!dest->n || dest->n>source->n || source->p==dest->p) return NULL;
    U i=dest->n-1;
    const Graph *a=(const Graph *)source->p+i;
    const Graph *b=(const Graph *)dest->p+i;
    int equal=same(a,b);
#ifdef P10_AUDIT
    ++examined;
    matched+=equal;
#endif
    return equal ? a : NULL;
}
