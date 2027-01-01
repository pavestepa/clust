// M15: a successful snapshot and its source have equal bytes until a write
// to either field or a change of row identity. Only specialize the return
// trip through the same vector, index expression and field.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.ir_module.Module;
use crate.nominals.Registry;
use crate.puro_graph.{Graph,direct,method};
use crate.puro_snapshots.{model,path};
use crate.provenance.contains;

fn projection(p: Node, slot: usize): bool {
    return p.kind==2 && p.slot==slot && p.children.len()==2 &&
           p.children[0].kind==1 && p.children[1].kind==2;
}

// The only non-call computations admitted between copies are fresh loans
// and plain scalar reads. In particular no projected stores or raw writes.
fn simple(f: Builder, k: Block): bool {
    if k.target.children.len()!=0 || k.args.len()!=1 { return false; }
    let local = f.locals[k.target.slot];
    if k.op==4 { return (local.flags & 3)!=0; }
    return (k.op==1 || k.op==2) && (local.flags & 3)==0 && crate.ir_types.width(local.ty)!=0;
}

fn sibling(f: Builder, k: Block, dst: usize, key: usize, scalars: Array<usize>): bool {
    return k.args.len()==2 && scalars[k.slot]!=0 && scalars[k.slot]!=key+1 &&
           direct(path(f,k.args[0]),dst) && k.args[1].kind==1 &&
           crate.ir_types.width(f.locals[k.args[1].slot].ty)!=0;
}

pub class Access {
    // Zero rejects the whole function. Publish 1 (load) or 2 (writeback)
    // only after checking every instruction on the success path.
    pub mode: u8;
    pub collection: usize;
    pub key: usize;
    pub offset: usize;
    pub field: usize;
    pub setter: usize;
    new() {
        self.mode = 0;
        self.collection = 0;
        self.key = 0;
        self.offset = 0;
        self.field = 0;
        self.setter = 0;
    }

    // Accept item.key or item.key - literal. Both bounds checks and the
    // original arithmetic remain in the emitted functions.
    fn index(var self, f: Builder, g: Graph, value: Node, item: usize): bool {
        if value.kind!=1 || g.defs[value.slot]>=g.n { return false; }
        var pc = g.defs[value.slot]+0;
        let calc = f.blocks[pc];
        if calc.op==6 {
            if !calc.name.equals(String.new("-")) || calc.args.len()!=2 ||
               calc.args[0].kind!=1 || calc.args[1].kind!=1 { return false; }
            pc = g.defs[calc.args[0].slot];
            let literal = g.defs[calc.args[1].slot];
            if pc>=g.n || literal>=g.n { return false; }
            let c = f.blocks[literal];
            if c.op!=1 || c.args.len()!=1 || c.args[0].kind!=3 ||
               !c.args[0].ty.equals(String.new("usize")) { return false; }
            self.offset = c.args[0].bits as usize;
        }
        let read = f.blocks[pc];
        if read.op!=2 || read.args.len()!=1 || !f.locals[read.target.slot].ty.equals(String.new("usize")) { return false; }
        let p = path(f,read.args[0]);
        if !projection(p,item) { return false; }
        self.key = p.children[1].slot;
        return true;
    }

