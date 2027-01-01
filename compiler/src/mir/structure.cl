// Check indices and operation shapes before reaching dataflow, including
// instructions in blocks that pruning will later make unreachable.
use core.string.String;
use crate.hir.Node;
use crate.flow.{Builder,Block};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.diagnostic.Diagnostic;

fn local_ids(ids: Array<usize>, size: usize, unique: bool): bool {
    var i: usize = 0;
    while i<ids.len() {
        if ids[i]>=size { return false; }
        if unique {
            var j: usize = 0;
            while j<i {
                if ids[i]==ids[j] { return false; }
                j += 1;
            }
        }
        i += 1;
    }
    return true;
}

fn cleanup(body: Builder): bool {
    if body.parents.len()==0 || body.parents[0]!=0 || body.construction.len()!=body.parents.len() ||
       body.fields.len()!=body.locals.len() || body.owners.len()!=body.locals.len() { return false; }
    var i: usize = 1;
    while i<body.parents.len() {
        // Parent IDs in the port are offset by one. Zero denotes the root.
        if body.parents[i]==0 || body.parents[i]>i { return false; }
        i += 1;
    }
    return local_ids(body.owners,body.parents.len(),false);
}

fn projected(body: Builder, path: Node, types: Registry, items: Array<ModuleDecl>, expected: String, storage: usize, moving: bool): bool {
    let local = body.locals[path.slot];
    var key = crate.expressions.copy_name(local.ty);
    var layout = local.layout;
    var i: usize = 0;
    while i<path.children.len() {
        let step = path.children[i];
        let field = step.slot;
        if moving && step.kind!=1 {
            let owner = types.find(key);
            if owner<types.instances.len() && crate.cleanup_loans.has_cleanup(types.instances[owner].declaration,items) { return false; }
        }
        if step.kind==1 {
            if i!=0 || (local.flags & 3)==0 {
                let target = types.referent(key);
                if target>=types.descriptors.len() { return false; }
                key = crate.expressions.copy_name(types.descriptors[target]);
                layout = 0;
            }
        } else if step.kind==2 || step.kind==3 {
            let product = types.shape(key);
            if product<types.products.len() {
                if step.kind!=2 || types.products[product].array || field>=types.products[product].fields.len() { return false; }
                key = crate.expressions.copy_name(types.products[product].fields[field].name);
                layout = 0;
            } else {
                let owner = types.find(key);
                if owner>=types.instances.len() || field>=types.instances[owner].fields.len() { return false; }
                let decl = types.instances[owner].declaration;
                if decl>=items.len() || (items[decl].node_tag==10)!=(step.kind==3) { return false; }
                if layout!=0 && (layout>types.layouts.len() || types.layouts[layout-1].owner!=owner ||
                   field>=types.layouts[layout-1].fields.len()) { return false; }
                key = types.field_type(owner,layout,field);
                layout = types.inner(layout,field);
            }
        } else if step.kind==4 || step.kind==5 {
            let product = types.shape(key);
            if product>=types.products.len() || !types.products[product].array || types.products[product].fields.len()==0 { return false; }
            if step.kind==4 && (field>=body.locals.len() || crate.hir.integer(body.locals[field].ty)>=12) { return false; }
            key = crate.expressions.copy_name(types.products[product].fields[0].name);
            layout = 0;
        } else { return false; }
        i += 1;
    }
    return expected.len()==0 || (key.equals(expected) && layout==storage);
}

// Moving an entire owner is valid. Moving a field would leave the
// destructor with an incomplete receiver, including in nested products.
pub fn moves(body: Builder, types: Registry, items: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    var i: usize = 0;
    while i<body.blocks.len() {
        let block = body.blocks[i];
        if block.kind==7 && block.op==3 && block.args[0].children.len()!=0 &&
           (body.locals[block.args[0].slot].flags & 3)==0 &&
           !projected(body,block.args[0],types,items,String.new(""),0,true) {
            errors.push(Diagnostic.new("E0392",String.new("cannot move an owned field out of a type with a destructor"),crate.loader.site(block.span)));
            return;
        }
        i += 1;
    }
}

fn projection(body: Builder, path: Node, types: Registry, items: Array<ModuleDecl>): bool {
    return projected(body,path,types,items,String.new(""),0,false);
}

fn operand(body: Builder, value: Node, types: Registry, items: Array<ModuleDecl>): str {
    if value.kind==3 { return ""; }
    if (value.kind!=1 && value.kind!=2) || value.slot>=body.locals.len() { return "invalid MIR successor or operand index"; }
    if value.children.len()!=0 && (value.kind!=2 || !projection(body,value,types,items)) { return "invalid MIR place projection"; }
    return "";
}

