use crate.ir_format.{fmt1,fmt2,fmt3,fmt4,fmt5};
use core.string.String;
use crate.expressions.copy_name;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.ir_body.{Value,Body};
use crate.ir_types.{slot,physical,width};
use crate.ir_module.Module;
use crate.ir_text.{id,number,decimal,starts,float_text};

pub fn source(f: Builder, arg: Node): String {
    if arg.kind==3 { return copy_name(arg.ty); }
    return copy_name(f.locals[arg.slot].ty);
}

pub fn load_local(var b: Body, var m: Module, f: Builder, index: usize, types: Registry, items: Array<ModuleDecl>): Value {
    let ty = slot(f.locals[index],types,items,m);
    let value = b.load(ty,id("%l",index));
    return Value.new(ty,value);
}

pub fn operand(var b: Body, var m: Module, f: Builder, arg: Node, types: Registry, items: Array<ModuleDecl>): Value {
    if arg.kind==1 { return load_local(b,m,f,arg.slot,types,items); }
    if arg.kind!=3 {
        m.fail("LLVM operand requires non-scalar lowering");
        return Value.new(String.new("i8"),String.new("0"));
    }
    let ty = physical(arg.ty,0,types,items,m);
    if starts(arg.ty,"fn") {
        let target = arg.bits as usize;
        m.pending.push(target);
        if crate.io_calls.callback(arg.ty) {
            return Value.new(ty,fmt1("@~",arg.name));
        }
        return Value.new(ty,id(if m.resumable[target] {"@clust.resume"} else {"@clust.f"},target));
    }
    if arg.ty.equals(String.new("str")) { return Value.new(ty,m.literal(arg.name)); }
    if arg.ty.equals(String.new("char")) {
        let bytes = crate.loader.bytes(arg.name);
        return Value.new(ty,number(crate.source.decode(bytes,0).code as usize));
    }
    if arg.ty.equals(String.new("f32")) || arg.ty.equals(String.new("f64")) {
        return Value.new(ty,float_text(arg.bits as u64,arg.ty.equals(String.new("f32"))));
    }
    return Value.new(ty,decimal(arg.bits));
}

// Return the physical type at the end of the projection and its address.
// Each dynamic index is checked before forming the corresponding GEP.
pub fn place(var b: Body, var m: Module, f: Builder, arg: Node, unwind: usize, types: Registry, items: Array<ModuleDecl>): Value {
    let local = f.locals[arg.slot];
    var key = copy_name(local.ty);
    var layout = local.layout;
    var ptr = id("%l",arg.slot);
    if arg.children.len()==0 && (local.flags & 3)!=0 { return Value.new(String.new("ptr"),ptr); }
    var i: usize = 0;
    while i<arg.children.len() && m.error.len()==0 {
        let step = arg.children[i];
        let field = step.slot;
        if step.kind==1 {
            ptr = b.tmp(fmt1("load ptr, ptr ~",ptr));
            if i!=0 || (local.flags & 3)==0 {
                let target = types.referent(key);
                if target>=types.descriptors.len() { m.fail("unsupported LLVM projection"); break; }
                key = copy_name(types.descriptors[target]);
                layout = 0;
            }
        } else {
            var ty = physical(key,layout,types,items,m);
            let shape = types.shape(key);
            if step.kind==2 || step.kind==3 {
                var offset = if step.kind==3 {field+1} else {field+0};
                if m.tracked(key,layout)!=0 {
                    ptr = b.tmp(fmt1("load ptr, ptr ~",ptr));
                    ty.append(".payload");
                    offset += 1;
                }
                ptr = b.tmp(fmt3("getelementptr ~, ptr ~, i32 0, i32 ~",ty,ptr,number(offset)));
                if shape<types.products.len() {
                    key = copy_name(types.products[shape].fields[field].name);
                    layout = 0;
                } else {
                    let owner = types.find(key);
                    if owner>=types.instances.len() { m.fail("invalid LLVM aggregate field"); break; }
                    key = types.field_type(owner,layout,field);
                    layout = types.inner(layout,field);
                }
            } else {
                if shape>=types.products.len() || !types.products[shape].array { m.fail("unsupported LLVM projection"); break; }
                var index = number(field);
                if step.kind==4 {
                    let dynamic = load_local(b,m,f,field,types,items);
                    if !dynamic.ty.equals(String.new("i64")) { m.fail("unsupported LLVM index width"); break; }
                    index = copy_name(dynamic.text);
                }
                let count = types.products[shape].length;
                let valid = b.tmp(fmt2("icmp ult i64 ~, ~",index,number(count)));
                b.guard(valid,false,"index_ok",unwind);
                ptr = b.tmp(fmt3("getelementptr ~, ptr ~, i64 0, i64 ~",ty,ptr,index));
                key = copy_name(types.products[shape].fields[0].name);
                layout = 0;
            }
        }
        i += 1;
    }
    return Value.new(physical(key,layout,types,items,m),ptr);
}

pub fn aggregate(var b: Body, var m: Module, f: Builder, block: Block, ty: String, types: Registry, items: Array<ModuleDecl>): String {
    var values: Array<Value> = [];
    var result = String.new("zeroinitializer");
    var i: usize = 0;
    let variant = block.slot;
    if block.op==10 {
        result = b.tmp(fmt2("insertvalue ~ zeroinitializer, i32 ~, 0",ty,number(variant)));
    }
    var folded = false;
    while i<block.args.len() {
        let value = operand(b,m,f,block.args[i],types,items);
        if block.op==10 {
            let pair = value.typed();
            result = b.tmp(fmt5("insertvalue ~ ~, ~, ~, ~",ty,result,pair,number(variant+1),number(i)));
        } else {
            if !starts(value.text,"%") { folded = true; }
            values.push(value);
        }
        i += 1;
    }
    if block.op==10 { return result; }
    let array = starts(ty,"[");
    folded = folded && (array || starts(ty,"{"));
    if folded {
        result = String.new(if array {"["} else {"{ "});
        i = 0;
        while i<values.len() {
            if i>0 { result.append(", "); }
            if starts(values[i].text,"%") {
                result.append_string(values[i].ty);
                result.append(" poison");
            } else { result.append_string(values[i].typed()); }
            i += 1;
        }
        result.append(if array {"]"} else {" }"});
    }
    i = 0;
    while i<values.len() {
        if !folded || starts(values[i].text,"%") {
            let pair = values[i].typed();
            result = b.tmp(fmt4("insertvalue ~ ~, ~, ~",ty,result,pair,number(i)));
        }
        i += 1;
    }
    return result;
}
