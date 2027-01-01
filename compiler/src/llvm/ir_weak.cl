use crate.ir_format.{fmt1,fmt2,fmt3,fmt4,fmt5};
// An observed owner moves as a stable payload pointer. The registry tracks
// only live payloads and validates the token generation before dereference.
use core.string.String;
use crate.ir_text.{id,number};
use crate.ir_module.Module;
use crate.ir_body.{Body,Value};
use crate.ir_types.physical;
use crate.flow.{Builder,Block};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.expressions.copy_name;

// A family is a generated class containing an enum of concrete classes.
// Observer tokens identify the active payload even through a borrowed case.
fn cases(key: String, types: Registry): usize {
    return types.find(types.instances[types.find(key)].fields[0].name);
}

fn member_type(sum: usize, layout: usize, variant: usize, types: Registry): String {
    let shape = types.shape(types.field_type(sum,layout,variant));
    return copy_name(types.products[shape].fields[0].name);
}

fn observe(var m: Module, key: String, layout: usize, types: Registry) {
    if crate.poly_types.polymorphic(key) {
        m.observers.families = true;
        let sum = cases(key,types);
        var i: usize = 0;
        while i<types.instances[sum].fields.len() {
            let child = member_type(sum,0,i,types);
            if !crate.poly_types.polymorphic(child) { observe(m,child,0,types); }
            i += 1;
        }
    } else if m.tracked(key,layout)==0 {
        m.observers.keys.push(copy_name(key));
        m.observers.layouts.push(layout);
        m.observers.done.push(false);
    }
}

fn callback_type(f: Builder, block: Block, types: Registry): String {
    let signature = types.callable_index(f.locals[block.args[1].slot].ty);
    return copy_name(types.callables[signature].fields[0].name);
}

pub fn discover(var m: Module, graphs: Array<Builder>, types: Registry) {
    var i: usize = 0;
    while i<graphs.len() {
        let f = graphs[i];
        var j: usize = 0;
        while j<f.blocks.len() {
            let block = f.blocks[j];
            if block.kind==7 && block.op==5 && block.name.equals(String.new("weak_identity")) && block.args[0].kind==2 {
                let local = f.locals[block.args[0].slot];
                observe(m,local.ty,local.layout,types);
            } else if block.kind==7 && block.op==6 && block.name.equals(String.new("weak_access")) {
                let key = callback_type(f,block,types);
                if crate.poly_types.polymorphic(key) { observe(m,key,0,types); }
            }
            j += 1;
        }
        i += 1;
    }
    m.helpers = m.observers.keys.len();
    if m.helpers!=0 { m.body.append_string(crate.ir_runtime.registry(m.observers.families)); }
}

fn receiver_name(key: String, types: Registry): String {
    if crate.poly_types.polymorphic(key) { return id("%weak_family",types.find(key)); }
    return String.new("%weak_receiver");
}

pub fn receiver(var b: Body, var m: Module, f: Builder, types: Registry, items: Array<ModuleDecl>) {
    var emitted: Array<String> = [];
    var i: usize = 0;
    while i<f.blocks.len() {
        let block = f.blocks[i];
        if block.kind==7 && block.op==6 && block.name.equals(String.new("weak_access")) {
            let key = callback_type(f,block,types);
            let name = receiver_name(key,types);
            if !crate.loader.contains(emitted,name) {
                var ty = String.new("ptr");
                if crate.poly_types.polymorphic(key) {
                    crate.ir_types.declare(key,0,types,items,m);
                    ty = physical(key,0,types,items,m);
                }
                b.out.append_string(fmt2("  ~ = alloca ~\n",name,ty));
                emitted.push(name);
            }
        }
        i += 1;
    }
}

