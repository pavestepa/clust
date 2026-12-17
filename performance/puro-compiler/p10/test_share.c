// Deliberate value and ownership mismatches must retain the new owner.
#include "share.c"

typedef struct {
    Graph graph;
    Block block;
    Node arg, local, child;
    U end, parent, owner, field, parameter;
    Byte flag, name;
} Fixture;

static Vec one(void *p) { return (Vec){p,1,1}; }
static void make(Fixture *x) {
    memset(x,0,sizeof(*x));
    x->name='a';
    x->graph.mask=51188;
    x->graph.blocks=one(&x->block);
    x->graph.locals=one(&x->local);
    x->graph.parents=one(&x->parent);
    x->graph.owners=one(&x->owner);
    x->graph.fields=one(&x->field);
    x->graph.parameters=one(&x->parameter);
    x->graph.construction=one(&x->flag);
    x->graph.result=(Text){&x->name,1};
    x->block.ends=one(&x->end);
    x->block.args=one(&x->arg);
    x->block.name=x->graph.result;
    x->arg.children=one(&x->child);
    x->local.name=x->graph.result;
    x->local.ty=x->graph.result;
}
static U refused;
#define REJECT(change) do { \
    make(&y); \
    change; \
    assert(!p10_equal(&a,&b)); \
    refused++; \
} while (0)

int main(void) {
    Fixture x,y;
    make(&x);
    make(&y);
    Vec a=one(&x.graph),b=one(&y.graph);
    assert(p10_equal(&a,&b)==&x.graph);
    assert(!p10_equal(&a,&a));
    REJECT(y.graph.entry++);
    REJECT(y.graph.result_access++);
    REJECT(y.graph.result.tag=0);
    REJECT(y.graph.layout++);
    REJECT(y.graph.blocks.n=0);
    REJECT(y.graph.locals.cap++);
    REJECT(y.graph.locals.p=x.graph.locals.p);
    REJECT(y.parent++);
    REJECT(y.flag++);
    REJECT(y.owner++);
    REJECT(y.field++);
    REJECT(y.parameter++);
    REJECT(y.graph.current++);
    REJECT(y.graph.first++);
    REJECT(y.graph.scope++);
    REJECT(y.graph.scopes=one(&y.local));
    REJECT(y.graph.loops=one(&y.local));
    REJECT(y.graph.mask=0);
    REJECT(y.block.kind++);
    REJECT(y.block.span.file++);
    REJECT(y.block.span.start++);
    REJECT(y.block.span.end++);
    REJECT(y.block.next++);
    REJECT(y.block.other++);
    REJECT(y.end++);
    REJECT(y.block.target.kind++);
    REJECT(y.block.args.n=0);
    REJECT(y.block.op++);
    REJECT(y.block.slot++);
    REJECT(y.block.name.tag=0);
    REJECT(y.block.mask++);
    REJECT(y.arg.kind++);
    REJECT(y.arg.flags++);
    REJECT(y.arg.span.end++);
    REJECT(y.arg.slot++);
    REJECT(y.arg.layout++);
    REJECT(y.arg.declaration++);
    REJECT(y.arg.parameter++);
    REJECT(y.arg.bits=(__uint128_t)1<<99);
    REJECT(y.local.name.tag=0);
    REJECT(y.local.ty.tag=0);
    REJECT(y.arg.children.n=0);
    REJECT(y.arg.mask++);
    REJECT(y.child.slot++);
    REJECT(y.name='b');
    make(&y);
    assert(p10_equal(&a,&b)==&x.graph);
    b.n=0;
    assert(!p10_equal(&a,&b));
    b.n=2;
    assert(!p10_equal(&a,&b));
    printf("Accepted distinct equal storage, rejected %zu mismatches\n",refused+3);
    return 0;
}
