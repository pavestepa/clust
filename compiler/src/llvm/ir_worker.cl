use crate.ir_format.{fmt1,fmt2,fmt3,fmt4};
// Only a closed, synchronous scalar call graph is transferable. A cycle
// in the callee CFG is the baseline threshold for a worker request.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.ir_body.{Body,Value};
use crate.ir_module.Module;
use crate.ir_text.{id,number};
use crate.ir_types.{physical,reference};
use crate.ir_effects.numeric;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;

fn plain(key: String, types: Registry): bool {
    if key.equals(String.new("str")) || numeric(key,types) { return true; }
    let shape = types.shape(key);
    if shape==types.products.len() || types.products[shape].array { return false; }
    var i: usize = 0;
    while i<types.products[shape].fields.len() {
        if !plain(types.products[shape].fields[i].name,types) { return false; }
        i += 1;
    }
    return true;
}

fn cyclic(f: Builder): bool {
    var edges = crate.calls.Edges.new();
    var i: usize = 0;
    while i<f.blocks.len() {
        let block = f.blocks[i];
        if block.kind>=3 { edges.add(block.next); }
        if block.kind==4 || block.kind>=6 { edges.add(block.other); }
        edges.finish();
        i += 1;
    }
    let reverse = edges.reverse();
    var incoming: Array<usize> = [];
    var work: Array<usize> = [];
    i = 0;
    while i<f.blocks.len() {
        let count = reverse.starts[i+1]-reverse.starts[i];
        if count==0 { work.push(i+0); }
        incoming.push(count);
        i += 1;
    }
    i = 0;
    while i<work.len() {
        let pc = work[i]+0;
        var j = edges.starts[pc]+0;
        while j<edges.starts[pc+1] {
            let t = edges.targets[j];
            let left = incoming[t]-1;
            incoming[t] = left;
            if left==0 { work.push(t+0); }
            j += 1;
        }
        i += 1;
    }
    return work.len()<f.blocks.len();
}

pub fn select(graphs: Array<Builder>, types: Registry, effects: Array<bool>, foreign: Array<bool>,
              views: Array<bool>): Array<bool> {
    var blocked: Array<bool> = [];
    var calls = crate.calls.Edges.new();
    var i: usize = 0;
    while i<graphs.len() {
        let f = graphs[i];
        var safe = !effects[i] && !foreign[i] && !views[i] && plain(f.result,types);
        var j: usize = 0;
        while safe && j<f.locals.len() {
            safe = plain(f.locals[j].ty,types);
            j += 1;
        }
        j = 0;
        while safe && j<f.parameters.len() {
            safe = (f.locals[f.parameters[j]].flags & 3)==0;
            j += 1;
        }
        j = 0;
        while safe && j<f.blocks.len() {
            let block = f.blocks[j];
            if block.kind==7 {
                let op = block.op;
                if op==21 || op==20 || op==16 || (op==5 && (block.name.equals(String.new("io_print")) ||
                    block.name.equals(String.new("io_println")) || block.name.equals(String.new("write_byte")))) { safe = false; }
                if op==8 {
                    if (f.locals[block.target.slot].flags & 3)!=0 { safe = false; }
                    calls.add(block.slot);
                }
            }
            j += 1;
        }
        blocked.push(!safe);
        calls.finish();
        i += 1;
    }
    let callers = calls.reverse();
    callers.propagate(blocked);
    var selected: Array<bool> = [];
    i = 0;
    while i<graphs.len() {
        selected.push(!blocked[i] && cyclic(graphs[i]));
        i += 1;
    }
    return selected;
}

pub fn emit(var b: Body, var m: Module, f: Builder, callee: Builder, block: Block, dest: String,
            unwind: usize, types: Registry, items: Array<ModuleDecl>): bool {
    if !numeric(callee.result,types) || block.target.children.len()!=0 { return false; }
    var i: usize = 0;
    while i<callee.parameters.len() {
        let local = callee.locals[callee.parameters[i]];
        if !numeric(local.ty,types) || reference(local,types)!=0 || block.args[i].kind==2 { return false; }
        i += 1;
    }
    let index = block.slot;
    let ret = physical(callee.result,callee.layout,types,items,m);
    var layout = fmt1("{ ~",ret);
    var values: Array<Value> = [];
    i = 0;
    while i<block.args.len() {
        let v = crate.ir_values.operand(b,m,f,block.args[i],types,items);
        layout.append(", ");
        layout.append_string(v.ty);
        values.push(v);
        i += 1;
    }
    layout.append(", ptr }");
    m.declare(String.new("declare ptr @clust_worker_packet_v1(i64)"));
    let packet = b.tmp(fmt1("call ptr @clust_worker_packet_v1(i64 ptrtoint (ptr getelementptr (~, ptr null, i64 1) to i64))",layout));
    let failed = b.tmp(fmt1("icmp eq ptr ~, null",packet));
    b.guard(failed,true,"work",unwind);
    var thunk = fmt1("define internal i32 @clust.work~(ptr %packet, ptr %fault, ptr %unused, ptr %request) {\nentry:\n",number(index));
    thunk.append_string(fmt2("  %site_slot = getelementptr ~, ptr %packet, i32 0, i32 ~\n",layout,number(values.len()+1)));
    thunk.append("  %restore = icmp eq ptr %fault, null\n  br i1 %restore, label %report, label %run\nreport:\n");
    thunk.append("  %origin = load ptr, ptr %site_slot\n  call void @clust.fault(ptr %origin)\n  ret i32 0\nrun:\n");
    var params = String.new("ptr %fault");
    i = 0;
    while i<values.len() {
        let ty = values[i].ty;
        let field = b.tmp(fmt3("getelementptr ~, ptr ~, i32 0, i32 ~",layout,packet,number(i+1)));
        b.store(ty,values[i].text,field);
        thunk.append_string(fmt3("  %p~ = getelementptr ~, ptr %packet, i32 0, i32 ~\n",number(i),layout,number(i+1)));
        thunk.append_string(fmt3("  %a~ = load ~, ptr %p~\n",number(i),ty,number(i)));
        params.append_string(fmt2(", ~ %a~",ty,number(i)));
        i += 1;
    }
    thunk.append_string(fmt4("  %r = call ~ @clust.f~(~)\n  store ~ %r, ptr %packet\n",ret,number(index),params,ret));
    thunk.append("  %site = load ptr, ptr @clust.fault_site\n  store ptr %site, ptr %site_slot\n  store ptr null, ptr @clust.fault_site\n  ret i32 0\n}\n");
    m.declare(thunk);
    crate.ir_frames.request(b,1,packet);
    crate.ir_frames.request(b,2,id("@clust.work",index));
    crate.ir_frames.request(b,3,dest);
    b.out.append_string(fmt1("  store i64 ptrtoint (ptr getelementptr (~, ptr null, i64 1) to i64), ptr %delay\n",ret));
    crate.ir_frames.pause(b,block.next,unwind,7);
    return true;
}
