use crate.ir_format.{fmt1,fmt2,fmt3};
// Runtime v1 frames store the normal PC, unwind PC and cleanup clock first.
// Locals, owner stamps and staged child results follow in MIR order.
use core.string.String;
use crate.ir_body.{Body,Value};
use crate.ir_module.Module;
use crate.ir_text.{id,number,starts};
use crate.ir_types.{slot,physical};
use crate.ir_values.{place,operand};
use crate.flow.{Builder,Block};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.expressions.copy_name;

pub fn runtime_drop(var m: Module, key: String): usize {
    let found = m.drop_for(key);
    if found!=0 { return found; }
    m.runtime = true;
    let cell = crate.shared_calls.handle(key);
    if !cell {
        m.declare(String.new("declare void @clust_task_drop_v1(ptr)"));
    }
    let index = m.may_fault.len()+m.helpers;
    m.helpers += 1;
    m.drop_keys.push(copy_name(key));
    m.drop_layouts.push(0);
    m.drop_ids.push(index+1);
    let function = String.new(if cell {"clust_shared_drop_v1"} else {"clust_task_drop_v1"});
    m.glue.append_string(fmt2("define internal i8 @clust.f~(ptr %fault, ptr %slot) {\n  call void @~(ptr %slot)\n  ret i8 0\n}\n",number(index),function));
    return index+1;
}

fn commit(b: Body, block: Block): bool {
    return block.kind==7 && block.op==8 && block.target.children.len()==0 && b.drops[block.target.slot]!=0;
}

fn dispatch(var b: Body, f: Builder, index: usize) {
    b.out.append_string(fmt1("  %error_pc = getelementptr %frame~, ptr %frame, i32 0, i32 1\n",number(index)));
    b.out.append("  %pc = load i32, ptr %frame\n  %failed = load i1, ptr %fault\n  %on_fail = load i32, ptr %error_pc\n");
    b.out.append("  %resume_pc = select i1 %failed, i32 %on_fail, i32 %pc\n  switch i32 %resume_pc, label %bad_pc [\n");
    var pass: usize = 0;
    while pass<3 {
        var i: usize = 0;
        while i<f.blocks.len() {
            if pass==0 || (pass==1 && f.blocks[i].kind>=6) || (pass==2 && commit(b,f.blocks[i])) {
                let pc = pass*f.blocks.len()+i;
                b.out.append_string(fmt2("    i32 ~, label %b~\n",number(pc),number(pc)));
            }
            i += 1;
        }
        pass += 1;
    }
    b.out.append("  ]\nbad_pc:\n  unreachable\n");
}