pub fn declare(var m: Module, key: String, layout: usize, types: Registry, items: Array<ModuleDecl>) {
    let owner = types.find(key);
    let target = m.tracked(key,layout);
    if target==0 || owner>=types.instances.len() || m.observers.done[target-1] { return; }
    m.observers.done[target-1] = true;
    if types.instances[owner].ty.copyable { m.fail("weak owner requires native identity"); return; }
    let ty = crate.ir_names.symbol(owner,layout,types,items);
    let payload = fmt1("~.payload",ty);
    var fields = fmt1("~ = type { %weak.header",payload);
    var drops: Array<usize> = [];
    var any = false;
    var i: usize = 0;
    while i<types.instances[owner].fields.len() {
        let part = types.field_type(owner,layout,i);
        let nested = types.inner(layout,i);
        crate.ir_types.declare(part,nested,types,items,m);
        let field = physical(part,nested,types,items,m);
        fields.append(", ");
        fields.append_string(field);
        let drop_id = crate.ir_composite.resolve(m,part,nested,types,items);
        if drop_id!=0 { any = true; }
        drops.push(drop_id);
        i += 1;
    }
    var release = String.new("");
    if any {
        if i>64 { m.fail("a class with more than 64 fields needs a wider liveness mask"); return; }
        fields.append(", i64");
        let index = m.may_fault.len()+m.helpers;
        m.helpers += 1;
        var glue = crate.ir_glue.begin(index,false);
        crate.ir_composite.fields(glue,payload,drops,0,m.may_fault.len()+m.observers.keys.len(),true,1,false);
        crate.ir_glue.finish(glue);
        m.glue.append_string(glue);
        release = fmt1("  call i8 @clust.f~(ptr %fault, ptr %object)\n",number(index));
    }
    fields.append(" }");
    m.declare(fields);
    m.declare(fmt1("~ = type { ptr }",ty));
    m.declare(String.new("declare ptr @calloc(i64, i64)"));
    m.declare(String.new("declare void @free(ptr)"));
    let index = m.may_fault.len()+target-1;
    m.body.append_string(fmt1("define internal i8 @clust.f~(ptr %fault, ptr %self) {\n  %object = load ptr, ptr %self\n",number(index)));
    m.body.append("  %phasep = getelementptr %weak.header, ptr %object, i32 0, i32 2\n  %phase = load i8, ptr %phasep\n");
    m.body.append("  store i8 2, ptr %phasep\n  call void @clust.weak.unlink(ptr %object)\n");
    let own = m.layout_drop(key,layout);
    if own!=0 {
        m.body.append("  %ready = icmp eq i8 %phase, 1\n  br i1 %ready, label %drop, label %release\ndrop:\n");
        m.body.append_string(fmt1("  call i8 @clust.f~(ptr %fault, ptr %self)\n  br label %release\nrelease:\n",number(own-1)));
    }
    m.body.append_string(release);
    m.body.append("  %kindp = getelementptr %weak.header, ptr %object, i32 0, i32 3\n  %kind = load i8, ptr %kindp\n");
    m.body.append("  %owned = icmp eq i8 %kind, 0\n  br i1 %owned, label %deallocate, label %done\ndeallocate:\n");
    m.body.append("  call void @free(ptr %object)\n  br label %done\ndone:\n  ret i8 0\n}\n");
}

pub fn allocate(var b: Body, var m: Module, ty: String, unwind: usize, pc: usize): String {
    if crate.provenance.contains(b.identities,pc) {
        let address = id("%puro.identity",pc);
        b.out.append_string(fmt2("  store ~.payload zeroinitializer, ptr ~\n",ty,address));
        let tag = b.tmp(fmt1("getelementptr %weak.header, ptr ~, i32 0, i32 3",address));
        b.out.append_string(fmt1("  store i8 1, ptr ~\n",tag));
        return b.tmp(fmt2("insertvalue ~ zeroinitializer, ptr ~, 0",ty,address));
    }
    m.declare(String.new("declare ptr @calloc(i64, i64)"));
    let size = b.tmp(fmt1("ptrtoint ptr getelementptr (~.payload, ptr null, i64 1) to i64",ty));
    let object = b.tmp(fmt1("call ptr @calloc(i64 1, i64 ~)",size));
    let null = b.tmp(fmt1("icmp eq ptr ~, null",object));
    b.guard(null,true,"allocated",unwind);
    return b.tmp(fmt2("insertvalue ~ zeroinitializer, ptr ~, 0",ty,object));
}

pub fn complete(var b: Body, ty: String, value: String, concrete: usize) {
    let object = b.extract(ty,value,0);
    if concrete!=0 {
        let kind = b.tmp(fmt1("getelementptr %weak.header, ptr ~, i32 0, i32 4",object));
        b.store(String.new("i32"),number(concrete),kind);
    }
    let phase = b.tmp(fmt1("getelementptr %weak.header, ptr ~, i32 0, i32 2",object));
    b.out.append_string(fmt1("  store i8 1, ptr ~\n",phase));
}

// Follow only the active alternative. A stored view needs one extra load.
// Nested family values can occur in a hierarchy with more than two levels.
pub fn identity(var b: Body, var m: Module, key: String, layout: usize, slot: String,
                types: Registry, items: Array<ModuleDecl>): String {
    if !crate.poly_types.polymorphic(key) {
        if m.tracked(key,layout)!=0 { return b.load(String.new("ptr"),slot); }
        return copy_name(slot);
    }
    let ty = physical(key,layout,types,items,m);
    let tag = b.load(String.new("i32"),slot);
    let end = id("identity_end",b.serial);
    let sum = cases(key,types);
    let variants = types.inner(layout,0);
    var phi = String.new("phi ptr ");
    var i: usize = 0;
    while i<types.instances[sum].fields.len() {
        let test = b.tmp(fmt2("icmp eq i32 ~, ~",tag,number(i)));
        let arm = id("identity_arm",b.serial);
        let next = id("identity_next",b.serial);
        b.branch(test,arm,next);
        b.out.append_string(fmt1("~:\n",arm));
        var address = b.tmp(fmt3("getelementptr ~, ptr ~, i32 0, i32 0, i32 ~, i32 0",ty,slot,number(i+1)));
        let actual = member_type(sum,variants,i,types);
        if types.referent(actual)<types.descriptors.len() { address = b.load(String.new("ptr"),address); }
        let child = member_type(sum,0,i,types);
        let object = identity(b,m,child,0,address,types,items);
        let done = id("identity_value",b.serial);
        b.out.append_string(fmt4("  br label %~\n~:\n  br label %~\n~:\n",done,done,end,next));
        if i!=0 { phi.append(", "); }
        phi.append_string(fmt2("[~, %~]",object,done));
        i += 1;
    }
    b.out.append_string(fmt1("  unreachable\n~:\n",end));
    return b.tmp(phi);
}

