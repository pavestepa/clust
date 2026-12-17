use crate.ir_format.{fmt3};
// Backward demand over verified MIR, with one result slot per function.
// Edges point from a consumer to its producer. A zero projection passes
// demand through, while a nonzero projection only needs a live consumer.
use core.string.String;
use crate.flow.{Block,Builder};
use crate.hir.Node;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.ir_text.{number,id};
use crate.diagnostic.append_number;

class Edge {
    pub to: usize;
    pub next: usize;
    pub kind: u8;
    pub mask: u64;
    new(to: usize, next: usize, kind: u8, mask: u64) {
        self.to = to;
        self.next = next;
        self.kind = kind;
        self.mask = mask;
    }
}

pub fn eligible(key: String, types: Registry): bool {
    let shape = types.shape(key);
    if shape>=types.products.len() { return false; }
    let product = types.products[shape];
    let n = product.fields.len();
    if product.array || n<2 || n>64 { return false; }
    let first = product.fields[0].name;
    if crate.ir_types.width(first)==0 && !first.equals(String.new("f32")) && !first.equals(String.new("f64")) { return false; }
    var i: usize = 1;
    while i<n {
        if !product.fields[i].name.equals(first) { return false; }
        i += 1;
    }
    return true;
}

fn binary(name: String): u8 {
    if name.equals(String.new("+")) || name.equals(String.new("-")) || name.equals(String.new("*")) { return 1; }
    if name.equals(String.new("&")) || name.equals(String.new("|")) || name.equals(String.new("^")) ||
       name.equals(String.new("<")) || name.equals(String.new(">")) || name.equals(String.new(">=")) ||
       name.equals(String.new("<=")) || name.equals(String.new("==")) || name.equals(String.new("!=")) { return 2; }
    return 0;
}

fn reason(code: u8): str {
    if code==1 { return "Control"; }
    if code==2 { return "Bounds"; }
    if code==3 { return "Cleanup"; }
    if code==4 { return "Call"; }
    if code==5 { return "Write"; }
    if code==6 { return "MayFault"; }
    return "Opaque";
}

pub class Demand {
    pub base: Array<usize>;
    pub first: Array<usize>;
    pub kind: Array<u8>;
    pub mask: Array<u64>;
    pub reasons: Array<u8>;
    pub calls: Array<usize>;
    pub closed: Array<bool>;
    heads: Array<usize>;
    edges: Array<Edge>;
    queue: Array<usize>;

    pub new() {
        let base: Array<usize> = [];
        let first: Array<usize> = [];
        let kind: Array<u8> = [];
        let mask: Array<u64> = [];
        let reasons: Array<u8> = [];
        let calls: Array<usize> = [];
        let closed: Array<bool> = [];
        let heads: Array<usize> = [];
        let edges: Array<Edge> = [];
        let queue: Array<usize> = [];
        self.base = base;
        self.first = first;
        self.kind = kind;
        self.mask = mask;
        self.reasons = reasons;
        self.calls = calls;
        self.closed = closed;
        self.heads = heads;
        self.edges = edges;
        self.queue = queue;
    }

    fn require(var self, slot: usize, kind: u8, mask: u64) {
        let old = self.kind[slot]+0;
        if old==3 || (old==kind && (kind!=1 || (mask | self.mask[slot])==self.mask[slot])) { return; }
        let joined = if old==0 || old==kind {kind} else {3};
        let bits = self.mask[slot] | mask;
        self.kind[slot] = joined;
        self.mask[slot] = bits;
        self.queue.push(slot);
    }

    fn edge(var self, out: usize, to: usize, kind: u8, mask: u64) {
        let previous = self.heads[out]+0;
        self.edges.push(Edge.new(to,previous,kind,mask));
        self.heads[out] = self.edges.len();
    }

    fn use_value(var self, base: usize, arg: Node, skip: usize, consumer: usize) {
        if arg.kind!=1 && arg.kind!=2 { return; }
        var j: usize = 0;
        while j<=arg.children.len() {
            if j!=0 && arg.children[j-1].kind!=4 { j += 1; continue; }
            let slot = if j==0 {arg.slot} else {arg.children[j-1].slot};
            if slot!=skip {
                if consumer==0 { self.require(base+slot,3,0); }
                else { self.edge(consumer-1,base+slot,3,0); }
            }
            j += 1;
        }
    }

    fn inputs(var self, base: usize, block: Block, skip: usize, consumer: usize) {
        if block.kind!=7 || block.target.children.len()!=0 { self.use_value(base,block.target,skip,consumer); }
        var i: usize = 0;
        while i<block.args.len() {
            self.use_value(base,block.args[i],skip,consumer);
            i += 1;
        }
    }

