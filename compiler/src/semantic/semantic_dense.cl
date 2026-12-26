// Specialize access to a closed, dense byte table. Keep the actual owner,
// reserve, zero-fill and cleanup. The direct path indexes the payload
// only after proving both the key range and the current initialization.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.puro_graph.{Graph,Site};
use crate.puro_regions.Use;
use crate.ir_module.Module;
use crate.ir_format.fmt3;
use crate.ir_text.number;

// 65536 denotes an unknown or larger upper bound. Only unsigned usize
// operations are followed. Stop on a redefinition or an exposed local.
// A masked value is bounded by either input even if the other is unknown.
fn high(f: Builder, g: Graph, exposed: Array<bool>, a: Node, depth: usize): usize {
    if depth==0 { return 65536; }
    if a.kind==3 && a.ty.equals(String.new("usize")) && a.bits<65536 { return a.bits as usize; }
    if (a.kind!=1 && a.kind!=2) || a.children.len()!=0 { return 65536; }
    let k = a.slot;
    if f.locals[k].ty.equals(String.new("u8")) && (f.locals[k].flags & 3)==0 { return 255; }
    if !f.locals[k].ty.equals(String.new("usize")) || exposed[k] || g.defs[k]>=g.n { return 65536; }
    let b = f.blocks[g.defs[k]];
    if b.target.children.len()!=0 { return 65536; }
    if (b.op==1 || b.op==2 || b.op==7) && b.args.len()==1 {
        return high(f,g,exposed,b.args[0],depth-1);
    }
    if b.op!=6 || b.args.len()!=2 { return 65536; }
    let x = high(f,g,exposed,b.args[0],depth-1);
    let y = high(f,g,exposed,b.args[1],depth-1);
    if b.name.equals(String.new("&")) { return if x<y {x} else {y}; }
    if x>=65536 || y>=65536 { return 65536; }
    if b.name.equals(String.new("+")) && x+y<65536 { return x+y; }
    if b.name.equals(String.new("*")) && x*y<65536 { return x*y; }
    return 65536;
}

fn prove(f: Builder, g: Graph, sites: Array<Site>, def: usize, m: Module, exposed: Array<bool>,
         functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>, var queries: Array<usize>): usize {
    var fill = g.n+0;
    var count: usize = 0;
    var loans: Array<usize> = [];
    var i: usize = 0;
    while i<sites.len() {
        let s = sites[i];
        let b = f.blocks[s.call];
        if s.arg!=0 { return 0; }
        if m.bytes[s.target]==5 && fill==g.n && b.args.len()==2 {
            count = g.literal(f,b.args[1],s.call);
            if count==0 || count>65536 { return 0; }
            fill = s.call;
        } else if s.kind==4 || s.kind==5 {
            if s.kind==5 && (!m.views[s.target] || !g.copied(f,s.call,false)) { return 0; }
            if s.kind==4 && (m.views[s.target] || b.args.len()!=3) { return 0; }
            loans.push(s.loan);
        } else if s.kind==0 && b.args.len()==1 && !m.views[s.target] && !effects[s.target] &&
                  crate.semantic.stage()>=6 && crate.semantic_incremental.sum(graphs[s.target],functions,m.views) {
            queries.push(s.call);
            loans.push(s.loan);
        } else if s.kind!=2 && s.kind!=3 { return 0; }
        i += 1;
    }
    if fill==g.n || loans.len()==0 || !crate.puro_views.initialized(f,def,fill,loans) { return 0; }
    i = 0;
    while i<sites.len() {
        let s = sites[i];
        if (s.kind==4 || s.kind==5) && high(f,g,exposed,f.blocks[s.call].args[1],16)>=count { return 0; }
        i += 1;
    }
    return count;
}

pub fn select(var m: Module, index: usize, functions: Array<Node>, f: Builder, graphs: Array<Builder>, effects: Array<bool>) {
    var i: usize = 0;
    while i<m.accesses.len() {
        if m.accesses[i].id==index { return; }
        i += 1;
    }
    i = 0;
    while i<m.regions.len() {
        if m.regions[i].id==index { return; }
        i += 1;
    }
    let g = Graph.new(f);
    let exposed = crate.puro_ranges.exposed(f);
    i = 0;
    while i<g.n {
        let b = f.blocks[i];
        i += 1;
        if b.kind!=7 || b.op!=14 || !f.locals[b.target.slot].ty.equals(String.new("$core_vec<u8>")) { continue; }
        let def = g.fresh(f,functions,i-1);
        if def==g.n { continue; }
        let root = f.blocks[def].target.slot;
        var sites: Array<Site> = [];
        if !g.sites(f,functions,root,sites) || sites.len()>32 { continue; }
        var queries: Array<usize> = [];
        let count = prove(f,g,sites,def,m,exposed,functions,graphs,effects,queries);
        if count==0 { continue; }
        var j: usize = 0;
        while j<sites.len() {
            let s = sites[j];
            // One plan per function. Reset the shadow total on each new
            // fill, even when the lifetime is nested in an outer loop.
            if s.kind==4 || s.kind==5 {
                let kind: u8 = if s.kind==5 {6} else if queries.len()==0 {7} else {8};
                m.accesses.push(Use.new(index,s.call,root,kind));
            } else if queries.len()!=0 && m.bytes[s.target]==5 {
                m.accesses.push(Use.new(index,s.call,root,10));
            } else if crate.provenance.contains(queries,s.call) {
                m.accesses.push(Use.new(index,s.call,root,9));
            }
            j += 1;
        }
        if m.explain {
            m.explanation.append_string(fmt3("SEM S4 ~ dense byte table owner=~ entries=~\n",functions[index].name,number(root),number(count)));
            if queries.len()!=0 {
                m.explanation.append_string(fmt3("SEM S5 ~ incremental sum owner=~ queries=~\n",functions[index].name,number(root),number(queries.len())));
            }
        }
        return;
    }
}