    pub fn analyze(var self, m: Module, f: Builder, functions: Array<Node>, types: Registry,
                   copies: Array<usize>, scalars: Array<usize>) {
        if !f.result.equals(String.new("()")) { return; }
        let store = f.parameters[0];
        let item = f.parameters[1];
        let mode = f.locals[store].flags & 3;
        let owner = types.find(f.locals[store].ty);
        let access = f.locals[item].flags & 3;
        if !((mode==1 && access==2) || (mode==2 && access==1)) ||
           owner>=types.instances.len() || !types.instances[owner].handle ||
           m.tracked(f.locals[store].ty,0)!=0 || m.drop_for(f.locals[store].ty)!=0 ||
           !model(m,f.locals[item].ty,types) { return; }
        for local in f.locals { if local.layout!=0 { return; } }
        let g = Graph.new(f);
        var row = f.locals.len();
        var copied = false;
        var pc = f.entry+0;
        var fuel = g.n+0;
        while fuel>0 {
            fuel -= 1;
            let k = f.blocks[pc];
            if k.kind==2 {
                if copied { self.mode = mode; }
                return;
            }
            if k.kind==3 || k.kind==5 { pc = k.next; continue; }
            if k.kind!=7 || k.target.children.len()!=0 || g.defs[k.target.slot]!=pc ||
               contains(f.parameters,k.target.slot) { return; }
            if k.op==8 {
                if k.args.len()!=2 { return; }
                let op = method(functions[k.slot].name);
                if (mode==1 && op==5) || (mode==2 && op==6) {
                    let p = path(f,k.args[0]);
                    let dest = f.locals[k.target.slot];
                    if row!=f.locals.len() || !projection(p,store) || (dest.flags & 3)!=mode ||
                       !dest.ty.equals(f.locals[item].ty) || !self.index(f,g,k.args[1],item) { return; }
                    self.collection = p.children[1].slot;
                    if self.collection>=types.instances[owner].fields.len() { return; }
                    let vector = types.field_type(owner,0,self.collection);
                    if !crate.ir_types.vector(vector) || !crate.ir_collections.element_key(vector).equals(dest.ty) { return; }
                    row = k.target.slot;
                } else {
                    if row==f.locals.len() { return; }
                    let dst = if mode==1 {item} else {row};
                    let src = if mode==1 {row} else {item};
                    if copies[k.slot]!=0 {
                        let p = path(f,k.args[1]);
                        if copied || !crate.puro_models.allowed(m,k.slot,1) ||
                           !direct(k.args[0],k.args[0].slot) || !direct(path(f,k.args[0]),dst) ||
                           !f.locals[k.args[0].slot].ty.equals(f.locals[dst].ty) ||
                           !projection(p,src) || copies[k.slot]!=p.children[1].slot+1 { return; }
                        self.setter = pc;
                        self.field = p.children[1].slot;
                        copied = true;
                    } else if !sibling(f,k,dst,self.key,scalars) { return; }
                }
            } else if !simple(f,k) && !(k.op==6 && k.name.equals(String.new("-")) &&
                                        f.locals[k.target.slot].ty.equals(String.new("usize"))) { return; }
            pc = k.next;
        }
    }
}

fn parameter(f: Builder, p: Node): bool {
    return direct(p,p.slot) && contains(f.parameters,p.slot) &&
           (f.locals[p.slot].flags & 3)==2 && f.locals[p.slot].layout==0;
}

fn concrete(f: Builder, store: usize, item: usize, callee: Builder): bool {
    return f.locals[store].ty.equals(callee.locals[callee.parameters[0]].ty) &&
           f.locals[item].ty.equals(callee.locals[callee.parameters[1]].ty);
}

// A join could reach the same update without executing the load. Check
// incoming edges including unwind edges, not just the forward trace.
pub fn writeback(f: Builder, load: Block, graphs: Array<Builder>, accesses: Array<Access>, scalars: Array<usize>): usize {
    let n = f.blocks.len();
    if load.args.len()!=2 || load.target.children.len()!=0 { return n; }
    let store = path(f,load.args[0]);
    let item = path(f,load.args[1]);
    if !parameter(f,store) || !parameter(f,item) || store.slot==item.slot ||
       !concrete(f,store.slot,item.slot,graphs[load.slot]) { return n; }
    let source = accesses[load.slot];
    let g = Graph.new(f);
    var pc = load.next+0;
    var fuel: usize = 48;
    while fuel>0 {
        fuel -= 1;
        if pc==f.entry || g.prev.starts[pc+1]!=g.prev.starts[pc]+1 { return n; }
        let k = f.blocks[pc];
        if k.kind==3 || k.kind==5 { pc = k.next; continue; }
        if k.kind!=7 || k.target.children.len()!=0 { return n; }
        if k.op==8 {
            let dest = accesses[k.slot];
            if dest.mode==2 {
                if k.args.len()!=2 || !concrete(f,store.slot,item.slot,graphs[k.slot]) ||
                   !direct(path(f,k.args[0]),store.slot) ||
                   !direct(path(f,k.args[1]),item.slot) || source.collection!=dest.collection ||
                   source.key!=dest.key || source.offset!=dest.offset || source.field!=dest.field { return n; }
                return pc;
            }
            if !sibling(f,k,item.slot,source.key,scalars) { return n; }
        } else if !simple(f,k) { return n; }
        pc = k.next;
    }
    return n;
}