pub fn header(var b: Body, var m: Module, f: Builder, index: usize, root: bool, ret: String,
              types: Registry, items: Array<ModuleDecl>) {
    if root && (f.parameters.len()!=0 || m.views[index]) { m.fail("unsupported root frame ABI"); return; }
    m.runtime = true;
    let runtime = if m.native_io {String.new("clust_runtime_root_v3")} else if m.frames.shared {String.new("clust_runtime_root_v2")} else {String.new("clust_runtime_root_v1")};
    m.declare(fmt1("declare void @~(ptr, ptr, ptr, ptr)",runtime));
    var layout = fmt1("%frame~ = type { i32, i32, i64",number(index));
    var i: usize = 0;
    while i<f.locals.len() {
        let ty = slot(f.locals[i],types,items,m);
        layout.append(", ");
        layout.append_string(ty);
        i += 1;
    }
    i = 0;
    while i<b.drops.len() {
        if b.drops[i]!=0 { layout.append(", i64"); }
        i += 1;
    }
    i = 0;
    while i<b.drops.len() {
        if b.drops[i]!=0 {
            let ty = slot(f.locals[i],types,items,m);
            layout.append(", ");
            layout.append_string(ty);
        }
        i += 1;
    }
    var flags: usize = 3+f.locals.len();
    i = 0;
    while i<b.drops.len() {
        if b.drops[i]!=0 { flags += 2; }
        if b.moved[i]!=0 { layout.append_string(fmt1(", [~ x i8]",number(b.moved[i]))); }
        i += 1;
    }
    let words = if index<m.frames.words.len() {m.frames.words[index]+0} else {0};
    if words!=0 { layout.append_string(fmt1(", [~ x i64]",number(words))); }
    layout.append(" }");
    m.declare(layout);
    if root {
        b.out.append_string(fmt3("define internal ~ @clust.f~(ptr %fault) {\nentry:\n  %frame = alloca %frame~\n",ret,number(index),number(index)));
        b.out.append_string(fmt2("  store %frame~ zeroinitializer, ptr %frame\n  store i32 ~, ptr %frame\n",number(index),number(f.entry)));
        b.out.append_string(fmt2("  %result = alloca ~\n  store ~ zeroinitializer, ptr %result\n",ret,ret));
        b.out.append_string(fmt2("  call void @~(ptr %frame, ptr %fault, ptr %result, ptr @clust.resume~)\n",runtime,number(index)));
        b.out.append_string(fmt2("  %value = load ~, ptr %result\n  ret ~ %value\n}\n",ret,ret));
    }
    b.out.append_string(fmt1("define internal i32 @clust.resume~(ptr %frame, ptr %fault, ptr %result, ptr %delay) {\nentry:\n",number(index)));
    if words!=0 {
        var field = flags+0;
        i = 0;
        while i<b.moved.len() {
            if b.moved[i]!=0 { field += 1; }
            i += 1;
        }
        b.out.append_string(fmt2("  %child.slot = getelementptr %frame~, ptr %frame, i32 0, i32 ~\n",number(index),number(field)));
    }
    crate.ir_weak.receiver(b,m,f,types,items);
    crate.ir_shared.scratch(b,m,f);
    i = 0;
    while i<b.moved.len() {
        if b.moved[i]!=0 {
            b.out.append_string(fmt3("  %moved~ = getelementptr %frame~, ptr %frame, i32 0, i32 ~\n",number(i),number(index),number(flags)));
            flags += 1;
        }
        i += 1;
    }
    if b.resources {
        b.out.append_string(fmt1("  %drop_fault = alloca i1\n  %clock = getelementptr %frame~, ptr %frame, i32 0, i32 2\n",number(index)));
        var field: usize = 3+f.locals.len();
        i = 0;
        while i<b.drops.len() {
            if b.drops[i]!=0 {
                b.out.append_string(fmt3("  %stamp~ = getelementptr %frame~, ptr %frame, i32 0, i32 ~\n",number(i),number(index),number(field)));
                field += 1;
            }
            i += 1;
        }
    }
    i = 0;
    while i<f.locals.len() {
        b.out.append_string(fmt3("  %l~ = getelementptr %frame~, ptr %frame, i32 0, i32 ~\n",number(i),number(index),number(i+3)));
        i += 1;
    }
    dispatch(b,f,index);
}

fn staging(var b: Body, local: usize): String {
    var field: usize = 3+b.drops.len();
    var i: usize = 0;
    while i<b.drops.len() {
        if b.drops[i]!=0 {
            field += 1;
            if i<local { field += 1; }
        }
        i += 1;
    }
    let index = b.frame-1;
    return b.tmp(fmt2("getelementptr %frame~, ptr %frame, i32 0, i32 ~",number(index),number(field)));
}

pub fn commits(var b: Body, var m: Module, f: Builder, types: Registry, items: Array<ModuleDecl>) {
    var i: usize = 0;
    while i<f.blocks.len() {
        let block = f.blocks[i];
        if commit(b,block) {
            let local = block.target.slot;
            let ty = slot(f.locals[local],types,items,m);
            b.out.append_string(fmt1("b~:\n",number(2*f.blocks.len()+i)));
            let storage = staging(b,local);
            let value = b.load(ty,storage);
            crate.ir_cleanup.replace(b,local,ty,value,true,f.blocks.len()+i);
            b.store(ty,value,id("%l",local));
            b.jump(block.next);
        }
        i += 1;
    }
}

pub fn request(var b: Body, index: usize, value: String) {
    let ptr = b.tmp(fmt1("getelementptr { i64,ptr,ptr,ptr }, ptr %delay, i32 0, i32 ~",number(index)));
    b.store(String.new("ptr"),value,ptr);
}

pub fn pause(var b: Body, next: usize, unwind: usize, status: usize) {
    b.out.append_string(fmt3("  store i32 ~, ptr %frame\n  store i32 ~, ptr %error_pc\n  ret i32 ~\n",number(next),number(unwind),number(status)));
}

