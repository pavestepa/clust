use crate.ir_format.{fmt3,fmt5};
// Each demand has one scalar recurrence. Checked sums retain the first
// overflowing pair until the original query is actually reached.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.puro_scan.Fold;
use crate.puro_graph.Site;
use crate.hir.{Node,integer};
use crate.ir_text.{number,decimal};
use crate.expressions.copy_name;
use crate.provenance.contains;
use crate.puro_ranges.{Trace,maximum};
use crate.source.Span;
use crate.nominals.Registry;

pub fn width(key: String, types: Registry): usize {
    if integer(key)<12 { return crate.ir_types.width(key)/8; }
    let id = types.shape(key);
    if id>=types.products.len() || !crate.ir_text.starts(key,"(") { return 0; }
    let product = types.products[id];
    var total: usize = 0;
    var i: usize = 0;
    while i<product.fields.len() {
        let field = product.fields[i].name;
        if integer(field)>=12 { return 0; }
        total += crate.ir_types.width(field)/8;
        i += 1;
    }
    return total;
}

class State {
    pub op: u8;
    pub seed: u128;
    pub key: String;
    pub field: usize;
    pub delayed: bool;
    pub high: u128;
    new(op: u8, seed: u128, key: String, field: usize) {
        self.op = op;
        self.seed = seed;
        self.key = key;
        self.field = field;
        self.delayed = false;
        self.high = 0;
    }
}

class Query {
    pub pc: usize;
    pub state: usize;
    pub fault: bool;
    pub span: Span;
    new(pc: usize, state: usize, fault: bool, span: Span) {
        self.pc = pc;
        self.state = state;
        self.fault = fault;
        self.span = span;
    }
}

fn local(var f: Builder, root: usize, key: String, span: Span): usize {
    let k = f.locals.len();
    let owner = f.owners[root]+0;
    var v = Node.new(2,span);
    v.name = String.new("<PURO stream>");
    v.ty = copy_name(key);
    v.flags = 4;
    f.locals.push(v);
    f.fields.push(0);
    f.owners.push(owner);
    return k;
}

fn ref_node(k: usize, span: Span): Node {
    var v = Node.new(1,span);
    v.slot = k;
    return v;
}

fn literal(key: String, value: u128, span: Span): Node {
    var v = Node.new(3,span);
    v.ty = copy_name(key);
    v.bits = value;
    return v;
}

fn replace(var f: Builder, pc: usize, v: Node) {
    var args: Array<Node> = [];
    args.push(v);
    f.blocks[pc].args = args;
    f.blocks[pc].op = 1;
    f.blocks[pc].slot = 0;
}

fn use_value(var b: Block, v: Node) {
    b.op = 1;
    var args: Array<Node> = [];
    args.push(v);
    b.args = args;
    b.slot = 0;
}

fn insert(var f: Builder, pc: usize, dest: usize, op: u8, left: usize, value: Node) {
    let span = crate.loader.site(f.blocks[pc].span);
    var b = Block.new(span);
    b.kind = 7;
    b.next = f.blocks[pc].next;
    b.other = f.blocks[pc].other;
    var target = Node.new(2,span);
    target.slot = dest;
    b.target = target;
    if op==0 { use_value(b,value); }
    else if op==1 { b.op = 2; b.args.push(value); }
    else {
        b.op = 6;
        b.args.push(ref_node(left,span));
        b.args.push(value);
        var name = String.new("");
        crate.diagnostic.append_scalar(name,op as u32);
        b.name = name;
    }
    let next = f.blocks.len();
    f.blocks[pc].next = next;
    f.blocks.push(b);
}

fn pending(var f: Builder, pc: usize, acc: usize, slot: usize, input: Node, key: String) {
    let span = crate.loader.site(f.blocks[pc].span);
    let next = f.blocks[pc].next+0;
    let update = f.blocks.len();
    insert(f,pc,acc,43,acc,ref_node(slot,span));
    insert(f,update,slot,0,0,input);
    let room = f.blocks.len();
    insert(f,pc,slot+1,45,acc,ref_node(acc,span));
    var args: Array<Node> = [];
    args.push(literal(key,maximum(key),span));
    args.push(ref_node(acc,span));
    f.blocks[room].args = args;
    insert(f,room,slot+2,60,slot,ref_node(slot+1,span));
    f.blocks[room+1].name = String.new("<=");
    var branch = Block.new(span);
    branch.kind = 4;
    branch.target = ref_node(slot+2,span);
    branch.next = update;
    branch.other = next;
    let id = f.blocks.len();
    f.blocks[room+1].next = id;
    f.blocks.push(branch);
}

