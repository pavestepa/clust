// ARCO (Algorithm and Representation Cost Optimizer).
// Cost is the number of horizontal reductions per full 256-byte tile.
// This is a fixed search over schedules of the same proven recurrence.
// Prefer the portable schedule on ties. The byte weight and both totals
// must fit before a candidate becomes eligible.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.puro_graph.{Graph,Site};
use crate.ir_module.Module;
use crate.ir_text.number;
use crate.ir_format.{fmt1,fmt2,fmt3};

extern "C" fn frontend_semantic_dotprod(): i32;

pub fn weighted(var m: Module): usize {
    if crate.semantic.stage()<7 { return 0; }
    var available = false;
    unsafe* { available = m.arm64 && frontend_semantic_dotprod()!=0; }
    if !available {
        if m.explain { m.explanation.append("SEM S6 weighted fold selected=portable16 rejected=udot target-disabled\n"); }
        if m.explain && crate.semantic.stage()>=16 { m.explanation.append("ARCO weighted schedule=portable16\n"); }
        return 0;
    }
    var best: usize = 0;
    var cost: usize = 32;
    var block: usize = 32;
    while block<=256 {
        let reductions = (256 as usize)/block*2;
        if block-1<=255 && block*255*(block-1)/2<=4294967295 && reductions<cost {
            best = block+0;
            cost = reductions+0;
        }
        block *= 2;
    }
    if m.explain {
        m.explanation.append_string(fmt2("SEM S6 weighted fold selected=udot~ horizontal-reductions=~/256 rejected=portable16,udot32,udot64,udot128 higher-cost\n",number(best),number(cost)));
    }
    if m.explain && crate.semantic.stage()>=16 {
        m.explanation.append_string(fmt1("ARCO weighted schedule=udot~\n",number(best)));
    }
    return best;
}

// A local array built only by a small number of pushes suggests a short
// call. This is purely a cost hint. It can only suppress an alternate loop,
// never remove the checked length guard or prove that a value fits.
fn short_input(f: Builder, functions: Array<Node>, call: usize, minimum: usize): bool {
    if f.blocks.len()>1024 || f.blocks[call].args.len()!=1 { return false; }
    let g = Graph.new(f);
    var pc: usize = 0;
    while pc<g.n {
        let b = f.blocks[pc];
        pc += 1;
        if b.kind==3 && b.next<pc { return false; }
    }
    pc = 0;
    var attempts: usize = 0;
    while pc<g.n {
        let b = f.blocks[pc];
        pc += 1;
        if b.kind!=7 || b.op!=14 || !f.locals[b.target.slot].ty.equals(String.new("$core_vec<u16>")) { continue; }
        if attempts>=8 { return false; }
        attempts += 1;
        let def = g.fresh(f,functions,pc-1);
        if def==g.n { continue; }
        var sites: Array<Site> = [];
        if !g.sites(f,functions,f.blocks[def].target.slot,sites) { continue; }
        var seen = false;
        var count: usize = 0;
        var i: usize = 0;
        while i<sites.len() {
            if sites[i].call==call { seen = true; }
            else if sites[i].kind==1 { count += 1; }
            else if sites[i].kind!=2 { return false; }
            i += 1;
        }
        if seen { return count<minimum; }
    }
    return false;
}

fn short_calls(index: usize, functions: Array<Node>, graphs: Array<Builder>, minimum: usize): bool {
    var budget: usize = 32768;
    var count: usize = 0;
    var i: usize = 0;
    while i<graphs.len() {
        let f = graphs[i];
        if f.blocks.len()>budget { return false; }
        budget -= f.blocks.len();
        var pc: usize = 0;
        while pc<f.blocks.len() {
            let b = f.blocks[pc];
            if b.kind==7 && b.op==8 && b.slot==index {
                if count==8 || !short_input(f,functions,pc,minimum) { return false; }
                count += 1;
            }
            pc += 1;
        }
        i += 1;
    }
    return count!=0;
}