fn child(var b: Body, var m: Module, f: Builder, callee: Builder, block: Block, dest: String,
         pc: usize, unwind: usize, types: Registry, items: Array<ModuleDecl>) {
    let index = block.slot;
    let spawn = block.op==19;
    var ptr = copy_name(dest);
    var next = block.next+0;
    if commit(b,block) {
        ptr = staging(b,block.target.slot);
        next = 2*f.blocks.len()+pc;
    }
    var values: Array<Value> = [];
    var i: usize = 0;
    while i<block.args.len() {
        let arg = block.args[i];
        if arg.kind==2 {
            let at = place(b,m,f,arg,unwind,types,items);
            values.push(Value.new(String.new("ptr"),copy_name(at.text)));
        } else { values.push(operand(b,m,f,arg,types,items)); }
        i += 1;
    }
    let embedded = !spawn && f.blocks[pc].op==8 && m.frames.shared && m.frames.targets[index]!=0;
    var frame = String.new("%child.slot");
    if embedded {
        b.out.append_string(fmt1("  store %frame~ zeroinitializer, ptr %child.slot\n",number(index)));
    } else {
        m.declare(String.new("declare ptr @calloc(i64, i64)"));
        let size = b.tmp(fmt1("ptrtoint ptr getelementptr (%frame~, ptr null, i64 1) to i64",number(index)));
        frame = b.tmp(fmt1("call ptr @calloc(i64 1, i64 ~)",size));
        let failed = b.tmp(fmt1("icmp eq ptr ~, null",frame));
        b.guard(failed,true,"child",unwind);
    }
    b.out.append_string(fmt2("  store i32 ~, ptr ~\n",number(callee.entry),frame));
    if spawn { crate.ir_cleanup.initialize(b,block.target.slot); }
    crate.ir_cleanup.consumed(b,block);
    var clock: usize = 0;
    i = 0;
    while i<values.len() {
        let p = callee.parameters[i];
        let field = b.tmp(fmt3("getelementptr %frame~, ptr ~, i32 0, i32 ~",number(index),frame,number(3+p)));
        b.store(values[i].ty,values[i].text,field);
        if (callee.locals[p].flags & 3)==0 && m.drop_for(callee.locals[p].ty)!=0 {
            var stamp: usize = 3+callee.locals.len();
            var j: usize = 0;
            while j<p {
                if (callee.locals[j].flags & 3)==0 && m.drop_for(callee.locals[j].ty)!=0 { stamp += 1; }
                j += 1;
            }
            clock += 1;
            let at = b.tmp(fmt3("getelementptr %frame~, ptr ~, i32 0, i32 ~",number(index),frame,number(stamp)));
            b.store(String.new("i64"),number(clock),at);
        }
        i += 1;
    }
    let stamp = b.tmp(fmt2("getelementptr %frame~, ptr ~, i32 0, i32 2",number(index),frame));
    b.store(String.new("i64"),number(clock),stamp);
    request(b,1,frame);
    request(b,2,id("@clust.resume",index));
    request(b,3,ptr);
    if spawn {
        let result = physical(callee.result,callee.layout,types,items,m);
        b.out.append_string(fmt1("  store i64 ptrtoint (ptr getelementptr (~, ptr null, i64 1) to i64), ptr %delay\n",result));
    }
    pause(b,next,unwind,if spawn {4} else if embedded {8} else {3});
}