pub class Stream {
    loop_fold: crate.puro_scan.LocalFold;
    states: Array<State>;
    pushes: Array<usize>;
    queries: Array<Query>;
    checked: bool;
    trips: u128;
    pub cost: usize;
    pub benefit: usize;
    new(checked: bool) {
        let states: Array<State> = [];
        let pushes: Array<usize> = [];
        let queries: Array<Query> = [];
        self.loop_fold = crate.puro_scan.LocalFold.new();
        self.states = states;
        self.pushes = pushes;
        self.queries = queries;
        self.checked = checked;
        self.trips = 0;
        self.cost = 0;
        self.benefit = 0;
    }

    fn bound(var self, f: Builder) {
        var trace = Trace.new(f);
        var valid = false;
        if self.pushes.len()==1 {
            let cycles = crate.puro_ranges.cycles(f);
            let push = self.pushes[0];
            var i: usize = 0;
            while i<cycles.len() {
                let cycle = cycles[i];
                if contains(cycle.path,push) {
                    valid = cycle.closed(f) && trace.run(f,cycle,push,false);
                    break;
                }
                i += 1;
            }
        }
        self.trips = trace.limit;
        var j: usize = 0;
        while j<self.states.len() {
            if self.states[j].op==43 {
                let part = self.states[j].field+0;
                let index = if part>0 {part-1} else {0};
                let seed = self.states[j].seed+0;
                let room = maximum(self.states[j].key)-seed;
                if valid && index<trace.pushed.len() && trace.pushed[index].form!=0 &&
                   (trace.limit==0 || trace.pushed[index].high<=room/trace.limit) {
                    self.states[j].high = seed+trace.pushed[index].high*trace.limit;
                } else {
                    self.states[j].delayed = true;
                    self.cost += 1+4*self.pushes.len();
                }
            }
            j += 1;
        }
    }

    pub fn propose(var self, f: Builder, graphs: Array<Builder>, sites: Array<Site>, folds: Array<Fold>, bytes: usize, functions: Array<Node>, views: Array<bool>,
                   g: crate.puro_graph.Graph, root: usize, element: String): bool {
        var i: usize = 0;
        var at = g.n+0;
        var length = g.n+0;
        while i<sites.len() {
            if sites[i].kind==5 && at==g.n { at = sites[i].call; }
            if sites[i].kind==3 && length==g.n { length = sites[i].call; }
            i += 1;
        }
        if at<g.n {
            var projection = Fold.new();
            if !self.loop_fold.prove(f,functions,views,g,root,element,length,at,self.checked,projection) { return false; }
            let key = copy_name(f.locals[self.loop_fold.result].ty);
            self.states.push(State.new(self.loop_fold.op,self.loop_fold.initial,key,projection.field));
        }
        i = 0;
        while i<sites.len() {
            let s = sites[i];
            i += 1;
            if s.arg!=0 { return false; }
            if at<g.n && (s.call==at || s.call==length) { continue; }
            let b = f.blocks[s.call];
            if s.kind==1 {
                if b.args.len()!=2 || b.args[1].kind!=1 { return false; }
                self.pushes.push(s.call);
                continue;
            }
            let fold = folds[s.target];
            let count = s.kind==3;
            if !count && fold.op==0 { return false; }
            let op: u8 = if count {0} else {fold.op};
            let key = f.locals[b.target.slot].ty;
            var k: usize = 0;
            while k<self.states.len() {
                let a = self.states[k];
                if a.op==op && a.field==fold.field && a.seed==fold.seed && a.key.equals(key) { break; }
                k += 1;
            }
            if k==self.states.len() {
                if k>=8 { return false; }
                self.states.push(State.new(op,fold.seed,copy_name(key),fold.field));
            }
            let span = if fold.site==0 {crate.loader.site(b.span)} else {crate.loader.site(graphs[fold.source].blocks[fold.site-1].span)};
            self.queries.push(Query.new(s.call,k,fold.site!=0,span));
        }
        let p = self.pushes.len();
        if p==0 || self.states.len()==0 { return false; }
        self.cost = self.states.len()*(1+p);
        if self.loop_fold.op!=0 { self.cost += 1; }
        self.benefit = bytes*(p+self.queries.len())+16;
        // A projected inline loop also eliminates the length and indexed
        // access sites that compete with a packed row representation.
        if self.loop_fold.op!=0 && self.states[0].field!=0 { self.benefit += 2*bytes; }
        var sum = false;
        i = 0;
        while i<self.states.len() {
            if self.states[i].field!=0 { self.cost += p; }
            if self.states[i].op==43 { sum = true; }
            i += 1;
        }
        if sum && self.checked {
            self.bound(f);
            // Inline loops have no helper call at which to replay a fault.
            // Keep the original loop unless every checked prefix is safe.
            if self.loop_fold.op!=0 && self.states[0].delayed { return false; }
        }
        return true;
    }

