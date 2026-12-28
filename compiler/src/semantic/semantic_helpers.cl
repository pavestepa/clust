// A transparent helper only reborrows the entire input once and returns the
// exact scalar result of the call. A forwarded fact is conditional on every
// link, including the final consumer. No call is executed by the compiler.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.ir_module.Module;
use crate.puro_graph.direct;
use crate.semantic_match.{Walk,input};

fn link(f: Builder, no: usize): usize {
    if f.blocks.len()==0 || f.parameters.len()!=1 || !input(f) { return no; }
    var w = Walk.new(f);
    w.closed = true;
    if !w.loan(f,f.parameters[0]) { return no; }
    let data = w.dst+0;
    if !w.loan(f,data) { return no; }
    let src = w.dst+0;
    if !w.take(f,8,1) { return no; }
    let call = f.blocks[w.last];
    if !direct(call.args[0],src) || !w.finish(f) { return no; }
    return call.slot;
}

// At most four helpers, so cycles and deeper chains never yield a proof.
// After COLI every intermediate must also retain its own contract bit.
pub fn terminal(graphs: Array<Builder>, views: Array<bool>, masks: Array<u8>, start: usize, bit: u8): usize {
    let no = graphs.len();
    var i = start+0;
    var depth: usize = 0;
    while i<no {
        if views.len()!=0 && views[i] { return no; }
        let target = link(graphs[i],no);
        if target==no { return i; }
        if depth==4 || (masks.len()!=0 && (masks[i] & bit)==0) ||
           !graphs[i].result.equals(graphs[target].result) { return no; }
        i = target+0;
        depth += 1;
    }
    return no;
}

pub fn compose(var out: Array<u8>, graphs: Array<Builder>, views: Array<bool>, accepted: Array<u8>) {
    var i: usize = 0;
    while i<graphs.len() {
        let f = graphs[i];
        let source = i+0;
        i += 1;
        if f.parameters.len()!=1 || !input(f) { continue; }
        let predicate = f.result.equals(String.new("bool"));
        if !predicate && !f.result.equals(String.new("u64")) { continue; }
        let bit: u8 = if predicate {64} else {128};
        let needed: u8 = if predicate {2} else {16};
        if accepted.len()!=0 && (accepted[source] & bit)==0 { continue; }
        let target = terminal(graphs,views,accepted,source,bit);
        if target!=source && target<graphs.len() && (out[target] & needed)!=0 {
            let mask = out[source] | bit;
            out[source] = mask;
        }
    }
}

pub fn observer(graphs: Array<Builder>, functions: Array<Node>, m: Module, start: usize): bool {
    if crate.semantic_incremental.sum(graphs[start],functions,m.views) { return true; }
    if crate.semantic.stage()<11 || start>=m.logical.len() || (m.logical[start] & (16 | 128))==0 { return false; }
    let target = terminal(graphs,m.views,m.logical,start,128);
    if target>=graphs.len() || (m.logical[target] & 16)==0 { return false; }
    var proof = crate.semantic_values.Sum.new();
    crate.semantic_values.reduce(graphs[target],functions,m.views,proof);
    return proof.valid;
}
