// A6. Compact payloads in a closed private work list. The owner still
// reserves and grows in units of usize. Only the initialized stride changes.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.puro_graph.{Graph,Site};
use crate.provenance.contains;
use crate.ir_body.Body;
use crate.ir_module.Module;
use crate.ir_format.{fmt1,fmt2};
use crate.ir_text.{id,number};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;

// A successful packed decoder assembles two or four disjoint byte lanes.
// Trace only unique scalar copies. Any other input needs the full width.
fn fits(f: Builder, functions: Array<Node>, graphs: Array<Builder>, g: Graph, m: Module,
        exposed: Array<bool>, value: Node, fuel: usize): bool {
    if fuel==0 || value.children.len()!=0 { return false; }
    if value.kind==3 { return value.ty.equals(String.new("usize")) && value.bits<=4294967295; }
    if value.kind!=1 && value.kind!=2 { return false; }
    let slot = value.slot;
    if exposed[slot] || g.defs[slot]>=g.n || !f.locals[slot].ty.equals(String.new("usize")) { return false; }
    let b = f.blocks[g.defs[slot]];
    if b.target.children.len()!=0 { return false; }
    if b.op==8 {
        if m.views[b.slot] || m.resumable[b.slot] { return false; }
        let bytes = crate.puro_packed.width(graphs[b.slot],functions,m);
        return bytes==2 || bytes==4;
    }
    if b.args.len()!=1 { return false; }
    let arg = b.args[0];
    if b.op==7 && arg.kind==1 && arg.children.len()==0 && b.name.equals(String.new("usize")) {
        let local = f.locals[arg.slot];
        let tag = crate.hir.integer(local.ty);
        return (local.flags & 3)==0 && tag>=6 && tag<=8;
    }
    if b.op==1 || b.op==2 { return fits(f,functions,graphs,g,m,exposed,arg,fuel-1); }
    return false;
}

fn prove(f: Builder, functions: Array<Node>, graphs: Array<Builder>, g: Graph, m: Module,
         b: Body, sites: Array<Site>, exposed: Array<bool>): bool {
    if sites.len()<4 || sites.len()>24 { return false; }
    var reads: usize = 0;
    var pushes: usize = 0;
    var hint: usize = 0;
    var reserved = false;
    var length = false;
    var j: usize = 0;
    while j<sites.len() {
        let site = sites[j];
        j += 1;
        let pc = site.call;
        let call = f.blocks[pc];
        if site.arg!=0 || crate.ir_pool.pooled(m,b.index,pc) ||
           crate.ir_regions.lookup(m,b.index,pc)!=m.accesses.len() ||
           crate.ir_columns.lookup(m,b.index,pc,false)!=m.columns.len() ||
           crate.ir_columns.lookup(m,b.index,pc,true)!=m.columns.len() ||
           (pc<b.reads.len() && b.reads[pc]<f.locals.len()) { return false; }
        if site.kind==3 && call.args.len()==1 { length = true; continue; }
        if call.args.len()!=2 { return false; }
        if site.kind==2 {
            if reserved { return false; }
            reserved = true;
            hint = g.literal(f,call.args[1],pc);
        } else if site.kind==1 {
            if !fits(f,functions,graphs,g,m,exposed,call.args[1],20) { return false; }
            pushes += 1;
        } else if site.kind==5 {
            // The converted value is valid only for the immediate copy.
            // Retaining a view, even for one more instruction, is ineligible.
            if !m.views[site.target] || !g.copied(f,pc,false) ||
               g.single(call.target.slot)!=call.next { return false; }
            reads += 1;
        } else { return false; }
    }
    return length && reserved && crate.arco.compact_worklist(hint,pushes,reads);
}

pub fn select(var b: Body, var m: Module, functions: Array<Node>, graphs: Array<Builder>,
              types: Registry, items: Array<ModuleDecl>) {
    let allowed = crate.arco.allow_compact_worklist();
    if !allowed && !m.explain { return; }
    let f = graphs[b.index];
    if !m.arm64 || f.blocks.len()>1024 || f.locals.len()>768 || m.variant!=0 { return; }
    let g = Graph.new(f);
    let exposed = crate.puro_ranges.exposed(f);
    var pc: usize = 0;
    var attempts: usize = 0;
    while pc<g.n {
        let op = f.blocks[pc];
        pc += 1;
        if op.kind!=7 || op.op!=14 || !f.locals[op.target.slot].ty.equals(String.new("$core_vec<usize>")) { continue; }
        if attempts>=4 { return; }
        attempts += 1;
        let def = g.fresh(f,functions,pc-1);
        if def==g.n { continue; }
        let root = f.blocks[def].target.slot;
        var sites: Array<Site> = [];
        if !g.sites(f,functions,root,sites) || !prove(f,functions,graphs,g,m,b,sites,exposed) { continue; }
        if m.explain {
            m.explanation.append_string(fmt2("SEAL A6 ~ private worklist owner=~ all items fit u32\n",functions[b.index].name,number(root)));
            if !allowed {
                m.explanation.append_string(fmt1("ARCO A7 ~ stride=8 rejected=index32 reason=measured-regression\n",functions[b.index].name));
                return;
            }
            m.explanation.append_string(fmt1("ARCO A6 ~ stride=4 allocation-stride=8 order=unchanged\n",functions[b.index].name));
        }
        if m.mode!=2 { return; }
        var j: usize = 0;
        while j<sites.len() {
            let site = sites[j];
            if site.kind==1 || site.kind==5 {
                let target = site.target+0;
                if !contains(m.compact_methods,target) {
                    crate.ir_collections.compact_method(m,target,functions[target].name,graphs[target],types,items);
                    m.compact_methods.push(target);
                }
                b.compact.push(site.call+0);
                if site.kind==5 {
                    b.out.append_string(fmt1("  %arco.copy~ = alloca i64\n",number(site.call)));
                }
            }
            j += 1;
        }
        return;
    }
}

pub fn restore(var b: Body, pc: usize, slot: String): String {
    let raw = b.load(String.new("i32"),slot);
    let wide = b.tmp(fmt1("zext i32 ~ to i64",raw));
    let local = id("%arco.copy",pc);
    b.store(String.new("i64"),wide,local);
    return local;
}