pub fn token(var b: Body, var m: Module, f: Builder, block: Block, slot: String, types: Registry, items: Array<ModuleDecl>): String {
    let local = f.locals[block.args[0].slot];
    let object = identity(b,m,local.ty,local.layout,slot,types,items);
    return b.tmp(fmt1("call { i64, i64 } @clust.weak.token(ptr ~)",object));
}

// Rebuild a scoped base receiver for dispatch. Its active case is a handle
// to the same live payload. The scratch receiver has no cleanup obligation.
fn dispatch(var b: Body, var m: Module, key: String, object: String, types: Registry, items: Array<ModuleDecl>, unwind: usize) {
    if !crate.poly_types.polymorphic(key) {
        b.store(String.new("ptr"),object,String.new("%weak_receiver"));
        return;
    }
    let ty = physical(key,0,types,items,m);
    let sum = cases(key,types);
    let receiver = receiver_name(key,types);
    let address = b.tmp(fmt1("getelementptr %weak.header, ptr ~, i32 0, i32 4",object));
    let kind = b.load(String.new("i32"),address);
    let end = id("weak_dispatch",b.serial);
    var i: usize = 0;
    while i<types.instances[sum].fields.len() {
        let child = member_type(sum,0,i,types);
        let target = m.tracked(child,0);
        if target!=0 {
            let test = b.tmp(fmt2("icmp eq i32 ~, ~",kind,number(target)));
            let arm = id("weak_case",b.serial);
            let next = id("weak_next",b.serial);
            b.branch(test,arm,next);
            b.out.append_string(fmt1("~:\n",arm));
            b.store(ty,String.new("zeroinitializer"),receiver);
            b.store(String.new("i32"),number(i),receiver);
            let field = b.tmp(fmt3("getelementptr ~, ptr ~, i32 0, i32 0, i32 ~, i32 0",ty,receiver,number(i+1)));
            b.store(String.new("ptr"),object,field);
            b.out.append_string(fmt2("  br label %~\n~:\n",end,next));
        }
        i += 1;
    }
    b.jump(unwind);
    b.out.append_string(fmt1("~:\n",end));
}

pub fn alive(var b: Body, value: String): String {
    let object = b.tmp(fmt1("call ptr @clust.weak.lookup({ i64, i64 } ~)",value));
    return b.tmp(fmt1("icmp ne ptr ~, null",object));
}

pub fn access(var b: Body, var m: Module, f: Builder, block: Block, token: Value, callback: Value, result: String, unwind: usize,
              types: Registry, items: Array<ModuleDecl>): String {
    if block.args[1].kind!=1 { m.fail("expected checked weak callback"); return String.new(""); }
    let owner = types.find(f.locals[block.target.slot].ty);
    if owner==types.instances.len() || types.instances[owner].fields.len()!=2 { m.fail("invalid weak callback"); return String.new(""); }
    let shape = types.shape(types.instances[owner].fields[1].name);
    if shape==types.products.len() || types.products[shape].fields.len()!=1 { m.fail("invalid weak callback"); return String.new(""); }
    let scalar = physical(types.products[shape].fields[0].name,0,types,items,m);
    let object = b.tmp(fmt1("call ptr @clust.weak.lookup({ i64, i64 } ~)",token.text));
    let live = b.tmp(fmt1("icmp ne ptr ~, null",object));
    let n = b.serial;
    b.out.append_string(fmt4("  br i1 ~, label %access~, label %expired~\naccess~:\n",live,number(n),number(n),number(n)));
    let key = callback_type(f,block,types);
    dispatch(b,m,key,object,types,items,unwind);
    let value = b.tmp(fmt3("call ~ ~(ptr %fault, ptr ~)",scalar,callback.text,receiver_name(key,types)));
    let failed = b.tmp(String.new("load i1, ptr %fault"));
    b.out.append_string(fmt4("  br i1 ~, label %b~, label %some~\nsome~:\n",failed,number(unwind),number(n),number(n)));
    let tag = b.tmp(fmt1("insertvalue ~ zeroinitializer, i32 1, 0",result));
    let some = b.tmp(fmt4("insertvalue ~ ~, ~ ~, 2, 0",result,tag,scalar,value));
    b.out.append_string(fmt4("  br label %option~\nexpired~:\n  br label %option~\noption~:\n",number(n),number(n),number(n),number(n)));
    return b.tmp(fmt4("phi ~ \x5B~, %some~], [zeroinitializer, %expired~]",result,some,number(n),number(n)));
}
