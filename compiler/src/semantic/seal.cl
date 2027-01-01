// SEAL (Safety and Equivalence Analysis Layer).
// Reconcile LIRA proposals with contracts on the rebuilt graph. A
// successful filter still requires a proof at the point of emission.
use core.string.String;
use crate.flow.Builder;
use crate.puro_graph.{Graph,Site};
use crate.provenance.contains;
use crate.hir.Node;
use crate.returns.Fact;
use crate.ir_module.Module;
use crate.ir_format.{fmt1,fmt2,fmt3};
use crate.ir_text.number;
use crate.puro_demand.Demand;

pub fn closed(suspends: bool, result: Fact, write: Fact): bool {
    return !suspends && result.origins.len()==0 && result.components.len()==0 &&
           write.origins.len()==0 && write.components.len()==0;
}

// Use final result, write and suspension contracts. Re-lowering a result
// view can change operands, so only retain common proposals. The physical
// proof must still bind every actual operand, loan, branch and update.
pub fn confirm(var m: Module, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>,
               views: Array<bool>, results: Array<Fact>, writes: Array<Fact>) {
    if m.logical.len()!=graphs.len() || (m.bounds.len()!=0 && m.bounds.len()!=graphs.len()) {
        m.logical.clear();
        m.bounds.clear();
        m.turns.clear();
        return;
    }
    let no_demand = Demand.new();
    if m.explain {
        m.explanation.append_string(fmt1("SEM U0 provisional before COLI functions=~ validated after COLI\n",number(graphs.len())));
    }
    let drafts = m.logical.copy();
    var accepted: Array<u8> = [];
    let compose = crate.semantic.stage()>=11;
    var i: usize = 0;
    while i<graphs.len() {
        let initial = drafts[i]+0;
        if compose { accepted.push(0); }
        i += 1;
        if initial==0 { continue; }
        let k = i-1;
        var keep: u8 = 0;
        if closed(effects[k],results[k],writes[k]) {
            if (initial & 63)!=0 { keep = initial & crate.lira.inspect(graphs[k],functions,views,no_demand); }
            if compose { accepted[k] = initial; }
        }
        m.logical[k] = keep;
    }
    if compose { crate.semantic_helpers.compose(m.logical,graphs,views,accepted); }
    if !m.explain { return; }
    if crate.semantic.stage()>=16 {
        var proposed: usize = 0;
        var retained: usize = 0;
        var ranges: usize = 0;
        i = 0;
        while i<graphs.len() {
            if drafts[i]!=0 { proposed += 1; }
            if m.logical[i]!=0 { retained += 1; }
            if i<m.bounds.len() && m.bounds[i]!=0 { ranges += 1; }
            i += 1;
        }
        m.explanation.append_string(fmt2("LIRA functions with logical candidates=~ range candidates=~\n",number(proposed),number(ranges)));
        m.explanation.append_string(fmt1("SEAL logical candidates after COLI=~\n",number(retained)));
    }
    i = 0;
    while i<graphs.len() {
        if drafts[i]!=0 {
            m.explanation.append_string(fmt3("SEM U0 ~ provisional=~ confirmed=~\n",functions[i].name,number(drafts[i] as usize),number(m.logical[i] as usize)));
        }
        i += 1;
    }
}

// A read of an immutable parameter can coexist with writes to a separate
// array. Follow the actual allocator, constructor and unique moves. Every
// borrow of this integer array must have one trusted receiver use.
fn private_sites(f: Builder, functions: Array<Node>, g: Graph, sites: Array<Site>, helpers: Array<u8>): bool {
    if sites.len()==0 || sites.len()>32 { return false; }
    var i: usize = 0;
    while i<sites.len() {
        let s = sites[i];
        if s.arg!=0 { return false; }
        let call = f.blocks[s.call];
        let access = f.locals[f.blocks[s.loan].target.slot].flags & 3;
        if s.kind==3 {
            if access!=1 || call.args.len()!=1 { return false; }
        } else if s.kind==5 {
            if access!=1 || call.args.len()!=2 || !g.copied(f,s.call,false) { return false; }
        } else {
            if access!=2 { return false; }
            if crate.seal_calls.writer(helpers,s.target) { i += 1; continue; }
            if s.kind==4 {
                if call.args.len()!=3 { return false; }
            } else if call.args.len()!=2 || (s.kind!=1 && s.kind!=2 &&
                      !functions[s.target].name.equals(String.new("$core_bytes_append_zeros"))) { return false; }
        }
        i += 1;
    }
    return true;
}

