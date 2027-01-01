// M14: omit a model snapshot that the caller overwrites before observing it.
// Analyze the physical MIR after COLI. Retain the original loader and all
// its address, arithmetic and bounds checks; specialize only a proven call.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.ir_module.Module;
use crate.nominals.Registry;
use crate.puro_graph.{direct,method};
use crate.ir_format.{fmt2,fmt4};
use crate.ir_text.{number,id};

pub class Variant {
    pub target: usize;
    pub argument: usize;
    pub field: usize;
    pub skip: Array<usize>;
    pub writeback: bool;
    new(target: usize, argument: usize, field: usize, skip: Array<usize>, writeback: bool) {
        self.target = target;
        self.argument = argument;
        self.field = field;
        self.skip = skip;
        self.writeback = writeback;
    }
}

pub class Call {
    pub owner: usize;
    pub pc: usize;
    pub variant: usize;
    new(owner: usize, pc: usize, variant: usize) {
        self.owner = owner;
        self.pc = pc;
        self.variant = variant;
    }
}

fn bytes(key: String): bool { return key.equals(String.new("$core_vec<u8>")); }

// No weak identity or user cleanup may observe an omitted intermediate value.
// Plain scalar siblings are allowed; nested owners need a separate proof.
pub fn model(m: Module, key: String, types: Registry): bool {
    let owner = types.find(key);
    if owner>=types.instances.len() || !types.instances[owner].handle ||
       types.instances[owner].fields.len()>8 || m.tracked(key,0)!=0 || m.drop_for(key)!=0 { return false; }
    for field in types.instances[owner].fields {
        if !bytes(field.name) && crate.ir_types.width(field.name)==0 { return false; }
    }
    return true;
}

pub fn path(f: Builder, value: Node): Node {
    if value.kind!=1 && value.kind!=2 { return crate.hir.copy_place(value); }
    return crate.ir_fields.root(f,value);
}

fn whole(p: Node, slot: usize): bool {
    return p.kind==2 && p.slot==slot && p.children.len()==1 && p.children[0].kind==1;
}

fn touches(p: Node, slot: usize, field: usize): bool {
    if (p.kind!=1 && p.kind!=2) || p.slot!=slot { return false; }
    return p.children.len()<2 || p.children[0].kind!=1 || p.children[1].kind!=2 || p.children[1].slot==field;
}

// Match the complete straight-line copy setter, including its reservation,
// transfer and cleanup. The emitted M1 setter retains its own independent
// layout check. Return one plus the written field, or zero on any mismatch.
fn snapshot(f: Builder, functions: Array<Node>, m: Module, types: Registry): usize {
    if f.parameters.len()!=2 || f.locals.len()!=7 || f.blocks.len()!=12 ||
       !f.result.equals(String.new("()")) { return 0; }
    let dst = f.parameters[0];
    let src = f.parameters[1];
    if (f.locals[dst].flags & 3)!=2 || (f.locals[src].flags & 3)!=1 ||
       f.locals[dst].layout!=0 || !model(m,f.locals[dst].ty,types) || !bytes(f.locals[src].ty) { return 0; }
    let a = f.blocks[f.entry];
    let c = f.blocks[a.next];
    let d = f.blocks[c.next];
    let reserve = f.blocks[d.next];
    let arg = f.blocks[reserve.next];
    let call = f.blocks[arg.next];
    let store = f.blocks[call.next];
    if a.kind!=7 || a.op!=4 || a.target.children.len()!=0 || a.args.len()!=1 || !direct(a.args[0],dst) ||
       c.kind!=7 || c.op!=4 || c.target.children.len()!=0 || c.args.len()!=1 || !direct(c.args[0],src) ||
       d.kind!=7 || d.op!=12 || d.target.children.len()!=0 || d.args.len()!=1 ||
       d.args[0].kind!=2 || d.args[0].slot!=a.target.slot { return 0; }
    if d.args[0].children.len()!=2 || d.args[0].children[0].kind!=1 || d.args[0].children[1].kind!=2 ||
       reserve.kind!=6 || !direct(reserve.target,d.target.slot) || arg.kind!=7 || arg.op!=4 || arg.target.children.len()!=0 ||
       arg.args.len()!=1 || !direct(arg.args[0],c.target.slot) || call.kind!=7 || call.op!=8 ||
       call.target.children.len()!=0 || call.args.len()!=1 || !direct(call.args[0],arg.target.slot) ||
       !crate.ir_text.starts(functions[call.slot].name,"$core_vec.copy$") ||
       !bytes(f.locals[call.target.slot].ty) || store.kind!=7 || store.op!=1 ||
       !direct(store.target,d.target.slot) || store.args.len()!=1 || store.args[0].kind!=1 ||
       store.args[0].slot!=call.target.slot { return 0; }
    let end = f.blocks[store.next];
    let last = f.blocks[end.next];
    if end.kind!=5 || last.kind!=5 || f.blocks[last.next].kind!=2 { return 0; }
    let field = d.args[0].children[1].slot;
    let owner = types.find(f.locals[dst].ty);
    if !bytes(types.field_type(owner,0,field)) { return 0; }
    return field+1;
}

