// An owner with a user destructor may observe stored descriptors even
// after its last explicit read. A descriptor alone has no such effect.
use core.string.String;
use crate.flow.Builder;
use crate.modules.ModuleDecl;
use crate.nominals.Registry;
use crate.provenance.{Flow,contains};

pub fn has_cleanup(owner: usize, items: Array<ModuleDecl>): bool {
    let name = crate.environment.qualified(items[owner].name,String.new("$drop"));
    var i: usize = 0;
    while i<items.len() {
        if items[i].node_tag==12 && items[i].name.equals(name) { return true; }
        i += 1;
    }
    return false;
}

// Bit zero means a descriptor is present, bit one means a destructor
// can read it. Stop at a descriptor boundary instead of following a
// borrowed object into the destructor of its external owner.
pub fn properties(key: String, layout: usize, types: Registry, items: Array<ModuleDecl>): u8 {
    if types.referent(key)<types.descriptors.len() { return 1; }
    var result: u8 = 0;
    var i: usize = 0;
    let shape = types.shape(key);
    if shape<types.products.len() {
        let product = types.products[shape];
        if product.length==0 { return 0; }
        while i<product.fields.len() {
            result = result | properties(product.fields[i].name,0,types,items);
            i += 1;
        }
        return result;
    }
    if layout==0 { return 0; }
    let owner = types.find(key);
    if owner==types.instances.len() { return 0; }
    while i<types.instances[owner].fields.len() {
        let field = types.field_type(owner,layout,i);
        result = result | properties(field,types.inner(layout,i),types,items);
        i += 1;
    }
    if result!=0 && has_cleanup(types.instances[owner].declaration,items) { return 3; }
    return result;
}

fn linked(flow: Flow, id: usize, holder: usize, target: usize): bool {
    let state = flow.rows[id];
    var i: usize = 0;
    while i<state.loans.len() {
        if state.paths[i].slot==holder {
            let origins = flow.origins[state.loans[i]].places;
            var j: usize = 0;
            while j<origins.len() {
                if origins[j].slot==target { return true; }
                j += 1;
            }
        }
        i += 1;
    }
    return false;
}

pub fn observations(body: Builder, types: Registry, items: Array<ModuleDecl>): Array<bool> {
    var drops: Array<bool> = [];
    var i: usize = 0;
    while i<body.locals.len() {
        let local = body.locals[i];
        drops.push((local.flags & 3)==0 && (local.layout!=0 || types.shape(local.ty)<types.products.len()) &&
            (properties(local.ty,local.layout,types,items) & 2)!=0);
        i += 1;
    }
    return drops;
}

// Project the cleanup order onto a single (holder, target) pair.
// A join keeps every possible ordering. The bits denote reachability,
// an initialized holder, an older holder, and a dependency written
// while the holder was older. Reinitialization starts a new lifetime.
fn forget(bits: u8, slot: usize, holder: usize, target: usize): u8 {
    if slot==holder { return 1; }
    if slot==target { return bits & 3; }
    return bits;
}

fn initialize(bits: u8, slot: usize, holder: usize, target: usize): u8 {
    if slot==holder { return 3; }
    if slot==target && (bits & 2)!=0 { return 7; }
    return bits;
}

