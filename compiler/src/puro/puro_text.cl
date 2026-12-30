// M8. Let LLVM see the literal at a checked byte operation through a
// single small wrapper. This changes inlining only. Bounds, allocation
// and fault paths are still those of the original implementation.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.ir_module.Module;
use crate.ir_format.fmt2;
use crate.ir_text.number;
use crate.puro_graph.Graph;

fn text(code: u8): bool { return code==1 || code==4; }

// A chain link must pass the same literal parameter, through at most
// eight plain scalar copies. The original implementation remains intact.
fn forwards(f: Builder, value: Node, last: usize): bool {
    if value.kind!=1 { return false; }
    let g = Graph.new(f);
    var slot = value.slot+0;
    var fuel: usize = 8;
    while fuel!=0 {
        if slot==last { return true; }
        if g.defs[slot]>=g.n { return false; }
        let k = f.blocks[g.defs[slot]];
        if (k.op!=1 && k.op!=2) || k.args.len()!=1 || k.args[0].children.len()!=0 ||
           (k.args[0].kind!=1 && k.args[0].kind!=2) { return false; }
        slot = k.args[0].slot;
        fuel -= 1;
    }
    return false;
}

fn target(m: Module, index: usize, f: Builder): usize {
    if text(m.bytes[index]) { return index+1; }
    if f.blocks.len()>24 || f.parameters.len()<2 || f.parameters.len()>3 { return 0; }
    let last = f.parameters[f.parameters.len()-1];
    if !f.locals[last].ty.equals(String.new("str")) { return 0; }
    var core: usize = 0;
    for block in f.blocks {
        if block.kind==5 || block.kind==2 || block.kind==1 { continue; }
        if block.kind!=7 || block.target.children.len()!=0 { return 0; }
        if block.op==1 || block.op==2 || block.op==4 { continue; }
        if block.op!=8 || core!=0 || block.args.len()!=f.parameters.len() { return 0; }
        if crate.puro_models.stage()>=13 {
            if !crate.puro_models.allowed(m,index,16) || !forwards(f,block.args[block.args.len()-1],last) { return 0; }
        } else if !text(m.bytes[block.slot]) { return 0; }
        core = block.slot+1;
    }
    return core;
}

fn short_literal(x: Node): bool {
    return x.kind==3 && x.ty.equals(String.new("str")) && x.name.len()<=64;
}

pub fn select(var m: Module, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>, foreign: Array<bool>) {
    if m.bytes.len()!=graphs.len() || m.inline.len()!=graphs.len() { return; }
    var targets: Array<usize> = [];
    var uses: Array<usize> = [];
    var hits: Array<usize> = [];
    var i: usize = 0;
    while i<graphs.len() {
        let eligible = !effects[i] && !foreign[i] && !m.views[i];
        targets.push(if eligible {target(m,i,graphs[i])} else {0});
        uses.push(0);
        hits.push(0);
        i += 1;
    }
    for f in graphs {
        var relevant = false;
        for k in f.blocks {
            if k.kind==7 && k.op==8 && targets[k.slot]!=0 { relevant = true; break; }
        }
        if !relevant { continue; }
        let g = Graph.new(f);
        for k in f.blocks {
            if k.kind!=7 || k.op!=8 || targets[k.slot]==0 || k.args.len()==0 { continue; }
            let arg = k.args[k.args.len()-1];
            var known = short_literal(arg);
            if arg.kind==1 && g.defs[arg.slot]<g.n {
                let def = f.blocks[g.defs[arg.slot]];
                known = def.op==1 && def.args.len()==1 && short_literal(def.args[0]);
            }
            let total = uses[k.slot]+1;
            uses[k.slot] = total;
            if known {
                let n = hits[k.slot]+1;
                hits[k.slot] = n;
            }
        }
    }
    // Budget the number of possible expansions, including nonliteral
    // calls sharing the same definition. A large fan-out keeps normal LLVM
    // inlining decisions.
    var budget: usize = 64;
    i = 0;
    while i<graphs.len() {
        let id = i+0;
        i += 1;
        if hits[id]==0 || uses[id]>budget || hits[id]*2<uses[id] { continue; }
        var core = targets[id]-1;
        var chain: Array<usize> = [id];
        var cost = uses[id]+0;
        if crate.puro_models.stage()>=13 {
            while !text(m.bytes[core]) && chain.len()<4 && targets[core]!=0 {
                chain.push(core);
                cost += uses[core];
                core = targets[core]-1;
            }
        }
        if !text(m.bytes[core]) || !crate.arco.model_inline(cost,uses[core],budget) { continue; }
        budget -= cost;
        for link in chain { m.inline[link] = true; }
        m.inline[core] = true;
        if m.explain {
            m.explanation.append_string(fmt2("PURO ~ M8 literal byte operations ~\n",functions[id].name,number(hits[id])));
        }
    }
}