// Only direct scalar assignment is admitted as a disjoint sibling effect.
fn scalar(f: Builder, m: Module, types: Registry): usize {
    if f.parameters.len()!=2 || !f.result.equals(String.new("()")) || f.blocks.len()>24 { return 0; }
    let dst = f.parameters[0];
    if (f.locals[dst].flags & 3)!=2 || !model(m,f.locals[dst].ty,types) { return 0; }
    var field: usize = 0;
    for k in f.blocks {
        if k.kind==4 { return 0; }
        if k.kind==6 {
            let p = path(f,k.target);
            if p.slot!=dst || p.children.len()!=2 || p.children[0].kind!=1 || p.children[1].kind!=2 { return 0; }
            let owner = types.find(f.locals[dst].ty);
            if crate.ir_types.width(types.field_type(owner,0,p.children[1].slot))==0 { return 0; }
        }
        if k.kind!=7 { continue; }
        if k.op!=1 && k.op!=2 && k.op!=4 && k.op!=12 { return 0; }
        if k.target.children.len()!=0 {
            let p = path(f,k.target);
            if field!=0 || p.slot!=dst || p.children.len()!=2 || p.children[0].kind!=1 || p.children[1].kind!=2 { return 0; }
            let owner = types.find(f.locals[dst].ty);
            if crate.ir_types.width(types.field_type(owner,0,p.children[1].slot))==0 { return 0; }
            field = p.children[1].slot+1;
        }
        for arg in k.args {
            let p = path(f,arg);
            if (p.kind==1 || p.kind==2) && p.slot==dst && k.op!=4 && k.op!=12 { return 0; }
        }
    }
    return field;
}

fn cleanup(m: Module, key: String, types: Registry, depth: usize): bool {
    if bytes(key) || crate.ir_effects.numeric(key,types) { return true; }
    if depth>=8 || m.tracked(key,0)!=0 || m.drop_for(key)!=0 { return false; }
    let owner = types.find(key);
    if owner<types.instances.len() {
        if types.instances[owner].handle { return model(m,key,types); }
        for field in types.instances[owner].fields {
            if !cleanup(m,field.name,types,depth+1) { return false; }
        }
        return true;
    }
    let shape = types.shape(key);
    if shape>=types.products.len() { return false; }
    for field in types.products[shape].fields {
        if !cleanup(m,field.name,types,depth+1) { return false; }
    }
    return true;
}

fn local_cleanup(m: Module, f: Builder, types: Registry): bool {
    for local in f.locals {
        if (local.flags & 3)==0 && (local.layout!=0 || !cleanup(m,local.ty,types,0)) { return false; }
    }
    return true;
}

fn compatible(m: Module, owner: usize): bool {
    for c in m.columns {
        if c.owner==owner { return false; }
        for r in c.readers { if r.target==owner { return false; } }
    }
    for p in m.pools { if p.owner==owner { return false; } }
    for r in m.regions { if r.id==owner { return false; } }
    for i in m.identities { if i.function==owner { return false; } }
    return true;
}

