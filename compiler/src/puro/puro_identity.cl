use crate.ir_format.{fmt3};
// A stack identity must have one definition and one non-reentrant site.
// Follow all transfers of the owner, including borrows passed to callees.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.modules.ModuleDecl;
use crate.nominals.Registry;
use crate.ir_module.Module;
use crate.ir_text.number;
use crate.returns.Fact;

pub class Site {
    pub function: usize;
    pub pc: usize;
    new(function: usize, pc: usize) {
        self.function = function;
        self.pc = pc;
    }
}

fn charge(key: String, layout: usize, depth: usize, left: usize, types: Registry, items: Array<ModuleDecl>): usize {
    if depth==0 || left<16 { return 0; }
    if crate.io_calls.scalar(key) || key.equals(String.new("()")) { return 16; }
    let instance = types.find(key);
    let shape = types.shape(key);
    var cost: usize = 16;
    var i: usize = 0;
    if instance<types.instances.len() && !crate.ir_types.vector(key) && !key.equals(String.new("$core_string")) {
        let inst = types.instances[instance];
        // Each enum variant is stored as a tuple, including empty variants.
        // Its tuple header accounts for the variant charge.
        while i<inst.fields.len() {
            let field = types.field_type(instance,layout,i);
            let extra = charge(field,types.inner(layout,i),depth-1,left-cost,types,items);
            if extra==0 { return 0; }
            cost += extra;
            i += 1;
        }
    } else if shape<types.products.len() && !types.products[shape].array {
        while i<types.products[shape].fields.len() {
            let extra = charge(types.products[shape].fields[i].name,0,depth-1,left-cost,types,items);
            if extra==0 { return 0; }
            cost += extra;
            i += 1;
        }
    } else { return 0; }
    return cost;
}

fn once(f: Builder, pc: usize): bool {
    var seen: Array<bool> = [];
    while seen.len()<f.blocks.len() { seen.push(false); }
    var work: Array<usize> = [pc];
    var i: usize = 0;
    while i<work.len() {
        let pos = work[i]+0;
        if i>0 && pos==pc { return false; }
        i += 1;
        if seen[pos] { continue; }
        seen[pos] = true;
        let b = f.blocks[pos];
        if b.kind>=3 { work.push(b.next); }
        if b.kind==4 || b.kind>=6 { work.push(b.other); }
    }
    return true;
}

fn whole(f: Builder, id: usize, p: Node): bool {
    if p.slot!=id { return false; }
    if (f.locals[id].flags & 3)==0 { return p.children.len()==0; }
    return p.children.len()==1 && p.children[0].kind==1;
}

fn local(f: Builder, pc: usize, root: usize, graphs: Array<Builder>, foreign: Array<bool>, views: Array<bool>,
         effects: Array<bool>, facts: Array<Fact>, writes: Array<Fact>, types: Registry, items: Array<ModuleDecl>): bool {
    if !once(f,pc) { return false; }
    var path: Array<usize> = [root];
    var defs: Array<usize> = [pc];
    var i: usize = 0;
    while i<path.len() {
        if i>=512 { return false; }
        let id = path[i]+0;
        if crate.provenance.contains(f.parameters,id) || !f.locals[id].ty.equals(f.locals[root].ty) ||
           f.locals[id].layout!=f.locals[root].layout { return false; }
        var k: usize = 0;
        while k<f.blocks.len() {
            let at = k+0;
            k += 1;
            let b = f.blocks[at];
            if b.kind==7 && b.target.slot==id && b.target.children.len()==0 && at!=defs[i] { return false; }
            if !crate.validation.uses(b,id) { continue; }
            if b.kind!=7 || b.target.slot==id { return false; }
            if ((b.op==3 || b.op==4) && whole(f,id,b.args[0])) ||
               ((b.op==15 || b.op==1) && b.args[0].kind==1 && b.args[0].slot==id) {
                if b.target.children.len()!=0 { return false; }
                path.push(b.target.slot);
                defs.push(at);
            } else if b.op==13 || (b.op==5 && b.name.equals(String.new("weak_identity")) && whole(f,id,b.args[0])) ||
                      (b.op==2 && b.args[0].slot==id && crate.io_calls.scalar(f.locals[b.target.slot].ty)) {
                continue;
            } else if b.op==8 {
                let to = b.slot;
                if foreign[to] || views[to] || effects[to] { return false; }
                var j: usize = 0;
                while j<b.args.len() {
                    let a = b.args[j];
                    if a.kind==1 && a.slot==id { return false; }
                    if a.kind==2 && a.slot==id {
                        if !whole(f,id,a) || j>=graphs[to].parameters.len() { return false; }
                        let mode = graphs[to].locals[graphs[to].parameters[j]].flags & 3;
                        if mode==0 || (mode==2 && crate.construction_state.replaces_parameter(to,j,graphs,facts,writes,types,items)) {
                            return false;
                        }
                    }
                    j += 1;
                }
            } else { return false; }
        }
        i += 1;
    }
    return true;
}

pub fn select(var m: Module, functions: Array<Node>, graphs: Array<Builder>, foreign: Array<bool>, effects: Array<bool>,
              facts: Array<Fact>, writes: Array<Fact>, types: Registry, items: Array<ModuleDecl>) {
    if m.mode!=2 || m.observers.keys.len()==0 { return; }
    var i: usize = 0;
    while i<graphs.len() {
        let index = i+0;
        i += 1;
        let f = graphs[index];
        if effects[index] || f.blocks.len()>8192 { continue; }
        var budget: usize = 2048;
        var count: usize = 0;
        var pc: usize = 0;
        while pc<f.blocks.len() && budget>=32 && count<32 {
            let at = pc+0;
            pc += 1;
            let b = f.blocks[at];
            if b.kind!=7 || b.op!=14 || b.target.children.len()!=0 { continue; }
            let slot = f.locals[b.target.slot];
            if m.tracked(slot.ty,slot.layout)==0 { continue; }
            count += 1;
            let limit: usize = if budget>1024 {1024} else {budget+0};
            let cost = charge(slot.ty,slot.layout,12,limit-32,types,items);
            if cost==0 || !local(f,at,b.target.slot,graphs,foreign,m.views,effects,facts,writes,types,items) { continue; }
            budget -= cost+32;
            m.identities.push(Site.new(index,at));
            if m.explain {
                let name = functions[index].name;
                m.explanation.append_string(fmt3("PURO ~: identity slot b~, stack budget ~ bytes\n",name,number(at),number(cost+32)));
            }
        }
    }
}
