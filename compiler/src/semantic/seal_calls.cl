// Direct helper summaries. Zero is opaque (including a possible escape).
// The only admitted write is through the first formal vector. The caller
// must separately prove that its actual argument is independent.
use core.string.String;
use crate.flow.Builder;
use crate.puro_graph.{Graph,direct,method};
use crate.provenance.contains;
use crate.hir.Node;
use crate.returns.Fact;
use crate.ir_module.Module;
use crate.ir_text.number;
use crate.ir_format.fmt2;

fn scalar(key: String): bool {
    return crate.hir.integer(key)<12 || key.equals(String.new("bool")) || key.equals(String.new("()"));
}

fn vector(key: String): bool {
    return crate.ir_types.vector(key) && crate.hir.integer(crate.ir_collections.element_key(key))<12;
}

// Bit 0 is a closed call. Bit 1 reads a view. Bit 2 permits a write
// through argument zero. There is no permission to return or store a loan.
fn summary(f: Builder, functions: Array<Node>, known: Array<u8>): u8 {
    if f.blocks.len()==0 || f.blocks.len()>128 || f.parameters.len()>8 ||
       f.result_access!=0 || !scalar(f.result) { return 0; }
    var mask: u8 = 1;
    var i: usize = 0;
    while i<f.parameters.len() {
        let local = f.locals[f.parameters[i]];
        let access = local.flags & 3;
        if access==0 {
            if !scalar(local.ty) { return 0; }
        } else {
            if !vector(local.ty) { return 0; }
            if access==1 { mask = mask | 2; }
            else if access==2 && i==0 { mask = mask | 4; }
            else { return 0; }
        }
        i += 1;
    }
    // A write helper cannot receive a second potentially aliasing view.
    if mask==7 { return 0; }
    i = 0;
    while i<f.blocks.len() {
        let b = f.blocks[i];
        i += 1;
        if b.kind!=7 { continue; }
        if b.target.children.len()!=0 || b.op==0 || b.op>8 { return 0; }
        let local = f.locals[b.target.slot];
        if !scalar(local.ty) && (!vector(local.ty) || (local.flags & 3)==0) { return 0; }
        if b.op==4 && (local.flags & 3)==2 && (mask & 4)==0 { return 0; }
        if b.op!=8 { continue; }
        let op = method(functions[b.slot].name);
        if op==3 || op==5 || op==7 { continue; }
        if op==1 || op==2 || op==4 {
            if (mask & 4)==0 { return 0; }
            continue;
        }
        let child = known[b.slot];
        if child==0 || (child & 4)!=0 && (mask & 4)==0 { return 0; }
    }
    return mask;
}

// No optimistic recursion. Each round sees only the previous generation.
// An unresolved call, including an opaque SCC, stays a barrier.
fn derive(functions: Array<Node>, graphs: Array<Builder>, eligible: Array<bool>): Array<u8> {
    var known: Array<u8> = [];
    while known.len()<graphs.len() { known.push(0); }
    var round: usize = 0;
    while round<5 {
        let prior = known.copy();
        var changed = false;
        var i: usize = 0;
        while i<graphs.len() {
            if eligible[i] && prior[i]==0 {
                let next = summary(graphs[i],functions,prior);
                if next!=0 { known[i] = next; changed = true; }
            }
            i += 1;
        }
        if !changed { break; }
        round += 1;
    }
    return known;
}

pub fn prepare(var m: Module, functions: Array<Node>, graphs: Array<Builder>, physical: Array<Builder>,
               effects: Array<bool>, foreign: Array<bool>, views: Array<bool>,
               results: Array<Fact>, writes: Array<Fact>) {
    if m.mode==0 || !m.checked || crate.semantic.stage()<25 || m.bounds.len()!=graphs.len() ||
       (physical.len()!=0 && physical.len()!=graphs.len()) { return; }
    var eligible: Array<bool> = [];
    var i: usize = 0;
    while i<graphs.len() {
        eligible.push(!foreign[i] && !views[i] && crate.seal.closed(effects[i],results[i],writes[i]));
        i += 1;
    }
    var known = derive(functions,graphs,eligible);
    if physical.len()!=0 {
        let rebuilt = derive(functions,physical,eligible);
        i = 0;
        while i<graphs.len() {
            if rebuilt[i]!=known[i] { known[i] = 0; }
            i += 1;
        }
    }
    if m.explain {
        var reads: usize = 0;
        var updates: usize = 0;
        i = 0;
        while i<known.len() {
            if known[i]==5 { updates += 1; }
            else if known[i]!=0 { reads += 1; }
            i += 1;
        }
        m.explanation.append_string(fmt2("SEAL A5 closed helpers=~ writers=~\n",number(reads),number(updates)));
    }
    m.helper_effects = known;
}

pub fn writer(known: Array<u8>, id: usize): bool {
    return id<known.len() && known[id]==5;
}

// Admit only a single exclusive aggregate with direct integer vector
// fields. Every use of its descriptor must be an unambiguous reborrow.
// A field that was ever mutably borrowed cannot also supply a read proof.
pub fn independent(f: Builder, g: Graph, known: Array<u8>, mutable: Array<usize>,
                   var calls: Array<usize>): bool {
    if f.parameters.len()!=1 || known.len()==0 { return false; }
    let param = f.parameters[0];
    if (f.locals[param].flags & 3)!=2 || g.defs[param]!=g.n { return false; }
    let entry = g.single(param);
    if entry==g.n { return false; }
    let loan = f.blocks[entry];
    if loan.kind!=7 || loan.op!=4 || loan.args.len()!=1 || !direct(loan.args[0],param) ||
       loan.target.children.len()!=0 || (f.locals[loan.target.slot].flags & 3)!=2 { return false; }
    let root = loan.target.slot;
    if g.defs[root]!=entry { return false; }
    var reads: Array<usize> = [];
    var updates: Array<usize> = [];
    var i = g.uses.starts[root]+0;
    while i<g.uses.starts[root+1] {
        let pc = g.uses.targets[i]+0;
        i += 1;
        let b = f.blocks[pc];
        if b.kind!=7 || b.op!=4 || b.target.children.len()!=0 || b.args.len()!=1 { return false; }
        let p = b.args[0];
        let k = b.target.slot;
        if p.slot!=root || p.kind!=2 || p.children.len()!=2 || p.children[0].kind!=1 ||
           p.children[1].kind!=2 || !vector(f.locals[k].ty) || g.defs[k]!=pc { return false; }
        let field = p.children[1].slot+0;
        if (f.locals[k].flags & 3)==1 {
            if contains(updates,field) { return false; }
            reads.push(field);
        } else {
            if (f.locals[k].flags & 3)!=2 || contains(reads,field) || !contains(mutable,pc) { return false; }
            let at = g.single(k);
            if at==g.n { return false; }
            let call = f.blocks[at];
            if call.kind!=7 || call.op!=8 || call.target.children.len()!=0 ||
               call.args.len()==0 || !direct(call.args[0],k) || !writer(known,call.slot) { return false; }
            updates.push(field);
            calls.push(at);
        }
    }
    return updates.len()!=0 && updates.len()+1==mutable.len() && contains(mutable,entry);
}
