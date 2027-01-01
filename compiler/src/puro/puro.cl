use crate.ir_format.{fmt4};
// Plan against the immutable semantic graph. Code generation receives only
// physical hints and verified replacement bodies.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.ir_module.Module;
use crate.puro_demand.Demand;

use crate.puro_search.{Candidate,choose,selected};
use crate.ir_text.number;

// Return loans are published by semantic verification. Reconstruct the
// final result accesses before measuring the pre-ABI graph.
pub fn prepare(var m: Module, entry: usize, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>,
               foreign: Array<bool>, views: Array<bool>, facts: Array<crate.returns.Fact>, writes: Array<crate.returns.Fact>, types: Registry, items: Array<ModuleDecl>) {
    if m.mode==0 { return; }
    var i: usize = 0;
    while i<graphs.len() && !views[i] { i += 1; }
    if i==graphs.len() {
        plan(m,entry,functions,graphs,effects,foreign,views,facts,writes,types,items);
        return;
    }
    var final_graphs: Array<Builder> = [];
    i = 0;
    while i<graphs.len() {
        var f = Builder.new();
        if views[i] { f.result_access = if facts[i].readonly {1} else {2}; }
        f.lower(functions[i],types);
        crate.reachability.prune(f,types,items);
        final_graphs.push(f);
        i += 1;
    }
    plan(m,entry,functions,final_graphs,effects,foreign,views,facts,writes,types,items);
}

fn plan(var m: Module, entry: usize, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>,
        foreign: Array<bool>, views: Array<bool>, facts: Array<crate.returns.Fact>, writes: Array<crate.returns.Fact>, types: Registry, items: Array<ModuleDecl>) {
    let indirect = crate.ir_aliases.indirect(graphs);
    var demand = Demand.new();
    demand.analyze(graphs,entry,m.checked,effects,indirect,foreign,views,types,items);
    if crate.semantic.stage()>=8 {
        crate.seal.confirm(m,functions,graphs,effects,views,facts,writes);
    } else if crate.semantic.stage()>0 {
        crate.semantic.analyze(m.logical,m.explanation,m.explain,functions,graphs,effects,foreign,demand);
    }
    var budget: usize = 32;
    var choices: Array<Candidate> = [];
    var masks: Array<u64> = [];
    if m.mode==2 {
        m.frames.select(functions,graphs,effects,views,m.explain,m.explanation);
        m.tuples.select(functions,graphs,demand,effects,indirect,foreign,views,types,m.explain,m.explanation);
        masks = crate.puro_search.literals(graphs,demand.calls,views);
    }
    var i: usize = 0;
    while i<graphs.len() {
        m.inline.push(false);
        let f = graphs[i];
        let calls = demand.calls[i];
        let eligible = !effects[i] && !foreign[i];
        let bytes = if m.mode==2 && eligible && !views[i] {crate.puro_bytes.select(functions[i].name,f,functions,views)} else {0};
        m.bytes.push(bytes);
        var decision: str = "analysis only";
        if m.mode==2 {
            if bytes!=0 {
                if bytes==1 && calls!=0 { choices.push(Candidate.new(i,calls*16,calls)); }
                if bytes==3 { decision = "verified byte count loop"; }
                else if bytes==2 && !functions[i].name.equals(String.new("$core_bytes_scan_byte")) { decision = "verified byte search loop"; }
                else { decision = "bounded byte operation"; }
            } else if eligible && calls>0 && crate.puro_search.predicate(functions,f,demand,i) {
                choices.push(Candidate.new(i,calls*f.blocks.len(),calls));
                decision = "byte predicate eligible for inlining";
            } else if eligible && !indirect[i] && crate.puro_search.leaf(functions,f,masks[i]) {
                choices.push(Candidate.new(i,calls*f.blocks.len(),calls));
                decision = "literal arithmetic parameter eligible for inlining";
            } else if m.checked { decision = "preserve checked arithmetic"; }
            else {
                var j: usize = 0;
                while j<f.locals.len() && demand.kind[demand.base[i]+j]!=2 { j += 1; }
                if effects[i] || j==f.locals.len() { decision = "no eligible indexed demand"; }
                else if budget==0 { decision = "candidate budget exhausted"; }
                else {
                    budget -= 1;
                    decision = crate.puro_reduce.propose(f,functions[i],demand,i,foreign[i] || views[i],types,items);
                    if decision=="fused wrapping sum" { m.reductions.push(i); }
                }
            }
        }
        if m.explain {
            demand.explain(m.explanation,i,functions[i],f);
            m.explanation.append("  decision: ");
            m.explanation.append(decision);
            m.explanation.append("\n");
        }
        i += 1;
    }
    if m.mode==2 {
        let explain = m.explain==true;
        let summary = crate.puro_fields.infer(m.explanation,explain,functions,graphs,effects,foreign,facts,writes,types,items);
        m.readers = crate.puro_views.readers(graphs,functions,effects,views,foreign,m.bytes);
        crate.puro_regions.select(m,functions,graphs,effects,foreign,views,types,summary);
    }
    if m.mode==2 && m.checked { crate.puro_ranges.select(m,functions,graphs,effects,foreign,types,items); }
    var remaining: usize = 4096;
    let mask = choose(choices,4096);
    i = 0;
    while i<choices.len() {
        let c = choices[i];
        let take = selected(mask,i);
        m.inline[c.owner] = take;
        if take { remaining -= c.cost; }
        if m.explain {
            let name = functions[c.owner].name;
            let flag = if take {String.new("true")} else {String.new("false")};
            m.explanation.append_string(fmt4("PURO ~: inline=~ cost=~ calls=~ budget=4096\n",name,flag,number(c.cost),number(c.benefit)));
        }
        i += 1;
    }
    if m.mode==2 { crate.puro_views.forwarding(m,functions,graphs,effects,remaining); }
}
