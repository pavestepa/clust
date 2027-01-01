// The compiler can identify storage and access directions. The adapter must
// independently attest the semantics of each callback and the buffer leases.
use core.string.String;
use crate.adapters.Symbol;
use crate.flow.Builder;
use crate.hir.Node;
use crate.puro_graph.{Graph,Site};
use crate.ir_text.starts;
use crate.ir_module.Module;
use crate.provenance.contains;

pub class Transfer {
    pub root: usize;
    pub read: usize;
    pub write: usize;
    pub input: usize;
    pub reserve: usize;
    pub zero: usize;
    pub fill: usize;
    pub owners: Array<usize>;
    pub starts_at: Array<usize>;
    pub commits: Array<usize>;
    new(root: usize, n: usize, count: usize) {
        self.root = root;
        self.read = count;
        self.write = count;
        self.input = 0;
        self.reserve = n;
        self.zero = n;
        self.fill = n;
        let owners: Array<usize> = [];
        let starts_at: Array<usize> = [];
        let commits: Array<usize> = [];
        self.owners = owners;
        self.starts_at = starts_at;
        self.commits = commits;
    }
}

fn vector(key: String): bool { return key.equals(String.new("$core_vec<u8>")); }

// Reject other byte imports. Even a matching ABI needs a binding to the
// actual symbol that fills or commits the whole slice.
fn callbacks(var plan: Transfer, graphs: Array<Builder>, imports: Array<usize>): bool {
    var i: usize = 0;
    while i<imports.len() {
        let id = imports[i]+0;
        let f = graphs[id];
        var j: usize = 0;
        while j<f.parameters.len() {
            let p = f.locals[f.parameters[j]];
            if vector(p.ty) {
                if j!=1 || f.parameters.len()!=2 || !f.locals[f.parameters[0]].ty.equals(String.new("i64")) ||
                   !f.result.equals(String.new("i32")) { return false; }
                if (p.flags & 3)==2 && plan.read==graphs.len() { plan.read = id; }
                else if (p.flags & 3)==1 && plan.write==graphs.len() { plan.write = id; }
                else { return false; }
            }
            j += 1;
        }
        i += 1;
    }
    return plan.read<graphs.len();
}

// Vectors in helpers must remain borrowed descriptors. In particular a
// mutable helper must never replace a descriptor, read its capacity, move
// it into an aggregate or expose it to a second foreign operation.
fn closure(plan: Transfer, functions: Array<Node>, graphs: Array<Builder>, imports: Array<usize>): bool {
    var work: Array<usize> = [];
    work.push(plan.root+0);
    var next: usize = 0;
    while next<work.len() {
        let id = work[next]+0;
        next += 1;
        let f = graphs[id];
        if f.result_access!=0 { return false; }
        var k: usize = 0;
        while k<f.locals.len() {
            let local = f.locals[k];
            if vector(local.ty) {
                if id!=plan.root && (local.flags & 3)==0 { return false; }
            } else if crate.hir.integer(local.ty)>=12 && !local.ty.equals(String.new("()")) &&
                      !local.ty.equals(String.new("str")) && !local.ty.equals(String.new("bool")) { return false; }
            k += 1;
        }
        var pc: usize = 0;
        while pc<f.blocks.len() {
            let b = f.blocks[pc];
            pc += 1;
            if b.kind!=7 { continue; }
            if b.target.children.len()!=0 { return false; }
            if id!=plan.root && vector(f.locals[b.target.slot].ty) && b.op!=4 { return false; }
            if b.op!=8 { continue; }
            let target = b.slot+0;
            if contains(imports,target) {
                if id!=plan.root && (target==plan.read || target==plan.write) { return false; }
                continue;
            }
            let name = functions[target].name;
            let method = crate.puro_graph.method(name);
            if method!=0 {
                if method==7 || method==6 { return false; }
                continue;
            }
            if starts(name,"$core_vec.$init$") { continue; }
            if !contains(work,target) {
                if work.len()>=96 { return false; }
                work.push(target);
            }
        }
    }
    return true;
}

// Only the exporting function must be acyclic. A helper may iterate over
// the initialized bytes, including in a recursive serializer.
fn acyclic(f: Builder, g: Graph): bool {
    var incoming: Array<usize> = [];
    var ready: Array<usize> = [];
    var i: usize = 0;
    while i<g.n {
        let n = g.prev.starts[i+1]-g.prev.starts[i];
        incoming.push(n+0);
        if n==0 { ready.push(i+0); }
        i += 1;
    }
    i = 0;
    while i<ready.len() {
        let b = f.blocks[ready[i]];
        i += 1;
        if b.kind>=3 {
            let left = incoming[b.next]-1;
            incoming[b.next] = left+0;
            if left==0 { ready.push(b.next+0); }
        }
        if b.kind==4 || b.kind>=6 {
            let left = incoming[b.other]-1;
            incoming[b.other] = left+0;
            if left==0 { ready.push(b.other+0); }
        }
    }
    return i==g.n;
}