// The exemption is specific to call sites in this graph. All writes and
// their fault edges still execute. An unresolved mutable loan vetoes it.
pub fn isolate(f: Builder, functions: Array<Node>, g: Graph, mutable: Array<usize>,
               helpers: Array<u8>, var writes: Array<usize>): bool {
    var covered: Array<usize> = [];
    var attempts: usize = 0;
    var pc: usize = 0;
    while pc<g.n {
        let b = f.blocks[pc];
        pc += 1;
        if b.kind!=7 || b.op!=14 { continue; }
        let key = f.locals[b.target.slot].ty;
        if !crate.ir_types.vector(key) || crate.hir.integer(crate.ir_collections.element_key(key))>=12 { continue; }
        if attempts==8 { return false; }
        attempts += 1;
        let def = g.fresh(f,functions,pc-1);
        if def==g.n { continue; }
        let owner = f.blocks[def].target.slot;
        if contains(f.parameters,owner) { return false; }
        var sites: Array<Site> = [];
        if !g.sites(f,functions,owner,sites) || !private_sites(f,functions,g,sites,helpers) { continue; }
        var j: usize = 0;
        while j<sites.len() {
            let site = sites[j];
            if contains(mutable,site.loan) {
                covered.push(site.loan+0);
                writes.push(site.call+0);
            }
            j += 1;
        }
    }
    var i: usize = 0;
    while i<mutable.len() {
        if !contains(covered,mutable[i]) { return false; }
        i += 1;
    }
    return true;
}

// For unsigned leaves every prefix is bounded by the maximum full sum.
// Return zero for unsupported widths. A cost model cannot raise this limit.
pub fn prefix_limit(leaf: usize, accumulator: usize): u128 {
    if (leaf!=8 && leaf!=16 && leaf!=32) || (accumulator!=32 && accumulator!=64) ||
       leaf>=accumulator { return 0; }
    let one: u128 = 1;
    return ((one << (accumulator as u128))-one)/((one << (leaf as u128))-one);
}

// A host can grant only the foreign operations it implements synchronously.
// Preserve the high-level argument direction, which the C ABI erases.
fn signature(f: Builder): String {
    var s = String.new("(");
    var i: usize = 0;
    while i<f.parameters.len() {
        if i!=0 { s.append(","); }
        let p = f.locals[f.parameters[i]];
        if p.ty.equals(String.new("$core_vec<u8>")) && (p.flags & 3)==1 { s.append("read"); }
        else if p.ty.equals(String.new("$core_vec<u8>")) && (p.flags & 3)==2 { s.append("write"); }
        else if (p.flags & 3)==0 && crate.hir.integer(p.ty)<12 { s.append_string(p.ty); }
        else { return String.new(""); }
        i += 1;
    }
    if crate.hir.integer(f.result)>=12 { return String.new(""); }
    s.append(")->");
    s.append_string(f.result);
    return s;
}

// Inspect the direct call closure, including helper cycles. Bound compiler
// work separately from the owner's runtime limit on consecutive I/O steps.
fn calls(root: usize, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>,
         links: Array<usize>, symbols: Array<crate.adapters.Symbol>, var imports: Array<usize>): bool {
    var work: Array<usize> = [];
    work.push(root);
    var next: usize = 0;
    var budget: usize = 8192;
    while next<work.len() {
        let id = work[next]+0;
        next += 1;
        if effects[id] { return false; }
        let f = graphs[id];
        if f.blocks.len()==0 || f.blocks.len()>budget { return false; }
        budget -= f.blocks.len();
        var pc: usize = 0;
        while pc<f.blocks.len() {
            let b = f.blocks[pc];
            pc += 1;
            if b.kind!=7 { continue; }
            if b.op!=8 {
                if b.op==0 || (b.op>7 && b.op!=14 && b.op!=15) { return false; }
                continue;
            }
            let target = b.slot+0;
            let link = links[target];
            if effects[target] { return false; }
            if link<symbols.len() {
                if symbols[link].is_export { return false; }
                if !contains(imports,target) {
                    if imports.len()==16 { return false; }
                    imports.push(target);
                }
                continue;
            }
            let name = functions[target].name;
            if crate.puro_graph.method(name)!=0 || crate.ir_text.starts(name,"$core_vec.$init$") { continue; }
            if !contains(work,target) {
                if work.len()==96 { return false; }
                work.push(target);
            }
        }
    }
    return true;
}