// Dispatch is paid at run time. Charge for the extra loop only when
// deciding whether to emit it. Once present it can serve shorter inputs
// without increasing the code size again.
pub fn narrow_minimum(var m: Module, width: usize, contiguous: bool, limit: u128, index: usize, functions: Array<Node>, graphs: Array<Builder>): usize {
    if crate.semantic.stage()<19 || !m.arm64 || !contiguous || width!=16 { return 0; }
    let lanes = (128 as usize)/width;
    let wide = lanes/2;
    let narrow = lanes/4;
    let stage = crate.semantic.stage();
    let priced = stage>=26;
    let overhead: usize = 3;
    let growth: usize = 3;
    if wide<=narrow { return 0; }
    let first = (overhead/(wide-narrow)+1)*lanes;
    if (first as u128)>limit { return 0; }
    let footprint = ((overhead+growth)/(wide-narrow)+1)*lanes;
    // A7 only suppresses code if no observed caller could enter the
    // narrow loop. Larger short calls keep the established A3 choice.
    let cutoff = if stage>=27 {first} else {footprint};
    if priced && short_calls(index,functions,graphs,cutoff) {
        if m.explain {
            if stage>=27 { m.explanation.append("ARCO A7 contiguous u16 accumulator=u64 short callers\n"); }
            else { m.explanation.append("ARCO A6 contiguous u16 accumulator=u64 short callers\n"); }
        }
        return 0;
    }
    if stage>=27 && m.explain {
        m.explanation.append_string(fmt2("ARCO A7 contiguous u16 accumulator=u32 min=~ max=~ fallback=u64 guard=paired\n",
                                         number(first),crate.ir_text.decimal(limit)));
    } else if priced && m.explain {
        m.explanation.append_string(fmt3("ARCO A6 contiguous u16 accumulator=u32 min=~ max=~ fallback=u64 emission-min=~\n",
                                         number(first),crate.ir_text.decimal(limit),number(footprint)));
    } else if m.explain {
        m.explanation.append_string(fmt2("ARCO A3 contiguous u16 accumulator=u32 min=~ max=~ fallback=u64\n",
                                         number(first),crate.ir_text.decimal(limit)));
    }
    return first;
}

// An internal offer for an owner of bounded, independent streams. Local
// scratch alone has no binding to a stream without a host operation.
pub fn service(var m: Module, name: String, abi: String, requirements: String, candidate: u8) {
    if (candidate & 3)==1 && requirements.len()==0 { return; }
    if m.explain { m.explanation.append_string(fmt1("ARCO F0 @~ offer=indexed-fused\n",name)); }
    if m.mode!=2 { return; }
    var plan = String.new("; clust.service.v1 indexed-fused @");
    plan.append_string(name);
    plan.append_string(abi);
    plan.append_string(requirements);
    m.declare(plan);
}

// Page promotion is conditional on measured occupancy and the host's
// private point-access contract. No compiler guess about actual key density.
pub fn points(var m: Module, name: String, abi: String, mask: u16) {
    if mask==0 { return; }
    if m.explain {
        m.explanation.append_string(fmt1("ARCO F1 @~ offer=adaptive-pages fallback=hash\n",name));
    }
    if m.mode==2 {
        m.declare(fmt3("; clust.points.v1 adaptive-pages @~~ ~",name,abi,number(mask as usize)));
    }
}

// A price is a lower bound on the input length at which to try the
// checked direct entry. This empirical schedule applies to a synchronous
// framed owner on Darwin arm64. An isolated input can save a temporary
// allocation and still increase readiness work. Use the first measured size
// with a positive lower bound that persists through all larger buckets.
// See the F3 pressure study. Keep the two prices in the module so a host
// can select at the call without rebuilding the graph or reading a clock.
fn minimum_input(outputs: usize, buffered: bool): usize {
    if outputs!=0 || buffered { return 0; }
    return 384;
}