fn arity(op: u8, count: usize): bool {
    if op==8 || op==9 || op==10 || op==19 { return true; }
    if op==20 { return count>0; }
    if op==21 { return count<=3; }
    if op==14 { return count==0; }
    if op==6 || op==13 || op==16 { return count==2; }
    return op>0 && op<=18 && count==1;
}

// Raw addresses take a place. Scalar memory operations take values, and
// the access width must follow the pointer type even after MIR rewrites.
fn raw_memory(body: Builder, block: Block, types: Registry, items: Array<ModuleDecl>): str {
    let name = block.name;
    let addr = name.equals(String.new("raw_addr")) || name.equals(String.new("raw_addr_mut"));
    let read = name.equals(String.new("raw_read"));
    let write = name.equals(String.new("raw_write"));
    let offset = name.equals(String.new("raw_add")) || name.equals(String.new("raw_sub"));
    let field = name.equals(String.new("raw_field"));
    if name.equals(String.new("raw_callback_null")) {
        if block.op!=5 || block.target.children.len()!=0 || !crate.io_calls.callback(body.locals[block.target.slot].ty) {
            return "invalid MIR null callback";
        }
        return "";
    }
    if !addr && !read && !write && !offset && !field { return ""; }
    if block.target.children.len()!=0 || ((addr || read || field) != (block.op==5)) { return "invalid MIR raw memory operation"; }
    let dest = body.locals[block.target.slot].ty;
    let first = block.args[0];
    if addr {
        let mutable = name.equals(String.new("raw_addr_mut"));
        if first.kind!=2 || !crate.io_calls.pointer(dest) || mutable!=crate.io_calls.writable(dest) ||
           (mutable && !writable(body,first)) { return "invalid MIR address permission"; }
        let element = crate.io_calls.element(dest);
        if !types.memory_type(element,items) || !projected(body,first,types,items,element,0,false) { return "invalid MIR address type"; }
        return "";
    }
    if first.kind!=1 { return "invalid MIR raw pointer operand"; }
    let ptr = body.locals[first.slot].ty;
    if !crate.io_calls.pointer(ptr) { return "invalid MIR raw pointer operand"; }
    let element = crate.io_calls.element(ptr);
    if !types.memory_type(element,items) || (read && !dest.equals(element)) { return "invalid MIR raw load type"; }
    if field {
        if !types.c_record(element,items) || !crate.io_calls.pointer(dest) ||
           (crate.io_calls.writable(dest) && !crate.io_calls.writable(ptr)) { return "invalid MIR raw field permission"; }
        let record = types.instances[types.find(element)];
        if block.slot>=record.fields.len() || !record.fields[block.slot].name.equals(crate.io_calls.element(dest)) {
            return "invalid MIR raw field index or type";
        }
        return "";
    }
    if read { return ""; }
    let second = block.args[1];
    if second.kind==2 { return "invalid MIR raw memory operand"; }
    let right = if second.kind==3 {crate.expressions.copy_name(second.ty)} else {crate.expressions.copy_name(body.locals[second.slot].ty)};
    if write && (!crate.io_calls.writable(ptr) || !dest.equals(String.new("()")) || !right.equals(element)) { return "invalid MIR raw store"; }
    if offset && (!dest.equals(ptr) || !right.equals(String.new("usize"))) { return "invalid MIR pointer offset"; }
    return "";
}

// Recheck the full operation after rewriting. Invalid combinations must
// never reach LLVM, including on an unreachable branch.
fn atomic_memory(body: Builder, block: Block): str {
    let count = crate.atomics.operands(block.name);
    if count!=block.args.len() || !crate.atomics.valid(block.name,block.slot) {
        return "invalid MIR atomic operation or ordering";
    }
    let target = body.locals[block.target.slot];
    let unit = count==0 || block.name.equals(String.new("atomic_store"));
    if block.target.children.len()!=0 || (target.flags & 3)!=0 || unit!=target.ty.equals(String.new("()")) {
        return "invalid MIR atomic result";
    }
    if count==0 { return ""; }
    let base = block.args[0];
    if base.kind!=1 { return "invalid MIR atomic address"; }
    let address = body.locals[base.slot];
    if (address.flags & 3)!=0 || !crate.io_calls.pointer(address.ty) ||
       (count>1 && !crate.io_calls.writable(address.ty)) { return "invalid MIR atomic address"; }
    let word = crate.io_calls.element(address.ty);
    if !crate.atomics.word(word) || (!unit && !target.ty.equals(word)) { return "invalid MIR atomic width"; }
    var i: usize = 1;
    while i<count {
        let value = block.args[i];
        if (value.kind!=1 && value.kind!=3) ||
           (value.kind==1 && ((body.locals[value.slot].flags & 3)!=0 || !body.locals[value.slot].ty.equals(word))) ||
           (value.kind==3 && !value.ty.equals(word)) { return "invalid MIR atomic input"; }
        i += 1;
    }
    return "";
}