pub fn service(var m: Module, root: usize, functions: Array<Node>, graphs: Array<Builder>,
               physical: Array<Builder>, effects: Array<bool>, results: Array<Fact>,
               writes: Array<Fact>, links: Array<usize>, symbols: Array<crate.adapters.Symbol>) {
    let candidate = m.turns[root]+0;
    let name = symbols[links[root]].symbol;
    if m.explain {
        m.explanation.append_string(fmt1("LIRA F0 byte turn @~\n",name));
    }
    if !closed(effects[root],results[root],writes[root]) || crate.lira.turn(graphs[root])!=candidate { return; }
    let abi = signature(graphs[root]);
    var imports: Array<usize> = [];
    if abi.len()==0 || !calls(root,functions,graphs,effects,links,symbols,imports) { return; }
    if physical.len()!=0 {
        if physical.len()!=graphs.len() || crate.lira.turn(physical[root])!=candidate ||
           !signature(physical[root]).equals(abi) ||
           !calls(root,functions,physical,effects,links,symbols,imports) { return; }
    }
    var requirements = String.new("");
    var i: usize = 0;
    while i<imports.len() {
        let target = imports[i];
        let sig = signature(graphs[target]);
        if sig.len()==0 || (physical.len()!=0 && !signature(physical[target]).equals(sig)) { return; }
        requirements.append(" @");
        requirements.append_string(symbols[links[target]].symbol);
        requirements.append_string(sig);
        i += 1;
    }
    if m.explain {
        m.explanation.append_string(fmt2("SEAL F0 synchronous @~ required callbacks=~\n",name,number(imports.len())));
    }
    crate.arco.service(m,name,abi,requirements,candidate);
    if (candidate & 8)!=0 && (crate.puro_trials.flags() & 16)==0 {
        if m.explain { m.explanation.append_string(fmt1("LIRA F2 private byte transfer @~\n",name)); }
        crate.seal_buffers.verify(m,root,functions,graphs,physical,links,symbols,imports,name,abi);
    }
    if (candidate & 4)!=0 && ((candidate & 3)==2 || requirements.len()!=0) {
        let eligible = crate.lira.forwarded(graphs[root]);
        let common = if physical.len()==0 {eligible+0} else {eligible & crate.lira.forwarded(physical[root])};
        if m.explain {
            m.explanation.append_string(fmt2("SEAL F1 @~ stable scalar mask=~\n",name,number(common as usize)));
        }
        crate.arco.points(m,name,abi,common);
    }
}

// Reserve the preheader and exactly the normal blocks bypassed by its
// fast edge. The continuation stays available to subsequent candidates.
// Check the whole set before committing any bit, including on a conflict
// deep inside a branch. Block numbers need not be in execution order.
pub fn reserve(f: Builder, pre: usize, exit: usize, var covered: Array<bool>): bool {
    var inside: Array<bool> = [];
    var written: Array<bool> = [];
    if !crate.lira.fragment(f,pre,exit,inside,written) { return false; }
    inside[pre] = true;
    // Mutate the caller's bit set in place. Rebinding the array parameter
    // would only replace the local binding.
    if covered.len()==0 {
        while covered.len()<inside.len() { covered.push(false); }
    }
    if covered.len()!=inside.len() { return false; }
    var i: usize = 0;
    while i<inside.len() {
        if inside[i] && covered[i] { return false; }
        i += 1;
    }
    i = 0;
    while i<inside.len() {
        if inside[i] { covered[i] = true; }
        i += 1;
    }
    return true;
}

// Only the outputs materialized by the schedule may be observed outside
// the matched loop. The optional private byte column can be dropped, but
// the fused schedule never writes it back. Even a borrow in a later branch
// disqualifies that schedule. The local count denotes an absent slot.
pub fn fragment(f: Builder, pre: usize, exit: usize, total: usize, restored: usize, column: usize): bool {
    var outputs = Outputs.new(restored,f.locals.len());
    return boundary(f,pre,exit,total,column,outputs);
}

// The schedule owns the recipes for at most two additional scalar values.
// Record actual demand so unused recipes cannot add loads on the fast path.
pub class Outputs {
    pub first: usize;
    pub second: usize;
    pub read_first: bool;
    pub read_second: bool;
    new(first: usize, second: usize) {
        self.first = first;
        self.second = second;
        self.read_first = false;
        self.read_second = false;
    }
}

// Initialization must be unavoidable on every incoming path. Joins are
// legal before the first seed, never halfway through a matched setup.
// Resolve each loan all the way to the immutable parameter read by LLVM.
pub fn entry(f: Builder, start: usize, pre: usize, data: usize): bool {
    if data>=f.locals.len() || f.parameters.len()!=1 || start>=f.blocks.len() { return false; }
    let g = Graph.new(f);
    var pc = pre+0;
    var fuel = g.n+0;
    while pc!=start {
        if fuel==0 || pc==f.entry || g.prev.starts[pc]+1!=g.prev.starts[pc+1] { return false; }
        fuel -= 1;
        let pred = g.prev.targets[g.prev.starts[pc]];
        let b = f.blocks[pred];
        if b.kind<5 || b.next!=pc { return false; }
        pc = pred+0;
    }
    var slot = data+0;
    var at = start+0;
    var depth: usize = 0;
    while depth<16 {
        let local = f.locals[slot];
        if (local.flags & 3)!=1 || !local.ty.equals(f.locals[f.parameters[0]].ty) { return false; }
        let def = g.defs[slot]+0;
        if slot==f.parameters[0] { return def==g.n; }
        if def>=g.n || !crate.seal_buffers.dominates(f,g,def,at) { return false; }
        let loan = f.blocks[def];
        if loan.op!=4 || loan.target.children.len()!=0 || loan.args.len()!=1 ||
           !crate.puro_graph.direct(loan.args[0],loan.args[0].slot) { return false; }
        slot = loan.args[0].slot+0;
        at = def+0;
        depth += 1;
    }
    return false;
}

