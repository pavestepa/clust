// Read-only observer of the graph inputs at the emission boundary.
#include "layout.h"

enum Kind { GRAPH, BLOCK, LOCAL, ARG, CHILD, END, PARENT, CONSTRUCTION, OWNER, FIELD, PARAMETER,
            SCOPE, LOOP, KINDS };
static const char *names[KINDS]={"graphs","blocks","locals","args","children","ends","parents",
    "construction","owners","fields","parameters","scopes","loops"};
typedef struct {
    U vectors, length, capacity, used, reserved, small[5], large;
} Volume;
static Volume counts[2][KINDS];
static U vector(int side, enum Kind kind, Vec v, U width) {
    assert(v.n<=v.cap && (!v.cap || v.p));
    Volume *c=&counts[side][kind];
    c->vectors++;
    c->length+=v.n;
    c->capacity+=v.cap;
    c->used+=v.n*width;
    c->reserved+=v.cap*width;
    if (v.n<=4) c->small[v.n]++;
    else c->large++;
    return v.cap*width;
}
static U tree(int side, const Node *n) {
    U total=vector(side,CHILD,n->children,sizeof(Node));
    const Node *child=n->children.p;
    for (U i=0;i<n->children.n;i++) total+=tree(side,&child[i]);
    return total;
}
static U blocks(int side, Vec v) {
    U total=vector(side,BLOCK,v,sizeof(Block));
    const Block *p=v.p;
    for (U i=0;i<v.n;i++) {
        const Block *b=&p[i];
        total+=vector(side,END,b->ends,sizeof(U))+tree(side,&b->target);
        total+=vector(side,ARG,b->args,sizeof(Node));
        const Node *arg=b->args.p;
        for (U j=0;j<b->args.n;j++) total+=tree(side,&arg[j]);
    }
    return total;
}
static U locals(int side, Vec v) {
    U total=vector(side,LOCAL,v,sizeof(Node));
    const Node *p=v.p;
    for (U i=0;i<v.n;i++) total+=tree(side,&p[i]);
    return total;
}
static void volume(int side, const Graph *g, U *block_bytes, U *local_bytes) {
    *block_bytes=blocks(side,g->blocks);
    *local_bytes=locals(side,g->locals);
    vector(side,PARENT,g->parents,8);
    vector(side,CONSTRUCTION,g->construction,1);
    vector(side,OWNER,g->owners,8);
    vector(side,FIELD,g->fields,8);
    vector(side,PARAMETER,g->parameters,8);
    // Construction work stacks must be empty after lowering.
    assert(!g->scopes.n && !g->loops.n);
    vector(side,SCOPE,g->scopes,32);
    vector(side,LOOP,g->loops,32);
}