// root() has a finite expansion limit. Never treat an unresolved reborrow
// as a disjoint object. Returned aliases from arbitrary helpers are opaque.
fn aliases(f: Builder, functions: Array<Node>): bool {
    for k in f.blocks {
        if k.kind!=7 || k.target.children.len()!=0 || (f.locals[k.target.slot].flags & 3)==0 { continue; }
        if crate.provenance.contains(f.parameters,k.target.slot) { return false; }
        if k.op==8 && method(functions[k.slot].name)==5 { continue; }
        if !reborrow(f,k) { return false; }
        let p = path(f,k.args[0]);
        if p.kind!=1 && p.kind!=2 { return false; }
        if !crate.provenance.contains(f.parameters,p.slot) && (f.locals[p.slot].flags & 3)!=0 {
            for def in f.blocks {
                if def.kind==7 && def.target.children.len()==0 && def.target.slot==p.slot &&
                   (def.op==4 || def.op==12) { return false; }
            }
        }
    }
    return true;
}

// Address construction is not an observation. Require a unique definition
// so root() can resolve every later reborrow to the same parameter.
fn reborrow(f: Builder, k: Block): bool {
    if k.kind!=7 || (k.op!=4 && k.op!=12) || k.args.len()!=1 || k.target.children.len()!=0 ||
       (f.locals[k.target.slot].flags & 3)==0 { return false; }
    var count: usize = 0;
    for b in f.blocks {
        if b.kind==7 && b.target.slot==k.target.slot && b.target.children.len()==0 { count += 1; }
    }
    return count==1;
}

fn reads(f: Builder, k: Block, slot: usize, field: usize): bool {
    if reborrow(f,k) { return false; }
    if k.kind==6 {
        let p = path(f,k.target);
        // Reservations of an already initialized object or direct field
        // inspect its liveness, not the contents of the snapshot.
        if p.slot==slot && p.children.len()<=2 && p.children.len()!=0 && p.children[0].kind==1 {
            for arg in k.args { if touches(path(f,arg),slot,field) { return true; } }
            return false;
        }
    }
    if touches(path(f,k.target),slot,field) && k.target.children.len()!=0 { return true; }
    for arg in k.args { if touches(path(f,arg),slot,field) { return true; } }
    return false;
}

fn loader(f: Builder, arg: usize, field: usize, copies: Array<usize>, scalars: Array<usize>,
          functions: Array<Node>, var skip: Array<usize>): bool {
    if arg>=f.parameters.len() || !f.result.equals(String.new("()")) || f.blocks.len()>128 { return false; }
    let slot = f.parameters[arg];
    if (f.locals[slot].flags & 3)!=2 { return false; }
    var pc = f.entry+0;
    var fuel = f.blocks.len()+0;
    while fuel>0 {
        fuel -= 1;
        let k = f.blocks[pc];
        if k.kind==2 { return skip.len()!=0; }
        if k.kind!=3 && k.kind!=5 && k.kind!=6 && k.kind!=7 { return false; }
        if k.kind==7 && k.op==8 {
            if k.args.len()==0 { return false; }
            let dst = path(f,k.args[0]);
            if copies[k.slot]!=0 || scalars[k.slot]!=0 {
                if k.args.len()!=2 || !whole(dst,slot) || touches(path(f,k.args[1]),slot,field) { return false; }
                if copies[k.slot]==field+1 { skip.push(pc); }
                else if scalars[k.slot]==field+1 { return false; }
            } else {
                let op = method(functions[k.slot].name);
                if (op!=3 && op!=5) || reads(f,k,slot,field) { return false; }
            }
        } else {
            if k.kind==7 && k.op!=1 && k.op!=2 && k.op!=4 && k.op!=6 && k.op!=7 && k.op!=12 { return false; }
            if reads(f,k,slot,field) { return false; }
        }
        pc = k.next;
    }
    return false;
}