    fn visit(var self, base: usize, block: Block, checked: bool, n: usize): u8 {
        if block.kind==5 { return 3; }
        if block.kind<6 { return 1; }
        let target = block.target;
        let out = base+target.slot;
        if block.kind==6 {
            var j: usize = 0;
            while j<target.children.len() {
                if target.children[j].kind==4 { self.require(base+target.children[j].slot,3,0); }
                j += 1;
            }
            return 2;
        }
        let op = block.op;
        if target.children.len()>0 {
            self.inputs(base,block,target.slot,0);
            if target.children.len()!=1 || target.children[0].kind!=4 || op!=1 || block.args[0].kind!=1 || block.args[0].slot==target.slot {
                self.require(out,3,0);
            }
            return 5;
        }
        if op==1 {
            if block.args[0].kind==1 { self.edge(out,base+block.args[0].slot,0,0); }
            return 0;
        }
        if op==2 || op==3 {
            let p = block.args[0];
            let to = base+p.slot;
            if p.children.len()==0 { self.edge(out,to,0,0); }
            else if p.children.len()==1 && p.children[0].kind==2 && p.children[0].slot<64 {
                let one: u64 = 1;
                self.edge(out,to,1,one << (p.children[0].slot as u64));
            } else if p.children.len()==1 && p.children[0].kind==4 {
                self.require(base+p.children[0].slot,3,0);
                self.edge(out,to,2,0);
            } else { self.edge(out,to,3,0); }
            var j: usize = 0;
            while j<p.children.len() {
                if p.children[j].kind==4 || p.children[j].kind==5 { return 2; }
                j += 1;
            }
            return 0;
        }
        let math = if op==6 {binary(block.name)} else {0};
        if math==1 && checked { return 6; }
        if math!=0 || op==9 { self.inputs(base,block,n,out+1); return 0; }
        if op==8 || op==19 || op==20 { return 4; }
        return 7;
    }

    fn connect(var self, base: usize, b: Block, target: Builder, foreign: bool): bool {
        let callee = self.base[b.slot]+0;
        if self.closed[b.slot] {
            self.edge(base+b.target.slot,callee+target.locals.len(),0,0);
        }
        if foreign || b.target.children.len()!=0 || b.args.len()!=target.parameters.len() { return false; }
        var i: usize = 0;
        while i<b.args.len() {
            if b.args[i].kind==2 { return false; }
            i += 1;
        }
        i = 0;
        while i<b.args.len() {
            if b.args[i].kind==1 { self.edge(callee+target.parameters[i],base+b.args[i].slot,0,0); }
            i += 1;
        }
        return true;
    }

    pub fn analyze(var self, graphs: Array<Builder>, entry: usize, checked: bool, effects: Array<bool>,
                   indirect: Array<bool>, foreign: Array<bool>, views: Array<bool>, types: Registry, items: Array<ModuleDecl>) {
        var i: usize = 0;
        while i<graphs.len() {
            let f = graphs[i];
            self.calls.push(0);
            self.base.push(self.kind.len());
            self.closed.push(i!=entry && !indirect[i] && !effects[i] && !views[i] && !foreign[i] && eligible(f.result,types));
            var j: usize = 0;
            while j<=f.locals.len() {
                self.heads.push(0);
                self.kind.push(0);
                self.mask.push(0);
                j += 1;
            }
            i += 1;
        }
        i = 0;
        while i<graphs.len() {
            let f = graphs[i];
            let base = self.base[i]+0;
            let n = f.locals.len();
            self.first.push(self.reasons.len());
            var j: usize = 0;
            while j<n {
                let local = f.locals[j];
                if (local.flags & 3)!=0 || (crate.reachability.properties(local.ty,types,items) & 4)!=0 { self.require(base+j,3,0); }
                j += 1;
            }
            var pc: usize = 0;
            while pc<f.blocks.len() {
                let b = f.blocks[pc];
                pc += 1;
                let code = self.visit(base,b,checked,n);
                self.reasons.push(code);
                if code==0 { continue; }
                if b.kind==2 && b.target.kind==1 && self.closed[i] {
                    self.edge(base+n,base+b.target.slot,0,0);
                    continue;
                }
                if b.kind==7 && b.op==8 && !views[b.slot] {
                    let calls = self.calls[b.slot]+1;
                    self.calls[b.slot] = calls;
                    if self.connect(base,b,graphs[b.slot],foreign[b.slot]) { continue; }
                }
                if code!=2 && code!=5 { self.inputs(base,b,n,0); }
            }
            i += 1;
        }
        i = 0;
        while i<self.queue.len() {
            let slot = self.queue[i]+0;
            var cursor = self.heads[slot]+0;
            while cursor!=0 {
                let next = cursor-1;
                let to = self.edges[next].to+0;
                let k = self.edges[next].kind+0;
                let bits = self.edges[next].mask+0;
                cursor = self.edges[next].next;
                if k==0 {
                    let kind = self.kind[slot]+0;
                    let mask = self.mask[slot]+0;
                    self.require(to,kind,mask);
                } else { self.require(to,k,bits); }
            }
            i += 1;
        }
    }

    pub fn explain(self, var out: String, index: usize, function: Node, f: Builder) {
        out.append_string(fmt3("PURO ~ at ~..~\n",function.name,number(function.span.start),number(function.span.end)));
        var i: usize = 0;
        while i<f.locals.len() {
            let key = self.base[index]+i;
            out.append_string(id("  local ",i));
            out.append(" ");
            out.append_string(f.locals[i].name);
            let d = self.kind[key];
            if d==0 { out.append(": Unused\n"); }
            if d==1 {
                out.append(": Fields(");
                append_number(out,self.mask[key] as usize);
                out.append(")\n");
            }
            if d==2 { out.append(": Indexed\n"); }
            if d==3 { out.append(": Full\n"); }
            i += 1;
        }
        i = 0;
        while i<f.blocks.len() {
            let code = self.reasons[self.first[index]+i];
            if code!=0 {
                let b = f.blocks[i];
                out.append_string(id("  block ",i));
                out.append(": ");
                out.append(reason(code));
                out.append(" [");
                if b.kind>=3 { append_number(out,b.next); }
                if b.kind==4 || b.kind>=6 { out.append(", "); append_number(out,b.other); }
                out.append("]\n");
            }
            i += 1;
        }
    }
}