// Follow the task through staging moves. At most one of its owner stamps
// is live at a time. On failure cancel and wait for every such child before
// entering the original cleanup order. A consumed stamp stays clear when
// the scheduler resumes the same cleanup block.
pub fn drain_linked(var b: Body, f: Builder, pc: usize) {
    var slots: Array<usize> = [];
    var i: usize = 0;
    while i<f.blocks.len() {
        let block = f.blocks[i];
        if block.kind==7 && block.op==19 {
            var j: usize = 0;
            while j<block.args.len() {
                if block.args[j].kind==2 { slots.push(block.target.slot); break; }
                j += 1;
            }
        }
        i += 1;
    }
    var previous: usize = 0;
    while previous<slots.len() {
        previous = slots.len();
        i = 0;
        while i<f.blocks.len() {
            let block = f.blocks[i];
            if block.kind==7 && block.target.children.len()==0 && block.args.len()==1 &&
               ((block.op==1 && block.args[0].kind==1) ||
                (block.op==3 && block.args[0].kind==2 && block.args[0].children.len()==0)) &&
               crate.provenance.contains(slots,block.args[0].slot) &&
               !crate.provenance.contains(slots,block.target.slot) { slots.push(block.target.slot); }
            i += 1;
        }
    }
    i = 0;
    while i<slots.len() {
        let local = number(slots[i]);
        let stamp = b.tmp(fmt1("load i64, ptr %stamp~",local));
        let live = b.tmp(fmt1("icmp ne i64 ~, 0",stamp));
        let n = number(b.serial);
        b.out.append_string(fmt3("  br i1 ~, label %drain~, label %drained~\n",live,n,n));
        b.out.append_string(fmt2("drain~:\n  store i64 0, ptr %stamp~\n",n,local));
        let handle = b.tmp(fmt1("load ptr, ptr %l~",local));
        request(b,1,handle);
        b.out.append("  store i1 true, ptr %fault\n");
        pause(b,pc,pc,6);
        b.out.append_string(fmt1("drained~:\n",n));
        i += 1;
    }
}

// A v3 operation is an owned, resumable child. The runtime snapshots both
// arguments before the current resume returns, including write payloads.
// Only the destination is retained and it lives in the pinned caller frame.
fn io_argument(var b: Body, value: Value): String {
    let at = b.tmp(fmt1("alloca ~",value.ty));
    b.store(value.ty,value.text,at);
    return at;
}

fn io_child(var b: Body, var m: Module, f: Builder, block: Block, dest: String,
            unwind: usize, types: Registry, items: Array<ModuleDecl>) {
    let name = block.name;
    var op: usize = 0;
    if name.equals(String.new("socket_read_block")) { op = 0; }
    else if name.equals(String.new("socket_write_block")) { op = 1; }
    else if name.equals(String.new("file_read_block")) { op = 2; }
    else if name.equals(String.new("file_write_block")) { op = 3; }
    else if name.equals(String.new("tcp_listen")) { op = 4; }
    else if name.equals(String.new("tcp_accept")) { op = 6; }
    else if name.equals(String.new("tcp_connect")) { op = 7; }
    else { m.fail("unsupported native I/O operation"); return; }
    let first = operand(b,m,f,block.args[0],types,items);
    let left = io_argument(b,first);
    var right = String.new("null");
    if op!=6 {
        let second = operand(b,m,f,block.args[1],types,items);
        right = io_argument(b,second);
    }
    m.declare(String.new("declare ptr @clust_io_frame_v3(i32, ptr, ptr)"));
    m.declare(String.new("declare i32 @clust_io_resume_v3(ptr, ptr, ptr, ptr)"));
    let frame = b.tmp(fmt3("call ptr @clust_io_frame_v3(i32 ~, ptr ~, ptr ~)",number(op),left,right));
    let failed = b.tmp(fmt1("icmp eq ptr ~, null",frame));
    b.guard(failed,true,"io",unwind);
    request(b,1,frame);
    request(b,2,String.new("@clust_io_resume_v3"));
    request(b,3,dest);
    pause(b,block.next,unwind,3);
}