// The opaque context and the exact byte count may only pass through
// unchanged copies. One widening cast from an i32 length is allowed.
fn source(f: Builder, g: Graph, a: Node, param: usize, cast: bool): bool {
    if a.kind!=1 || a.children.len()!=0 { return false; }
    var slot = a.slot+0;
    var depth: usize = 0;
    var converted = false;
    while depth<16 {
        let k = g.defs[slot]+0;
        if (f.locals[slot].flags & 3)!=0 { return false; }
        var j = g.uses.starts[slot]+0;
        while j<g.uses.starts[slot+1] {
            let use_site = f.blocks[g.uses.targets[j]];
            if use_site.kind==7 && (use_site.op==4 || use_site.target.slot==slot) { return false; }
            j += 1;
        }
        if k==g.n { return slot==param; }
        if k>g.n { return false; }
        let b = f.blocks[k];
        if b.args.len()!=1 || b.target.children.len()!=0 || b.args[0].children.len()!=0 { return false; }
        if b.op==7 && cast && !converted && b.args[0].kind==1 &&
           f.locals[slot].ty.equals(String.new("usize")) && f.locals[b.args[0].slot].ty.equals(String.new("i32")) {
            converted = true;
        } else if !((b.op==1 && b.args[0].kind==1) || (b.op==2 && b.args[0].kind==2)) { return false; }
        slot = b.args[0].slot+0;
        depth += 1;
    }
    return false;
}

// All successful paths reaching a use must pass the initialization. Refuse
// cycles through it, even when the first traversal would be valid.
pub fn dominates(f: Builder, g: Graph, at: usize, target: usize): bool {
    var seen: Array<bool> = [];
    while seen.len()<g.n { seen.push(false); }
    var work: Array<usize> = [];
    work.push(target);
    seen[target] = true;
    var next: usize = 0;
    var found = false;
    while next<work.len() {
        let pc = work[next]+0;
        next += 1;
        if pc==f.entry { return false; }
        var j = g.prev.starts[pc]+0;
        while j<g.prev.starts[pc+1] {
            let p = g.prev.targets[j]+0;
            if p==at { found = true; }
            else if !seen[p] { seen[p] = true; work.push(p+0); }
            j += 1;
        }
    }
    return found;
}

// A fresh input must have a linear reserve / zero / fill prefix. No loan
// other than an immutable, nonescaping read is permitted after the fill.
fn incoming(var plan: Transfer, f: Builder, g: Graph, graphs: Array<Builder>, functions: Array<Node>,
            owner: usize, sites: Array<Site>): bool {
    if plan.fill!=g.n || sites.len()<2 { return false; }
    let count = f.parameters[f.parameters.len()-1];
    let begin = if sites[0].kind==2 {1 as usize} else {0 as usize};
    if begin+1>=sites.len() { return false; }
    if begin==1 {
        let r = f.blocks[sites[0].call];
        if r.args.len()!=2 || !source(f,g,r.args[1],count,true) { return false; }
        plan.reserve = sites[0].call+0;
    }
    let zero = sites[begin];
    let fill = sites[begin+1];
    if fill.target!=plan.read || fill.arg!=1 || zero.arg!=0 ||
       !functions[zero.target].name.equals(String.new("$core_bytes_append_zeros")) { return false; }
    let call = f.blocks[zero.call];
    if call.args.len()!=2 || !source(f,g,call.args[1],count,true) { return false; }
    let producer = f.blocks[fill.call];
    if !source(f,g,producer.args[0],f.parameters[0],false) { return false; }
    var pc = f.entry+0;
    var budget = g.n+0;
    var step: usize = if begin==1 {0} else {1};
    while pc!=fill.call {
        if budget==0 { return false; }
        budget -= 1;
        let b = f.blocks[pc];
        if b.kind!=7 && b.kind!=5 && b.kind!=3 { return false; }
        if step==0 && pc==plan.reserve { step = 1; }
        else if step==1 && pc==zero.call { step = 2; }
        else if b.kind==7 && b.op==8 && !starts(functions[b.slot].name,"$core_vec.$init$") { return false; }
        pc = b.next+0;
    }
    if step!=2 { return false; }
    var i = begin+2;
    while i<sites.len() {
        let s = sites[i];
        let target = graphs[s.target];
        if s.target==plan.write || s.target==plan.read ||
           (target.locals[target.parameters[s.arg]].flags & 3)!=1 ||
           !dominates(f,g,fill.call,s.loan) { return false; }
        i += 1;
    }
    plan.input = owner;
    plan.zero = zero.call+0;
    plan.fill = fill.call+0;
    return true;
}

