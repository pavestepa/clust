use crate.ir_format.{fmt1,fmt2,fmt4,fmt5};
// An observed owner moves as a stable payload pointer. The registry tracks
// only live payloads and validates the token generation before dereference.
use core.string.String;
use crate.ir_text.{id,number,starts};
use crate.ir_module.Module;
use crate.ir_body.{Body,Value};
use crate.ir_types.physical;
use crate.flow.{Builder,Block};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.expressions.copy_name;

pub fn discover(var m: Module, graphs: Array<Builder>) {
    var i: usize = 0;
    while i<graphs.len() {
        let f = graphs[i];
        var j: usize = 0;
        while j<f.blocks.len() {
            let block = f.blocks[j];
            if block.kind==7 && block.op==5 && block.name.equals(String.new("weak_identity")) && block.args[0].kind==2 {
                let local = f.locals[block.args[0].slot];
                if m.tracked(local.ty,local.layout)==0 {
                    m.weak_keys.push(copy_name(local.ty));
                    m.weak_layouts.push(local.layout+0);
                    m.weak_done.push(false);
                }
            }
            j += 1;
        }
        i += 1;
    }
    m.helpers = m.weak_keys.len();
    if m.helpers!=0 { m.body.append_string(crate.ir_runtime.registry()); }
}

pub fn receiver(var b: Body, f: Builder) {
    var i: usize = 0;
    while i<f.blocks.len() {
        let block = f.blocks[i];
        if block.kind==7 && block.op==6 && block.name.equals(String.new("weak_access")) {
            b.out.append("  %weak_receiver = alloca ptr\n");
            return;
        }
        i += 1;
    }
}

pub fn declare(var m: Module, key: String, layout: usize, types: Registry, items: Array<ModuleDecl>) {
    let owner = types.find(key);
    let target = m.tracked(key,layout);
    if target==0 || owner>=types.instances.len() || m.weak_done[target-1] { return; }
    m.weak_done[target-1] = true;
    if starts(key,"$poly$") { m.fail("native weak identity requires a concrete class target"); return; }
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
        crate.ir_composite.fields(glue,payload,drops,0,m.may_fault.len()+m.weak_keys.len(),true,1,false);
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

pub fn complete(var b: Body, ty: String, value: String) {
    let object = b.extract(ty,value,0);
    let phase = b.tmp(fmt1("getelementptr %weak.header, ptr ~, i32 0, i32 2",object));
    b.out.append_string(fmt1("  store i8 1, ptr ~\n",phase));
}

pub fn token(var b: Body, slot: String): String {
    let object = b.load(String.new("ptr"),slot);
    return b.tmp(fmt1("call { i64, i64 } @clust.weak.token(ptr ~)",object));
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
    b.out.append_string(fmt5("  br i1 ~, label %access~, label %expired~\naccess~:\n  store ptr ~, ptr %weak_receiver\n",live,number(n),number(n),number(n),object));
    let value = b.tmp(fmt2("call ~ ~(ptr %fault, ptr %weak_receiver)",scalar,callback.text));
    let failed = b.tmp(String.new("load i1, ptr %fault"));
    b.out.append_string(fmt4("  br i1 ~, label %b~, label %some~\nsome~:\n",failed,number(unwind),number(n),number(n)));
    let tag = b.tmp(fmt1("insertvalue ~ zeroinitializer, i32 1, 0",result));
    let some = b.tmp(fmt4("insertvalue ~ ~, ~ ~, 2, 0",result,tag,scalar,value));
    b.out.append_string(fmt4("  br label %option~\nexpired~:\n  br label %option~\noption~:\n",number(n),number(n),number(n),number(n)));
    return b.tmp(fmt4("phi ~ \x5B~, %some~], [zeroinitializer, %expired~]",result,some,number(n),number(n)));
}