pub fn suspend_call(var b: Body, var m: Module, graphs: Array<Builder>, effects: Array<bool>, pc: usize,
                    dest: String, types: Registry, items: Array<ModuleDecl>): bool {
    let f = graphs[b.frame-1];
    let block = f.blocks[pc];
    let unwind = f.blocks.len()+pc;
    if block.op==8 || block.op==19 {
        let target = block.slot;
        if !effects[target] && block.op==8 {
            if m.workers[target] { return crate.ir_worker.emit(b,m,f,graphs[target],block,dest,unwind,types,items); }
            return false;
        }
        if block.op==19 && (!effects[target] || block.target.children.len()!=0) {
            m.fail("unsupported native spawn signature");
            return true;
        }
        if block.op==19 && m.views[target] { m.fail("a spawned task cannot return a caller reference"); return true; }
        child(b,m,f,graphs[target],block,dest,pc,unwind,types,items);
        return true;
    }
    if block.op==20 { return indirect(b,m,graphs,effects,pc,dest,types,items); }
    if !crate.flow.waits(block) { return false; }
    let kind = block.name;
    if kind.equals(String.new("task_sleep")) || kind.equals(String.new("task_yield")) {
        let sleep = kind.equals(String.new("task_sleep"));
        if sleep {
            let ms = operand(b,m,f,block.args[0],types,items);
            if !ms.ty.equals(String.new("i64")) { m.fail("invalid native timer duration"); return true; }
            b.out.append_string(fmt1("  store i64 ~, ptr %delay\n",ms.text));
        }
        b.out.append_string(fmt1("  store i8 0, ptr ~\n",dest));
        pause(b,block.next,unwind,if sleep {2} else {1});
    } else if kind.equals(String.new("task_join")) || kind.equals(String.new("task_cancel")) {
        let handle = operand(b,m,f,block.args[0],types,items);
        crate.ir_cleanup.consumed(b,block);
        let cancel = kind.equals(String.new("task_cancel"));
        if cancel { b.out.append_string(fmt1("  store i8 0, ptr ~\n",dest)); }
        request(b,1,handle.text);
        request(b,3,dest);
        pause(b,block.next,unwind,if cancel {6} else {5});
    } else if m.native_io { io_child(b,m,f,block,dest,unwind,types,items); }
    else { m.fail("child suspension requires a nested continuation frame"); }
    return true;
}

// An async callable can select both synchronous and resumable targets.
// Test the actual function address and pass only its user arguments.
fn plain_result(key: String, types: Registry, items: Array<ModuleDecl>): bool {
    if starts(key,"view<") || key.equals(String.new("str")) || crate.ir_effects.numeric(key,types) { return true; }
    let shape = types.shape(key);
    let owner = types.find(key);
    var i: usize = 0;
    if shape<types.products.len() {
        while i<types.products[shape].fields.len() {
            if !plain_result(types.products[shape].fields[i].name,types,items) { return false; }
            i += 1;
        }
    } else if owner<types.instances.len() && items[types.instances[owner].declaration].node_tag==10 {
        while i<types.instances[owner].fields.len() {
            if !plain_result(types.instances[owner].fields[i].name,types,items) { return false; }
            i += 1;
        }
    } else { return false; }
    return true;
}

fn indirect(var b: Body, var m: Module, graphs: Array<Builder>, effects: Array<bool>, pc: usize, dest: String,
            types: Registry, items: Array<ModuleDecl>): bool {
    let f = graphs[b.frame-1];
    let block = f.blocks[pc];
    var targets = crate.flow.Callees.new(block);
    var waits = block.slot!=0;
    while targets.more {
        let i = targets.next(block);
        if effects[i] { waits = true; }
    }
    if !waits { return false; }
    var selected = crate.flow.Callees.new(block);
    if !selected.more { m.fail("missing indirect continuation targets"); return true; }
    let address = operand(b,m,f,block.args[0],types,items);
    let unwind = f.blocks.len()+pc;
    while selected.more {
        let i = selected.next(block);
        let callee = graphs[i];
        if m.views[i] || !plain_result(callee.result,types,items) {
            m.fail("indirect continuation result needs managed storage");
            return true;
        }
        m.pending.push(i+0);
        let symbol = id(if effects[i] {"@clust.resume"} else {"@clust.f"},i);
        let same = b.tmp(fmt2("icmp eq ptr ~, ~",address.text,symbol));
        let label = b.serial+0;
        b.branch(same,id("target",label),id("other",label));
        b.out.append_string(fmt1("target~:\n",number(label)));
        var direct = Block.new(block.span);
        direct.kind = 7;
        direct.op = 8;
        direct.slot = i;
        direct.target = crate.hir.copy_place(block.target);
        direct.next = block.next;
        direct.other = block.other;
        var j: usize = 1;
        while j<block.args.len() {
            direct.args.push(crate.hir.copy_place(block.args[j]));
            j += 1;
        }
        if effects[i] { child(b,m,f,callee,direct,dest,pc,unwind,types,items); }
        else {
            let ty = physical(callee.result,callee.layout,types,items,m);
            let value = crate.ir_expr.operation(b,m,f,direct,ty,unwind,types,items);
            b.store(ty,value,dest);
            b.jump(block.next);
        }
        b.out.append_string(fmt1("other~:\n",number(label)));
    }
    b.out.append("  unreachable\n");
    return true;
}