fn overwritten(f: Builder, start: usize, slot: usize, field: usize, copies: Array<usize>): bool {
    var pc = start;
    var fuel: usize = 48;
    while fuel>0 {
        fuel -= 1;
        let k = f.blocks[pc];
        if k.kind!=3 && k.kind!=5 && k.kind!=6 && k.kind!=7 { return false; }
        if k.kind==7 && k.op==8 {
            return copies[k.slot]==field+1 && k.args.len()==2 && whole(path(f,k.args[0]),slot) &&
                   !touches(path(f,k.args[1]),slot,field);
        }
        if k.kind==7 && k.op!=1 && k.op!=2 && k.op!=4 && k.op!=6 && k.op!=7 && k.op!=12 { return false; }
        if reads(f,k,slot,field) { return false; }
        // No other operation may write through or publish a whole-object alias.
        if k.kind==7 && k.target.children.len()==0 && (f.locals[k.target.slot].flags & 3)!=0 && !reborrow(f,k) { return false; }
        pc = k.next;
    }
    return false;
}

// Both rules share the same cloning budget. A writeback has a capacity
// fallback, so it must never share a body with an unconditional omission.
fn redirect(var m: Module, graphs: Array<Builder>, owner: usize, at: usize, arg: usize,
            field: usize, skip: Array<usize>, writeback: bool): bool {
    let target = graphs[owner].blocks[at].slot;
    var variant: usize = 0;
    var cost = graphs[target].blocks.len();
    while variant<m.storage.snapshots.len() {
        let old = m.storage.snapshots[variant];
        if old.target==target && old.argument==arg && old.field==field && old.writeback==writeback { break; }
        cost += graphs[old.target].blocks.len();
        variant += 1;
    }
    if variant==m.storage.snapshots.len() {
        if cost>2048 || variant>=16 { return false; }
        m.storage.snapshots.push(Variant.new(target,arg,field,skip,writeback));
    }
    m.storage.snapshot_calls.push(Call.new(owner,at,variant));
    return true;
}