fn edge(body: Builder, flow: Flow, id: usize, success: bool, holder: usize, target: usize, input: u8): u8 {
    let block = body.blocks[id];
    var bits = input;
    if block.kind==5 {
        if contains(block.ends,holder) { return 1; }
        if contains(block.ends,target) { return bits & 3; }
    }
    if block.kind!=7 { return bits; }
    let op = block.op;
    let staged = op==1 || op==2 || op==3 || op==9 || op==10 || op==15;
    if op==3 {
        let moved = flow.resolve(id,block.args[0]);
        if moved.places.len()==1 && moved.places[0].children.len()==0 {
            bits = forget(bits,moved.places[0].slot,holder,target);
        }
    } else if crate.exits.consumes(block,success || staged) {
        var i: usize = if op==20 {1} else {0};
        while i<block.args.len() {
            let arg = block.args[i];
            if arg.kind==1 && flow.owners[arg.slot] { bits = forget(bits,arg.slot,holder,target); }
            i += 1;
        }
    }
    let destinations = flow.resolve(id,block.target);
    var projected = false;
    var j: usize = 0;
    while j<destinations.places.len() {
        let place = destinations.places[j];
        if place.children.len()==0 {
            if success && (body.locals[place.slot].flags & 3)==0 {
                let fresh = initialize(bits,place.slot,holder,target);
                bits = if destinations.places.len()==1 {fresh} else {bits | fresh};
            } else if !success && staged && destinations.places.len()==1 {
                bits = forget(bits,place.slot,holder,target);
            }
        } else if success && place.slot==holder { projected = true; }
        j += 1;
    }
    if op==8 || op==20 {
        j = 0;
        while j<flow.defs.len() {
            let def = flow.defs[j];
            if def.write && def.site==id {
                let paths = flow.resolve(id,def.slot);
                var k: usize = 0;
                while k<paths.places.len() {
                    if paths.places[k].slot==holder { projected = true; }
                    k += 1;
                }
            }
            j += 1;
        }
    }
    let next = if success {block.next} else {block.other};
    if projected && (bits & 4)!=0 && linked(flow,next,holder,target) { bits = bits | 8; }
    return bits;
}

pub fn precedes(body: Builder, flow: Flow, end: usize, holder: usize, target: usize): bool {
    if holder==target { return false; }
    let a = body.owners[holder];
    let b = body.owners[target];
    if a!=b { return a>b; }
    if body.construction[a] {
        let left = if body.fields[holder]==0 {holder} else {body.fields[holder]-1};
        let right = if body.fields[target]==0 {target} else {body.fields[target]-1};
        return left<right;
    }
    var initial: u8 = 1;
    var i: usize = 0;
    while i<body.parameters.len() {
        let slot = body.parameters[i];
        if (body.locals[slot].flags & 3)==0 { initial = initialize(initial,slot,holder,target); }
        i += 1;
    }
    var work: Array<usize> = [0];
    var states: Array<u8> = [initial];
    while states.len()<body.blocks.len() { states.push(0); }
    i = 0;
    while i<work.len() {
        let id = work[i];
        let block = body.blocks[id];
        i += 1;
        if block.kind<3 { continue; }
        let count: usize = if block.kind==4 || block.kind>=6 {2} else {1};
        var j: usize = 0;
        while j<count {
            let next = if j==0 {block.next} else {block.other};
            let out = edge(body,flow,id,j==0,holder,target,states[id]);
            let merged = states[next] | out;
            if merged!=states[next] {
                states[next] = merged;
                work.push(next);
            }
            j += 1;
        }
    }
    return states[end]!=0 && (states[end] & 8)==0;
}

// Every live reader must be cleaned before its dependency. Iterate
// backwards through descriptors so an outer borrow also counts.
pub fn safe(body: Builder, flow: Flow, id: usize, loan: usize, target: usize): bool {
    let row = flow.rows[id];
    let ends = body.blocks[id].ends;
    var work: Array<usize> = [loan];
    var i: usize = 0;
    var read = false;
    while i<work.len() {
        let current = work[i];
        var j: usize = 0;
        while j<row.loans.len() {
            if row.loans[j]==current {
                let holder = row.paths[j].slot;
                if flow.live.active(id,holder) {
                    if !contains(ends,holder) || !flow.drops[holder] ||
                       !precedes(body,flow,id,holder,target) { return false; }
                    read = true;
                }
                var k = flow.incoming.starts[id];
                while k<flow.incoming.starts[id+1] {
                    let parent = flow.incoming.targets[k];
                    if !contains(work,parent) {
                        let paths = flow.origins[parent].places;
                        var m: usize = 0;
                        while m<paths.len() {
                            if crate.provenance.compatible(paths[m],row.paths[j]) { work.push(parent); break; }
                            m += 1;
                        }
                    }
                    k += 1;
                }
            }
            j += 1;
        }
        i += 1;
    }
    return read;
}