// The ordinary C export remains available. Only a host that binds all
// callback and buffer promises can enter the second implementation.
pub fn buffers(var m: Module, plan: crate.seal_buffers.Transfer, name: String, abi: String,
               links: Array<usize>, symbols: Array<crate.adapters.Symbol>) {
    let outputs = plan.commits.len();
    if m.explain {
        m.explanation.append_string(fmt2("SEAL F2 @~ immutable input, terminal outputs=~\n",name,number(outputs)));
    }
    let priced = crate.semantic.stage()>=23;
    if priced && (!m.arm64 || !crate.native_tools.darwin()) {
        if m.explain {
            m.explanation.append_string(fmt1("ARCO F3 @~ selected=checked reason=unpriced-target\n",name));
        }
        return;
    }
    let single = minimum_input(outputs,false);
    let queued = minimum_input(outputs,true);
    if priced && m.explain {
        m.explanation.append_string(fmt3("ARCO F3 @~ direct-min-input=~ buffered-min-input=~ fallback=checked\n",
                                         name,number(single),number(queued)));
    }
    if m.mode!=2 { return; }
    // A v1 binder cannot accidentally treat a priced offer as unconditional.
    var offer = if priced { String.new("; clust.buffers.v2 ") } else { String.new("; clust.buffers.v1 ") };
    offer.append_string(fmt3("@~~ @~",name,abi,symbols[links[plan.read]].symbol));
    if outputs!=0 {
        offer.append_string(fmt1(" @~",symbols[links[plan.write]].symbol));
        m.bounded_output = true;
    }
    offer.append_string(fmt1(" ~",number(outputs)));
    if priced { offer.append_string(fmt2(" ~ ~",number(single),number(queued))); }
    m.declare(offer);
    if m.explain && !priced { m.explanation.append_string(fmt1("ARCO F2 @~ offer=direct-buffers fallback=checked\n",name)); }
    m.storage.transfers.push(plan);
}

// A7 review. The extra conversions lost throughput on all five additional
// graph shapes. Keep A6 reproducible until a new cost model is validated.
pub fn allow_compact_worklist(): bool { return crate.semantic.stage()==26; }

// Predict repeated loop growth from the current set of bound reads. An
// outlined call site still contains the guard, fallback and output stores.
// Charge it 16 instructions. Exact body equality controls actual sharing.
pub fn outline(reads: usize, cost: usize): bool {
    return crate.semantic.stage()>=31 && reads>1 && (reads-1)*cost>1792;
}

// One plan per physical body. Preserve the existing family priority and
// only consider additional schedules after a fully proved fragment. Whole
// function matches and earlier selectors keep their exclusive lowering.
pub class Composition {
    pub starts: Array<usize>;
    covered: Array<bool>;
    pub closed: bool;
    growth: usize;
    deferred: usize;
    new() {
        let starts: Array<usize> = [];
        let covered: Array<bool> = [];
        self.starts = starts;
        self.covered = covered;
        self.closed = false;
        self.growth = 0;
        self.deferred = 0;
    }

    // Estimated extra object bytes beyond the first schedule. A8.3 measured
    // +720 for a weighted fold, +192 for a record scan and +1392 for two
    // dual-width reductions. Round the latter up to 704 per site and price
    // a single width at half that. Leave room for two large extra schedules
    // and a compact reduction. The bound is on the estimate, before LLVM.
    pub fn room(self, cost: usize): bool {
        return self.starts.len()==0 || crate.semantic.stage()<31 || cost<=1792-self.growth;
    }

    pub fn claim(var self, f: Builder, pre: usize, exit: usize, fragment: bool, cost: usize): bool {
        if self.closed || crate.provenance.contains(self.starts,pre) { return false; }
        if !fragment || crate.semantic.stage()<30 {
            if self.starts.len()!=0 { return false; }
            self.closed = true;
        } else {
            if !self.room(cost) {
                self.deferred += 1;
                return false;
            }
            if !crate.seal.reserve(f,pre,exit,self.covered) { return false; }
            if self.starts.len()!=0 && crate.semantic.stage()>=31 { self.growth += cost; }
        }
        self.starts.push(pre);
        return true;
    }