typedef struct { const char *name; U compared, different; } Field;
static Field fields[96];
static U field_count;
static int check(const char *name, int equal) {
    U i=0;
    while (i<field_count && fields[i].name!=name && strcmp(fields[i].name,name)) i++;
    if (i==field_count) {
        assert(field_count<sizeof(fields)/sizeof(fields[0]));
        fields[field_count++].name=name;
    }
    fields[i].compared++;
    fields[i].different+=!equal;
    return equal;
}
static int same_text(Text a, Text b) {
    U n=a.tag & (UINT64_MAX>>1);
    return n==(b.tag & (UINT64_MAX>>1)) && (!n || !memcmp(a.p,b.p,n));
}
static int same_span(Span a, Span b) {
    return a.file==b.file && a.start==b.start && a.end==b.end;
}
static int same_data(Vec a, Vec b, U width) {
    return a.n==b.n && a.cap==b.cap && (!a.n || !memcmp(a.p,b.p,a.n*width));
}
static U common(Vec a, Vec b) { return a.n<b.n ? a.n : b.n; }
#define SCALAR(prefix,x) check(prefix "." #x,a->x==b->x)
#define DATA(prefix,x,w) check(prefix "." #x,same_data(a->x,b->x,w))
static int node(const Node *a, const Node *b);
static int nodes(Vec a, Vec b) {
    int equal=a.n==b.n && a.cap==b.cap;
    const Node *x=a.p,*y=b.p;
    for (U i=0;i<common(a,b);i++) equal&=node(&x[i],&y[i]);
    return equal;
}
static int node(const Node *a, const Node *b) {
    int equal=SCALAR("node",kind);
    equal&=SCALAR("node",flags);
    equal&=check("node.span",same_span(a->span,b->span));
    equal&=SCALAR("node",slot);
    equal&=SCALAR("node",layout);
    equal&=SCALAR("node",declaration);
    equal&=SCALAR("node",parameter);
    equal&=SCALAR("node",bits);
    equal&=check("node.name",same_text(a->name,b->name));
    equal&=check("node.ty",same_text(a->ty,b->ty));
    equal&=check("node.children",nodes(a->children,b->children));
    equal&=SCALAR("node",mask);
    return check("node.all",equal);
}
static int block(const Block *a, const Block *b) {
    int equal=SCALAR("block",kind);
    equal&=check("block.span",same_span(a->span,b->span));
    equal&=SCALAR("block",next);
    equal&=SCALAR("block",other);
    equal&=DATA("block",ends,8);
    equal&=check("block.target",node(&a->target,&b->target));
    equal&=check("block.args",nodes(a->args,b->args));
    equal&=SCALAR("block",op);
    equal&=SCALAR("block",slot);
    equal&=check("block.name",same_text(a->name,b->name));
    equal&=SCALAR("block",mask);
    return check("block.all",equal);
}
static void graph(U id, const Graph *a, const Graph *b, U bv, U lv) {
    int equal=SCALAR("graph",entry);
    equal&=SCALAR("graph",result_access);
    equal&=check("graph.result",same_text(a->result,b->result));
    equal&=SCALAR("graph",layout);
    equal&=DATA("graph",parents,8);
    equal&=DATA("graph",construction,1);
    equal&=DATA("graph",owners,8);
    equal&=DATA("graph",fields,8);
    equal&=DATA("graph",parameters,8);
    equal&=SCALAR("graph",current);
    equal&=SCALAR("graph",first);
    equal&=SCALAR("graph",scope);
    equal&=DATA("graph",scopes,32);
    equal&=DATA("graph",loops,32);
    equal&=SCALAR("graph",mask);
    Vec x=a->blocks,y=b->blocks;
    U edits=0;
    for (U i=0;i<common(x,y);i++) edits+=!block(&((Block*)x.p)[i],&((Block*)y.p)[i]);
    int eb=check("graph.blocks",!edits && x.n==y.n && x.cap==y.cap);
    int el=check("graph.locals",nodes(a->locals,b->locals));
    equal=check("graph.all",equal && eb && el);
    fprintf(stderr,"G %zu %d %d %d %zu %zu %zu %zu %zu %zu %zu\n",id,equal,eb,el,
            x.n,y.n,edits,a->locals.n,b->locals.n,bv,lv);
}

void p10_scan(const Vec *verified, const Vec *input, int physical) {
    assert(verified->n==input->n && verified->n && (!!physical==(verified->p!=input->p)));
    memset(counts,0,sizeof(counts));
    memset(fields,0,sizeof(fields));
    field_count=0;
    fprintf(stderr,"P %d %zu\n",physical,verified->n);
    vector(0,GRAPH,*verified,sizeof(Graph));
    if (physical) vector(1,GRAPH,*input,sizeof(Graph));
    const Graph *a=verified->p,*b=input->p;
    for (U i=0;i<verified->n;i++) {
        U bv,lv;
        volume(0,&a[i],&bv,&lv);
        if (physical) {
            volume(1,&b[i],&bv,&lv);
            graph(i,&a[i],&b[i],bv,lv);
        }
    }
    for (U i=0;i<field_count;i++)
        fprintf(stderr,"F %s %zu %zu\n",fields[i].name,fields[i].compared,fields[i].different);
    for (int side=0;side<=physical;side++) for (int k=0;k<KINDS;k++) {
        Volume c=counts[side][k];
        fprintf(stderr,"V %d %s %zu %zu %zu %zu %zu %zu %zu %zu %zu %zu %zu\n",
                side,names[k],c.vectors,c.length,c.capacity,c.used,c.reserved,
                c.small[0],c.small[1],c.small[2],c.small[3],c.small[4],c.large);
    }
}