fn operation(body: Builder, block: Block, functions: Array<Node>, types: Registry, items: Array<ModuleDecl>): str {
    if block.target.kind!=2 || block.target.slot>=body.locals.len() { return "invalid MIR destination"; }
    if block.target.children.len()!=0 && !projection(body,block.target,types,items) { return "invalid MIR place projection"; }
    let op = block.op;
    if !arity(op,block.args.len()) { return "invalid MIR operation arguments"; }
    var i: usize = 0;
    while i<block.args.len() {
        let problem = operand(body,block.args[i],types,items);
        if problem!="" { return problem; }
        if (op==2 || op==3 || op==4 || op==11 || op==12 || op==13 || op==17 || op==18 ||
            (op==16 && i==0)) && block.args[i].kind!=2 { return "invalid MIR place projection"; }
        i += 1;
    }
    if op==21 { return atomic_memory(body,block); }
    if (op==5 || op==6) && block.name.len()>=7 && block.name.at(0)==114 {
        return raw_memory(body,block,types,items);
    }
    if op==8 || op==19 {
        if block.slot>=functions.len() {
            if op==19 { return "invalid MIR spawn target"; }
            return "invalid MIR call target";
        }
        if block.args.len()!=functions[block.slot].slot {
            if op==19 { return "invalid MIR spawn ownership or signature"; }
            return "invalid MIR call arity";
        }
    }
    if op==20 && block.name.len()!=0 {
        var targets = crate.flow.Callees.new(block);
        while targets.more {
            let target = targets.next(block);
            if target>=functions.len() || functions[target].slot!=block.args.len()-1 { return "invalid MIR indirect call target"; }
        }
    }
    return "";
}

pub fn problem(body: Builder, functions: Array<Node>, types: Registry, items: Array<ModuleDecl>): str {
    if body.entry>=body.blocks.len() || !local_ids(body.parameters,body.locals.len(),true) { return "invalid MIR entry or local index"; }
    if !cleanup(body) { return "invalid MIR cleanup or effect table"; }
    var i: usize = 0;
    while i<body.blocks.len() {
        let block = body.blocks[i];
        let kind = block.kind;
        if kind>7 || (kind>=3 && block.next>=body.blocks.len()) ||
           ((kind==4 || kind>=6) && block.other>=body.blocks.len()) { return "invalid MIR successor or operand index"; }
        if kind==5 && !local_ids(block.ends,body.locals.len(),false) { return "invalid MIR storage boundary"; }
        if kind==2 || kind==4 || kind==6 {
            let message = operand(body,block.target,types,items);
            if message!="" { return message; }
            if kind==6 && block.target.kind!=2 { return "invalid MIR place projection"; }
        }
        if kind==7 {
            let message = operation(body,block,functions,types,items);
            if message!="" { return message; }
        }
        i += 1;
    }
    return "";
}

pub fn validate(body: Builder, id: usize, functions: Array<Node>, types: Registry, items: Array<ModuleDecl>,
                var errors: Array<Diagnostic>): bool {
    let message = problem(body,functions,types,items);
    if message=="" { return true; }
    errors.push(Diagnostic.new("E0401",String.new(message),crate.loader.site(functions[id].span)));
    return false;
}

// Check the final argument convention using the physical callee entries.
// A provisional source signature can differ after storage feedback.
fn writable(body: Builder, place: Node): bool {
    let flags = body.locals[place.slot].flags;
    let view = place.children.len()!=0 && place.children[0].kind==1;
    if view && (flags & 3)!=2 { return false; }
    if !view && (flags & 4)==0 { return false; }
    var i: usize = 1;
    while i<place.children.len() {
        if place.children[i].kind==1 { return false; }
        i += 1;
    }
    return true;
}

pub fn convention(body: Builder, block: Block, target: Builder): str {
    let offset: usize = if block.op==20 {1} else {0};
    if block.args.len()!=target.parameters.len()+offset { return "invalid MIR call arity"; }
    var i: usize = 0;
    while i<target.parameters.len() {
        let index = target.parameters[i];
        if index>=target.locals.len() { return "invalid MIR callee parameter"; }
        let mode = target.locals[index].flags & 3;
        let arg = block.args[i+offset];
        if block.op==19 && ((mode!=0 && (arg.kind!=2 || arg.children.len()!=1 || arg.children[0].kind!=1 ||
           (body.locals[arg.slot].flags & 3)!=mode)) || (mode==0 && arg.kind==2) ||
           (arg.kind==1 && (body.locals[arg.slot].flags & 3)!=0)) {
            return "invalid MIR spawn ownership or signature";
        }
        if (mode!=0)!=(arg.kind==2) { return "MIR call changes ownership/borrow ABI"; }
        if mode==2 && !writable(body,arg) { return "MIR call upgrades readonly access to mutable"; }
        i += 1;
    }
    return "";
}