    pub fn explain(self, var out: String, name: String, root: usize) {
        if !self.checked { return; }
        var i: usize = 0;
        while i<self.states.len() {
            let a = self.states[i];
            i += 1;
            if a.op!=43 { continue; }
            let ty = if a.key.equals(String.new("usize")) {String.new("Usize")} else {crate.ir_text.id("U",crate.ir_types.width(a.key))};
            if a.delayed {
                out.append_string(fmt3("PURO ~ local ~: deferred checked addition, insufficient prefix bound for ~\n",name,number(root),ty));
            } else {
                out.append_string(fmt5("PURO ~ local ~: proven checked prefix <= ~, at most ~ terms of ~\n",name,number(root),decimal(a.high),decimal(self.trips),ty));
            }
        }
    }

    pub fn apply(self, var f: Builder, def: usize, root: usize) {
        let span = crate.loader.site(f.blocks[def].span);
        let first = f.locals.len();
        var fields: Array<usize> = [];
        var slots: Array<usize> = [];
        var i: usize = 0;
        while i<self.states.len() {
            let a = self.states[i];
            let k = local(f,root,a.key,span);
            insert(f,def,k,0,0,literal(a.key,a.seed,span));
            i += 1;
        }
        i = 0;
        while i<self.states.len() {
            let a = self.states[i];
            while fields.len()<=a.field { fields.push(0); }
            if a.field>0 && fields[a.field]==0 { fields[a.field] = local(f,root,a.key,span); }
            i += 1;
        }
        i = 0;
        while i<self.states.len() {
            let a = self.states[i];
            if a.delayed {
                let k = local(f,root,a.key,span);
                slots.push(k);
                local(f,root,a.key,span);
                local(f,root,String.new("bool"),span);
                insert(f,def,k,0,0,literal(a.key,0,span));
            } else { slots.push(0); }
            i += 1;
        }
        i = 0;
        while i<f.blocks.len() {
            if f.blocks[i].kind==5 && contains(f.blocks[i].ends,root) {
                var ends = f.blocks[i].ends.copy();
                var k = first;
                while k<f.locals.len() { ends.push(k); k += 1; }
                f.blocks[i].ends = ends;
            }
            i += 1;
        }
        if self.loop_fold.op!=0 {
            let pc = self.loop_fold.entry;
            var target = Node.new(2,span);
            target.slot = self.loop_fold.result;
            let unwind = f.blocks[def].other+0;
            f.blocks[pc].kind = 7;
            f.blocks[pc].other = unwind;
            f.blocks[pc].target = target;
            replace(f,pc,ref_node(first,span));
        }
        i = 0;
        while i<self.pushes.len() {
            let pc = self.pushes[i];
            let item = f.blocks[pc].args[1].slot+0;
            let position = crate.loader.site(f.blocks[pc].span);
            replace(f,pc,literal(String.new("()"),0,position));
            var j: usize = 0;
            while j<self.states.len() {
                let a = self.states[j];
                let key = if a.field==0 {item} else {fields[a.field]};
                let right = if a.op==0 {literal(a.key,1,position)} else {ref_node(key,position)};
                let op: u8 = if a.op==0 {43} else {a.op};
                if a.delayed { pending(f,pc,first+j,slots[j],right,a.key); }
                else { insert(f,pc,first+j,op,first+j,right); }
                j += 1;
            }
            j = 1;
            while j<fields.len() {
                if fields[j]!=0 {
                    var path = Node.new(2,position);
                    path.slot = item;
                    var field = Node.new(2,position);
                    field.slot = j-1;
                    path.children.push(field);
                    insert(f,pc,fields[j],1,0,path);
                }
                j += 1;
            }
            i += 1;
        }
        i = 0;
        while i<self.queries.len() {
            let q = self.queries[i];
            let pc = q.pc;
            if q.fault { f.blocks[pc].span = crate.loader.site(q.span); }
            if slots[q.state]==0 { replace(f,pc,ref_node(first+q.state,q.span)); }
            else {
                var args: Array<Node> = [];
                args.push(ref_node(first+q.state,q.span));
                args.push(ref_node(slots[q.state],q.span));
                f.blocks[pc].args = args;
                f.blocks[pc].op = 6;
                f.blocks[pc].slot = 0;
                f.blocks[pc].name = String.new("+");
            }
            i += 1;
        }
    }
}