pub fn boundary(f: Builder, pre: usize, exit: usize, total: usize, column: usize, var outputs: Outputs): bool {
    var inside: Array<bool> = [];
    var written: Array<bool> = [];
    if !crate.lira.fragment(f,pre,exit,inside,written) || !written[total] { return false; }
    let g = Graph.new(f);
    var pc: usize = 0;
    while pc<g.n {
        if inside[pc] {
            if pc==f.entry { return false; }
            var j = g.prev.starts[pc]+0;
            while j<g.prev.starts[pc+1] {
                let pred = g.prev.targets[j];
                if !inside[pred] && pred!=pre { return false; }
                j += 1;
            }
        }
        pc += 1;
    }
    // Walk both normal and unwind paths of the original continuation.
    var tail: Array<bool> = [];
    while tail.len()<g.n { tail.push(false); }
    var todo: Array<usize> = [exit];
    while todo.len()!=0 {
        let at = todo[todo.len()-1]+0;
        todo.pop();
        if at==pre || inside[at] { return false; }
        if tail[at] { continue; }
        tail[at] = true;
        let b = f.blocks[at];
        if b.kind>=3 { todo.push(b.next); }
        if b.kind==4 || b.kind>=6 { todo.push(b.other); }
    }
    var consumed = false;
    var k: usize = 0;
    while k<written.len() {
        let slot = k+0;
        k += 1;
        if !written[slot] && slot!=column { continue; }
        let local = f.locals[slot];
        if slot!=column && (local.flags & 3)==0 && crate.hir.integer(local.ty)>=12 &&
           !local.ty.equals(String.new("()")) && !local.ty.equals(String.new("bool")) { return false; }
        var j = g.uses.starts[slot]+0;
        while j<g.uses.starts[slot+1] {
            if tail[g.uses.targets[j]] {
                if slot==total { consumed = true; }
                else if slot==outputs.first { outputs.read_first = true; }
                else if slot==outputs.second { outputs.read_second = true; }
                else { return false; }
            }
            j += 1;
        }
    }
    return consumed;
}

// Re-establish each nomination on physical MIR. This is a necessary
// condition only. Every replacement still proves its operands and effects.
pub fn models(var m: Module, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>, foreign: Array<bool>) {
    if m.storage.models.len()!=graphs.len() {
        m.storage.models.clear();
        return;
    }
    var i: usize = 0;
    var drafts: usize = 0;
    var kept: usize = 0;
    while i<graphs.len() {
        let mask = m.storage.models[i]+0;
        var valid: u8 = 0;
        if mask!=0 {
            drafts += 1;
            if !foreign[i] && !effects[i] {
                valid = mask & crate.lira.model_ops(graphs[i],functions,i);
                if valid!=0 { kept += 1; }
            }
        }
        m.storage.models[i] = valid;
        i += 1;
    }
    if m.explain {
        m.explanation.append_string(fmt2("LIRA model candidates=~ SEAL physical candidates=~\n",number(drafts),number(kept)));
    }
}

// Padding-free primitive elements have bitwise equality and no drop or
// copy hooks. Exclude booleans, floats, aggregates and compact index ABIs.
pub fn snapshot_width(key: String): usize {
    if !crate.ir_types.vector(key) { return 0; }
    let element = crate.ir_collections.element_key(key);
    let bits = crate.ir_types.width(element);
    if bits<8 || bits>64 || element.equals(String.new("usize")) { return 0; }
    return bits/8;
}

// Bind a concrete insertion to the default representation of an owning
// class. Do not infer persistence from an unused generic declaration.
pub fn inserted_model(m: Module, f: Builder, types: crate.nominals.Registry): usize {
    let n = types.instances.len();
    if f.parameters.len()!=2 { return n; }
    let local = f.locals[f.parameters[1]];
    let owner = types.find(local.ty);
    if local.layout!=0 || owner>=n || !types.instances[owner].handle ||
       m.tracked(local.ty,0)!=0 || m.drop_for(local.ty)!=0 { return n; }
    return owner;
}