pub fn repeated(body: Builder, block: Block, types: Registry, items: Array<ModuleDecl>): bool {
    if block.args.len()<2 || !crate.exits.consumes(block,true) { return false; }
    let offset: usize = if block.op==20 {1} else {0};
    var i = offset;
    while i<block.args.len() {
        let a = block.args[i];
        if a.kind==1 && (body.locals[a.slot].flags & 3)==0 {
            var j = i+1;
            while j<block.args.len() {
                let b = block.args[j];
                if b.kind==1 && a.slot==b.slot && (crate.reachability.properties(body.locals[a.slot].ty,types,items) & 4)!=0 { return true; }
                j += 1;
            }
        }
        i += 1;
    }
    return false;
}

// Inspect the representation at the end of the actual projection. A
// reference parameter is represented by its referent and a separate mode.
pub fn signature(body: Builder, block: Block, target: Builder, types: Registry, items: Array<ModuleDecl>): str {
    let convention_error = convention(body,block,target);
    if convention_error!="" { return convention_error; }
    let offset: usize = if block.op==20 {1} else {0};
    var i: usize = 0;
    while i<target.parameters.len() {
        let expected = target.locals[target.parameters[i]];
        let arg = block.args[i+offset];
        if arg.kind==3 {
            if !arg.ty.equals(expected.ty) { return "MIR call argument type mismatch"; }
        } else if !projected(body,arg,types,items,expected.ty,expected.layout,false) {
            return "MIR call argument type mismatch";
        }
        i += 1;
    }
    if block.op==19 {
        let slot = types.task_index(body.locals[block.target.slot].ty);
        if slot>=types.tasks.len() || !types.tasks[slot].equals(target.result) {
            return "invalid MIR spawn ownership or signature";
        }
    } else if !projected(body,block.target,types,items,target.result,target.layout,false) {
        return "MIR call result type mismatch";
    }
    return "";
}

pub fn indirect(body: Builder, block: Block, types: Registry): str {
    let arg = block.args[0];
    let key = if arg.kind==3 { crate.expressions.copy_name(arg.ty) } else { crate.expressions.copy_name(body.locals[arg.slot].ty) };
    let id = types.callable_index(key);
    if id==types.callables.len() { return "invalid MIR indirect call operand"; }
    let signature = types.callables[id];
    if block.slot>1 || (block.slot!=0)!=((signature.syntax.flags & 2)!=0) {
        return "MIR indirect call effect differs from callable type";
    }
    if signature.fields.len()!=block.args.len() { return "invalid MIR call arity"; }
    if crate.io_calls.callback(key) {
        if block.name.len()!=0 || block.slot!=0 || arg.kind!=1 { return "invalid MIR C callback target"; }
        var i: usize = 1;
        while i<block.args.len() {
            let input = block.args[i];
            let ty = signature.fields[i-1].name;
            if !crate.io_calls.callback_value(ty) || (input.kind!=1 && input.kind!=3) ||
               (input.kind==1 && !body.locals[input.slot].ty.equals(ty)) ||
               (input.kind==3 && !input.ty.equals(ty)) { return "invalid MIR C callback argument"; }
            i += 1;
        }
    }
    if !body.locals[block.target.slot].ty.equals(signature.fields[signature.fields.len()-1].name) {
        return "MIR call result type mismatch";
    }
    return "";
}

pub fn calls(body: Builder, graphs: Array<Builder>, types: Registry, items: Array<ModuleDecl>): str {
    var i: usize = 0;
    while i<body.blocks.len() {
        let block = body.blocks[i];
        if block.kind==7 {
            if repeated(body,block,types,items) { return "MIR operation duplicates an ownership token"; }
            if block.op==20 {
                let indirect_error = indirect(body,block,types);
                if indirect_error!="" { return indirect_error; }
            }
            var targets = crate.flow.Callees.new(block);
            while targets.more {
                let target = targets.next(block);
                if target>=graphs.len() { return "invalid MIR call target"; }
                let error = signature(body,block,graphs[target],types,items);
                if error!="" { return error; }
            }
        }
        i += 1;
    }
    return "";
}