// The sink must be the final observation of a distinct, fresh vector.
// Writes are constrained to the initialized prefix by the bounded ABI.
fn outgoing(var plan: Transfer, f: Builder, g: Graph, owner: usize, sites: Array<Site>): bool {
    if sites.len()<2 || sites[0].kind!=2 || plan.commits.len()>=2 { return false; }
    let start = sites[0].call;
    let sink = sites[sites.len()-1];
    if sink.target!=plan.write || sink.arg!=1 || !dominates(f,g,plan.fill,start) ||
       !source(f,g,f.blocks[sink.call].args[0],f.parameters[0],false) { return false; }
    var i: usize = 1;
    while i<sites.len() {
        let s = sites[i];
        if s.kind==2 || s.target==plan.read || (s.target==plan.write && s.call!=sink.call) ||
           !dominates(f,g,start,s.loan) { return false; }
        i += 1;
    }
    plan.owners.push(owner);
    plan.starts_at.push(start+0);
    plan.commits.push(sink.call+0);
    return true;
}

fn prove(var plan: Transfer, functions: Array<Node>, graphs: Array<Builder>, imports: Array<usize>): bool {
    let f = graphs[plan.root];
    if f.parameters.len()<2 || f.blocks.len()>512 || !callbacks(plan,graphs,imports) { return false; }
    let length = f.locals[f.parameters[f.parameters.len()-1]].ty;
    if !length.equals(String.new("i32")) && !length.equals(String.new("usize")) { return false; }
    if !closure(plan,functions,graphs,imports) { return false; }
    let g = Graph.new(f);
    if !acyclic(f,g) { return false; }
    var pc: usize = 0;
    var reads: usize = 0;
    var writes: usize = 0;
    var fresh: usize = 0;
    while pc<g.n {
        let b = f.blocks[pc];
        if b.kind==7 && b.op==8 {
            if b.slot==plan.read { reads += 1; }
            if b.slot==plan.write { writes += 1; }
        }
        if b.kind==7 && b.op==14 {
            if !vector(f.locals[b.target.slot].ty) || fresh>=3 { return false; }
            fresh += 1;
            let def = g.fresh(f,functions,pc);
            if def==g.n { return false; }
            let owner = f.blocks[def].target.slot;
            var sites: Array<Site> = [];
            if !g.sites(f,functions,owner,sites) || sites.len()==0 || sites.len()>32 { return false; }
            if plan.fill==g.n {
                if !incoming(plan,f,g,graphs,functions,owner,sites) { return false; }
            } else if !outgoing(plan,f,g,owner,sites) { return false; }
        }
        pc += 1;
    }
    if reads!=1 || plan.fill==g.n || writes!=plan.commits.len() { return false; }
    if writes==0 { return plan.write==graphs.len(); }
    // Determine commit order from control flow, independently of allocation
    // order. Both commits must occur in a single straight-line return tail.
    if writes==2 && plan.commits[0]>plan.commits[1] {
        let owner = plan.owners[0]+0;
        let begin = plan.starts_at[0]+0;
        let end = plan.commits[0]+0;
        let next_owner = plan.owners[1]+0;
        let next_begin = plan.starts_at[1]+0;
        let next_end = plan.commits[1]+0;
        plan.owners[0] = next_owner;
        plan.starts_at[0] = next_begin;
        plan.commits[0] = next_end;
        plan.owners[1] = owner;
        plan.starts_at[1] = begin;
        plan.commits[1] = end;
    }
    pc = plan.commits[0]+0;
    var budget = g.n+0;
    var committed: usize = 0;
    while budget!=0 {
        let b = f.blocks[pc];
        if b.kind==2 { return committed==writes; }
        if b.kind!=7 && b.kind!=5 && b.kind!=3 { return false; }
        if b.kind==7 && b.op==8 {
            if committed>=writes || pc!=plan.commits[committed] { return false; }
            if committed!=0 && !dominates(f,g,plan.commits[0],pc) { return false; }
            committed += 1;
        }
        pc = b.next+0;
        budget -= 1;
    }
    return false;
}

pub fn verify(var m: Module, root: usize, functions: Array<Node>, graphs: Array<Builder>,
              physical: Array<Builder>, links: Array<usize>, symbols: Array<Symbol>, imports: Array<usize>,
              name: String, abi: String) {
    var i: usize = 0;
    while i<m.accesses.len() {
        if m.accesses[i].id==root { return; }
        i += 1;
    }
    let mutability = graphs[root].locals[graphs[root].parameters[0]].flags & 3;
    if mutability!=0 || !graphs[root].locals[graphs[root].parameters[0]].ty.equals(String.new("i64")) { return; }
    var checked = Transfer.new(root,graphs[root].blocks.len(),graphs.len());
    if !prove(checked,functions,graphs,imports) { return; }
    let init = graphs[root].blocks[checked.zero].slot;
    if init>=m.bytes.len() || m.bytes[init]!=5 { return; }
    if physical.len()==0 {
        crate.arco.buffers(m,checked,name,abi,links,symbols);
    } else {
        var lowered = Transfer.new(root,physical[root].blocks.len(),physical.len());
        if !prove(lowered,functions,physical,imports) || checked.read!=lowered.read ||
           checked.write!=lowered.write || checked.commits.len()!=lowered.commits.len() { return; }
        crate.arco.buffers(m,lowered,name,abi,links,symbols);
    }
}