    pub fn explain(self, var m: Module, name: String) {
        if !m.explain || self.starts.len()<2 { return; }
        m.explanation.append_string(fmt1("SEAL A8.3 ~ disjoint regions verified\n",name));
        m.explanation.append_string(fmt2("ARCO A8.3 ~ composed fragments=~\n",name,number(self.starts.len())));
        if crate.semantic.stage()>=31 {
            m.explanation.append_string(fmt3("ARCO A8.4 ~ estimated-extra-bytes=~ budget=1792 deferred=~\n",
                name,number(self.growth),number(self.deferred)));
        }
    }
}

// A repeated consumer amortizes conversion over contiguous cache lines.
// A constant reserve that fits one 128-byte line has no estimated gain.
// Limit the number of copies introduced by the alternate representation.
pub fn compact_worklist(hint: usize, pushes: usize, reads: usize): bool {
    return pushes!=0 && reads!=0 && pushes+reads<=8 && (hint==0 || hint>16);
}

// Keep the selected guard and schedule local to the proved fragment.
pub fn fragment(var m: Module, name: String, pre: usize, exit: usize) {
    if !m.explain { return; }
    m.explanation.append_string(fmt3("LIRA A8 ~ fragment pre=b~ continuation=b~\n",name,number(pre),number(exit)));
    m.explanation.append_string(fmt1("SEAL A8 ~ closed region live outputs verified\n",name));
    m.explanation.append_string(fmt1("ARCO A8 ~ guarded schedule original continuation\n",name));
}

pub fn entry(var m: Module, name: String, start: usize, outputs: str) {
    if !m.explain { return; }
    m.explanation.append_string(fmt2("LIRA A8.2 ~ initialization=b~\n",name,number(start)));
    m.explanation.append_string(fmt1("SEAL A8.2 ~ dominating seeds immutable input loan\n",name));
    m.explanation.append_string(fmt2("ARCO A8.2 ~ outputs=~\n",name,String.new(outputs)));
}

// Only narrow the private mask if the whole row loses a word. Account
// for alignment between fields instead of guessing from the last field.
pub fn compact_model(types: crate.nominals.Registry, owner: usize): bool {
    var end: usize = 0;
    var vector = false;
    var i: usize = 0;
    while i<types.instances[owner].fields.len() {
        let key = types.field_type(owner,0,i);
        if crate.ir_types.vector(key) {
            end = (end+7)/8*8+24;
            vector = true;
        } else {
            let bytes = (crate.ir_types.width(key)+7)/8;
            if bytes==0 || bytes>8 { return false; }
            end = (end+bytes-1)/bytes*bytes+bytes;
        }
        i += 1;
    }
    return vector && end%8!=0;
}

// Do not partially bind a model. Reserve room for all its disjoint
// scratch buffers in the same 1 KiB entry-frame budget.
pub fn model_room(active: usize, fields: usize): bool {
    return fields>0 && fields<=4 && active+fields<=1024/256;
}

pub fn model_inline(cost: usize, core: usize, budget: usize): bool {
    return cost<=budget && core<=64;
}

// A persistent collection can justify the slab even if its model never
// lives on the stack. Only pay for the slab when there is also a matching
// snapshot setter. Actual allocation still requires the full setter proof.
pub fn persistent_model(m: Module, graphs: Array<Builder>, key: String): bool {
    var i: usize = 0;
    while i<graphs.len() {
        let f = graphs[i];
        if crate.puro_models.allowed(m,i,1) && f.parameters.len()==2 && f.blocks.len()==12 &&
           f.locals[f.parameters[0]].ty.equals(key) && (f.locals[f.parameters[0]].flags & 3)==2 &&
           f.locals[f.parameters[1]].ty.equals(String.new("$core_vec<u8>")) { return true; }
        i += 1;
    }
    return false;
}