pub fn select(var m: Module, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>,
              foreign: Array<bool>, plans: Array<crate.ir_aliases.Plan>, types: Registry) {
    var copies: Array<usize> = [];
    var scalars: Array<usize> = [];
    var accesses: Array<crate.puro_roundtrip.Access> = [];
    let roundtrip = crate.puro_models.stage()>=15;
    var i: usize = 0;
    while i<graphs.len() {
        let ok = !effects[i] && !foreign[i] && !m.views[i] && plans[i].roots.len()==0 &&
                 !crate.construction_state.method(functions[i].name,String.new("$init"));
        copies.push(if ok {snapshot(graphs[i],functions,m,types)} else {0});
        scalars.push(if ok && aliases(graphs[i],functions) {scalar(graphs[i],m,types)} else {0});
        i += 1;
    }
    if roundtrip {
        i = 0;
        while i<graphs.len() {
            var access = crate.puro_roundtrip.Access.new();
            let f = graphs[i];
            if !effects[i] && !foreign[i] && !m.views[i] && plans[i].roots.len()==0 &&
               f.parameters.len()==2 && f.blocks.len()<=128 && compatible(m,i) && local_cleanup(m,f,types) &&
               !crate.construction_state.method(functions[i].name,String.new("$init")) {
                access.analyze(m,f,functions,types,copies,scalars);
            }
            accesses.push(access);
            i += 1;
        }
    }
    var sites: usize = 4096;
    i = 0;
    while i<graphs.len() {
        let owner = i+0;
        let f = graphs[owner];
        i += 1;
        if effects[owner] || foreign[owner] || m.views[owner] || f.blocks.len()>512 ||
           crate.construction_state.method(functions[owner].name,String.new("$init")) ||
           plans[owner].roots.len()!=0 || !compatible(m,owner) || !local_cleanup(m,f,types) || !aliases(f,functions) { continue; }
        var pc: usize = 0;
        while pc<f.blocks.len() && sites>0 {
            let at = pc+0;
            let k = f.blocks[at];
            pc += 1;
            if k.kind!=7 || k.op!=8 || effects[k.slot] || foreign[k.slot] || m.views[k.slot] ||
               crate.construction_state.method(functions[k.slot].name,String.new("$init")) ||
               plans[k.slot].roots.len()!=0 || !compatible(m,k.slot) || !local_cleanup(m,graphs[k.slot],types) ||
               !aliases(graphs[k.slot],functions) { continue; }
            sites -= 1;
            if roundtrip && accesses[k.slot].mode==1 {
                let save = crate.puro_roundtrip.writeback(f,k,graphs,accesses,scalars);
                if save<f.blocks.len() {
                    let update = f.blocks[save].slot;
                    let leaf = accesses[update].field;
                    let skip: Array<usize> = [accesses[update].setter];
                    if redirect(m,graphs,owner,save,1,leaf,skip,true) && m.explain {
                        m.explanation.append_string(fmt4("PURO ~ M15 omit unchanged byte comparison at block ~ in ~ field ~\n",
                            functions[owner].name,number(save),functions[update].name,number(leaf)));
                    }
                    continue;
                }
            }
            var arg: usize = 0;
            while arg<k.args.len() {
                let argument = arg+0;
                arg += 1;
                let p = path(f,k.args[argument]);
                if p.kind!=2 || p.children.len()!=1 || p.children[0].kind!=1 ||
                   !crate.provenance.contains(f.parameters,p.slot) ||
                   (f.locals[p.slot].flags & 3)!=2 || f.locals[p.slot].layout!=0 ||
                   !model(m,f.locals[p.slot].ty,types) { continue; }
                let rec = types.find(f.locals[p.slot].ty);
                var field: usize = 0;
                while field<types.instances[rec].fields.len() {
                    let leaf = field+0;
                    field += 1;
                    if !bytes(types.field_type(rec,0,leaf)) || !overwritten(f,k.next,p.slot,leaf,copies) { continue; }
                    var skip: Array<usize> = [];
                    if !loader(graphs[k.slot],argument,leaf,copies,scalars,functions,skip) { continue; }
                    if !redirect(m,graphs,owner,at,argument,leaf,skip,false) { continue; }
                    if m.explain {
                        m.explanation.append_string(fmt4("PURO ~ M14 omit overwritten snapshot at block ~ in ~ field ~\n",
                            functions[owner].name,number(at),functions[k.slot].name,number(leaf)));
                    }
                    break;
                }
            }
        }
    }
    if m.explain {
        var copy_count: usize = 0;
        var scalar_count: usize = 0;
        for field in copies { if field!=0 { copy_count += 1; } }
        for field in scalars { if field!=0 { scalar_count += 1; } }
        var updates: usize = 0;
        var calls: usize = 0;
        for v in m.storage.snapshots { if v.writeback { updates += 1; } }
        for c in m.storage.snapshot_calls { if m.storage.snapshots[c.variant].writeback { calls += 1; } }
        m.explanation.append_string(fmt4("PURO M14 snapshot setters=~ scalar setters=~ variants=~ call sites=~\n",
            number(copy_count),number(scalar_count),number(m.storage.snapshots.len()-updates),number(m.storage.snapshot_calls.len()-calls)));
        if roundtrip {
            m.explanation.append_string(fmt2("PURO M15 writeback variants=~ call sites=~\n",number(updates),number(calls)));
        }
    }
}

pub fn suffix(variant: usize): String { return id(".snapshot",variant); }

pub fn target(m: Module, owner: usize, pc: usize): String {
    if m.variant!=0 || m.storage.snapshot_variant!=0 { return String.new(""); }
    for call in m.storage.snapshot_calls {
        if call.owner==owner && call.pc==pc { return suffix(call.variant); }
    }
    return String.new("");
}

pub fn skip(m: Module, owner: usize, pc: usize): bool {
    if m.storage.snapshot_variant==0 { return false; }
    let v = m.storage.snapshots[m.storage.snapshot_variant-1];
    return v.target==owner && crate.provenance.contains(v.skip,pc);
}
