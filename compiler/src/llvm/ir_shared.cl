use crate.ir_format.{fmt1,fmt2,fmt5};
// Runtime v1 exchanges scalar lanes, so tuple padding is never observed.
use core.string.String;
use crate.ir_body.{Body,Value};
use crate.ir_module.Module;
use crate.ir_text.{id,number};
use crate.ir_types.physical;
use crate.flow.{Builder,Block};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.expressions.copy_name;

pub fn scratch(var b: Body, var m: Module, f: Builder) {
    var words: usize = 0;
    var i: usize = 0;
    while i<f.locals.len() {
        let key = f.locals[i].ty;
        if crate.shared_calls.handle(key) {
            var n: usize = 0;
            var j: usize = 8;
            while j<key.len() {
                if key.at(j)==36 { n += 1; }
                j += 1;
            }
            if n==0 { n = 2; }
            if n>words { words = n; }
        }
        i += 1;
    }
    if words!=0 {
        m.runtime = true;
        m.declare(String.new("declare ptr @clust_shared_new_v1(ptr, i64)\ndeclare void @clust_shared_load_v1(ptr,ptr,i64)\ndeclare i8 @clust_shared_commit_v1(ptr,ptr,i64)\ndeclare void @clust_shared_retain_v1(ptr)\ndeclare void @clust_shared_drop_v1(ptr)"));
        b.out.append_string(fmt1("  %shared_words = alloca i64, i64 ~\n",number(words)));
    }
}

fn lane(var b: Body, index: usize): String {
    return b.tmp(fmt1("getelementptr i64, ptr %shared_words, i64 ~",number(index)));
}

fn pack(var b: Body, var m: Module, key: String, ty: String, value: String, offset: usize,
        types: Registry, items: Array<ModuleDecl>): usize {
    let shape = types.shape(key);
    let tuple = shape<types.products.len();
    let count: usize = if tuple {types.products[shape].fields.len()} else {1};
    var i: usize = 0;
    while i<count {
        var word = if tuple {b.extract(ty,value,i)} else {copy_name(value)};
        let scalar = if tuple {physical(types.products[shape].fields[i].name,0,types,items,m)} else {copy_name(ty)};
        if !scalar.equals(String.new("i64")) { word = b.tmp(fmt2("zext ~ ~ to i64",scalar,word)); }
        let ptr = lane(b,offset+i);
        b.store(String.new("i64"),word,ptr);
        i += 1;
    }
    return count;
}

fn handle(var b: Body, ty: String, value: String): String {
    let bits = b.extract(ty,value,0);
    return b.tmp(fmt1("inttoptr i64 ~ to ptr",bits));
}

pub fn retain(var b: Body, ty: String, value: String) {
    let ptr = handle(b,ty,value);
    b.out.append_string(fmt1("  call void @clust_shared_retain_v1(ptr ~)\n",ptr));
}

pub fn operation(var b: Body, var m: Module, f: Builder, block: Block, first: Value, ty: String,
                 types: Registry, items: Array<ModuleDecl>): String {
    if block.name.equals(String.new("shared_new")) {
        let key = crate.ir_values.source(f,block.args[0]);
        let n = pack(b,m,key,first.ty,first.text,0,types,items);
        let ptr = b.tmp(fmt1("call ptr @clust_shared_new_v1(ptr %shared_words, i64 ~)",number(n)));
        let bits = b.tmp(fmt1("ptrtoint ptr ~ to i64",ptr));
        return b.tmp(fmt1("insertvalue { i64 } zeroinitializer, i64 ~, 0",bits));
    }
    let ptr = handle(b,first.ty,first.text);
    if block.name.equals(String.new("shared_commit")) {
        let arg = block.args[1];
        let pair = crate.ir_values.operand(b,m,f,arg,types,items);
        let shape = types.shape(crate.ir_values.source(f,arg));
        if shape>=types.products.len() || types.products[shape].fields.len()!=2 {
            m.fail("invalid shared cell");
            return String.new("");
        }
        let key = types.products[shape].fields[0].name;
        let layout = physical(key,0,types,items,m);
        let before = b.extract(pair.ty,pair.text,0);
        let after = b.extract(pair.ty,pair.text,1);
        let count = pack(b,m,key,layout,before,0,types,items);
        pack(b,m,key,layout,after,count,types,items);
        let ok = b.tmp(fmt2("call i8 @clust_shared_commit_v1(ptr ~, ptr %shared_words, i64 ~)",ptr,number(count)));
        return b.tmp(fmt1("icmp ne i8 ~, 0",ok));
    }
    let key = f.locals[block.target.slot].ty;
    let shape = types.shape(key);
    let tuple = shape<types.products.len();
    let count: usize = if tuple {types.products[shape].fields.len()} else {1};
    b.out.append_string(fmt2("  call void @clust_shared_load_v1(ptr ~, ptr %shared_words, i64 ~)\n",ptr,number(count)));
    var result = String.new("zeroinitializer");
    var i: usize = 0;
    while i<count {
        let at = lane(b,i);
        var word = b.load(String.new("i64"),at);
        let scalar = if tuple {physical(types.products[shape].fields[i].name,0,types,items,m)} else {copy_name(ty)};
        if !scalar.equals(String.new("i64")) { word = b.tmp(fmt2("trunc i64 ~ to ~",word,scalar)); }
        if tuple { result = b.tmp(fmt5("insertvalue ~ ~, ~ ~, ~",ty,result,scalar,word,number(i))); }
        else { result = word; }
        i += 1;
    }
    return result;
}
