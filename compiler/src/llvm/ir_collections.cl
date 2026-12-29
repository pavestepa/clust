// Native collection methods operate on the initialized prefix only.
use core.string.String;
use crate.ir_text.{number,id,starts};
use crate.ir_module.Module;
use crate.ir_types.{slot,physical,reference,declare};
use crate.ir_format.{fmt1,fmt2,fmt3,fmt5};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.flow.Builder;
use crate.construction_state.method;

pub fn element_key(key: String): String {
    let bytes = crate.loader.bytes(key);
    var element: Array<u8> = [];
    var i: usize = 10;
    while i+1<bytes.len() {
        element.push(bytes[i]);
        i += 1;
    }
    var result = String.new("");
    crate.diagnostic.append_name(result,element);
    return result;
}

pub fn vector(var m: Module, index: usize, name: String, f: Builder, types: Registry, items: Array<ModuleDecl>) {
    let n = m.columns.len();
    method_body(m,index,name,f,types,items,false,n,false);
    if crate.provenance.contains(m.sized,index) { method_body(m,index,name,f,types,items,true,n,false); }
    var prior: u64 = 0;
    while true {
        var next = m.columns.len();
        var i: usize = 0;
        while i<m.packed.len() {
            let column = m.packed[i];
            let c = m.columns[column];
            if c.mask>prior && (next==m.columns.len() || c.mask<m.columns[next].mask) {
                var j: usize = 0;
                while j<c.calls.len() {
                    if c.calls[j].slot==index { next = column; }
                    j += 1;
                }
            }
            i += 1;
        }
        if next==m.columns.len() { break; }
        prior = m.columns[next].mask;
        method_body(m,index,name,f,types,items,method(name,String.new("push")),next,false);
    }
}

pub fn compact_method(var m: Module, index: usize, name: String, f: Builder, types: Registry, items: Array<ModuleDecl>) {
    let n = m.columns.len();
    method_body(m,index,name,f,types,items,false,n,true);
}

fn method_body(var m: Module, index: usize, name: String, f: Builder, types: Registry, items: Array<ModuleDecl>, sized: bool, column: usize, compact_index: bool) {
    if f.parameters.len()==0 { m.fail("invalid vector storage"); return; }
    let key = element_key(f.locals[f.parameters[0]].ty);
    if key.equals(String.new("()")) { m.fail("zero-sized Vec needs capacity-only storage"); return; }
    declare(key,0,types,items,m);
    var element = physical(key,0,types,items,m);
    let result = if m.views[index] {String.new("ptr")} else {physical(f.result,f.layout,types,items,m)};
    let own = crate.ir_composite.resolve(m,key,0,types,items);
    let drop_id = crate.ir_glue.adapter(m,own);
    var loads = String.new("");
    var out = fmt2("define internal ~ @clust.f~",result,number(index));
    if column<m.columns.len() { out.append_string(m.columns[column].suffix()); }
    else if sized { out.append(".sized"); }
    else if compact_index { out.append(".index32"); }
    out.append("(ptr %fault");
    var i: usize = 0;
    while i<f.parameters.len() {
        let local = f.locals[f.parameters[i]];
        let ty = slot(local,types,items,m);
        if reference(local,types)>0 {
            loads.append_string(fmt3("  %a~ = load ~, ptr %arg~\n",number(i),ty,number(i)));
            out.append_string(id(", ptr %arg",i));
        } else { out.append_string(fmt2(", ~ %a~",ty,number(i))); }
        i += 1;
    }
    if sized { out.append(", i64 %initial"); }
    out.append(") {\nentry:\n");
    var input = String.new(if method(name,String.new("set")) {"%a2"} else {"%a1"});
    if column<m.columns.len() {
        if drop_id!=0 { m.fail("packed vector elements cannot own resources"); return; }
        let compact = crate.ir_columns.compact(m.columns[column]);
        if sized || method(name,String.new("set")) { input = crate.ir_columns.pack(m.columns[column],loads,element,compact,input); }
        element = compact;
    }
    if compact_index {
        if !key.equals(String.new("usize")) || drop_id!=0 ||
           (!method(name,String.new("push")) && !(method(name,String.new("at")) && m.views[index])) {
            m.fail("invalid compact integer call");
            return;
        }
        if method(name,String.new("push")) {
            loads.append("  %small = trunc i64 %a1 to i32\n");
            input = String.new("%small");
        }
        element = String.new("i32");
    }
    out.append_string(loads);
    out.append("  %lenp = getelementptr { ptr, i64, i64 }, ptr %a0, i32 0, i32 1\n  %capp = getelementptr { ptr, i64, i64 }, ptr %a0, i32 0, i32 2\n");
    if method(name,String.new("$init")) {
        out.append("  store { ptr, i64, i64 } zeroinitializer, ptr %a0\n  ret i8 0\n");
    } else if method(name,String.new("$drop")) {
        m.declare(String.new("declare void @free(ptr)"));
        out.append("  %data = load ptr, ptr %a0\n");
        if drop_id!=0 { crate.ir_glue.prefix(out,element,drop_id-1); }
        out.append("  call void @free(ptr %data)\n  ret i8 0\n");
    } else if method(name,String.new("len")) || method(name,String.new("capacity")) {
        let field = if method(name,String.new("len")) {"lenp"} else {"capp"};
        out.append_string(fmt1("  %n = load i64, ptr %~\n  ret i64 %n\n",String.new(field)));
    } else if method(name,String.new("clear")) {
        if drop_id!=0 {
            out.append("  %data = load ptr, ptr %a0\n");
            crate.ir_glue.prefix(out,element,drop_id-1);
        } else { out.append("  store i64 0, ptr %lenp\n"); }
        out.append("  ret i8 0\n");
    } else if method(name,String.new("at")) || method(name,String.new("at_mut")) || method(name,String.new("set")) {
        out.append("  %n = load i64, ptr %lenp\n  %valid = icmp ult i64 %a1, %n\n  br i1 %valid, label %access, label %fail\naccess:\n  %data = load ptr, ptr %a0\n");
        out.append_string(fmt1("  %slot = getelementptr ~, ptr %data, i64 %a1\n",element));
        if method(name,String.new("set")) {
            if drop_id!=0 {
                out.append_string(fmt5("  %old = load ~, ptr %slot\n  store ~ %a2, ptr %slot\n  %old_slot = alloca ~\n  store ~ %old, ptr %old_slot\n  call i8 @clust.f~(ptr %fault, ptr %old_slot)\n  ret i8 0\n",element,element,element,element,number(drop_id-1)));
            } else { out.append_string(fmt2("  store ~ ~, ptr %slot\n  ret i8 0\n",element,input)); }
        } else if m.views[index] { out.append("  ret ptr %slot\n"); }
        else { out.append_string(fmt2("  %v = load ~, ptr %slot\n  ret ~ %v\n",element,element)); }
        out.append("fail:\n  store i1 true, ptr %fault\n");
        if drop_id!=0 && method(name,String.new("set")) { crate.ir_glue.discard(out,element,"%a2",drop_id-1); }
        out.append_string(fmt1("  ret ~ zeroinitializer\n",result));
    } else if method(name,String.new("drop_last")) {
        out.append("  %n = load i64, ptr %lenp\n  %empty = icmp eq i64 %n, 0\n  br i1 %empty, label %none, label %some\nnone:\n  ret i1 false\nsome:\n");
        out.append("  %last = sub i64 %n, 1\n  store i64 %last, ptr %lenp\n");
        if drop_id!=0 {
            out.append("  %data = load ptr, ptr %a0\n");
            out.append_string(fmt2("  %slot = getelementptr ~, ptr %data, i64 %last\n  call i8 @clust.f~(ptr %fault, ptr %slot)\n",element,number(drop_id-1)));
        }
        out.append("  ret i1 true\n");
    } else if method(name,String.new("pop")) {
        out.append("  %n = load i64, ptr %lenp\n  %empty = icmp eq i64 %n, 0\n  br i1 %empty, label %none, label %some\nnone:\n");
        out.append_string(fmt1("  ret ~ zeroinitializer\nsome:\n  %last = sub i64 %n, 1\n  store i64 %last, ptr %lenp\n  %data = load ptr, ptr %a0\n",result));
        out.append_string(fmt2("  %slot = getelementptr ~, ptr %data, i64 %last\n  %value = load ~, ptr %slot\n",element,element));
        out.append_string(fmt1("  %tag = insertvalue ~ zeroinitializer, i32 1, 0\n",result));
        out.append_string(fmt3("  %option = insertvalue ~ %tag, ~ %value, 2, 0\n  ret ~ %option\n",result,element,result));
    } else if method(name,String.new("push")) || method(name,String.new("reserve")) {
        m.declare(String.new("declare ptr @realloc(ptr, i64)"));
        m.declare(String.new("declare { i64, i1 } @llvm.umul.with.overflow.i64(i64, i64)"));
        let bounded = m.bounded_output && key.equals(String.new("u8"));
        if bounded {
            out.append("  %n = load i64, ptr %lenp\n  %rawcap = load i64, ptr %capp\n  %fixed = icmp slt i64 %rawcap, 0\n  %cap = and i64 %rawcap, 9223372036854775807\n");
        } else { out.append("  %n = load i64, ptr %lenp\n  %cap = load i64, ptr %capp\n"); }
        let push = method(name,String.new("push"));
        if push && sized {
            out.append("  %exact = icmp ugt i64 %initial, 4\n  %first = icmp eq i64 %n, 0\n  %atcap = icmp eq i64 %n, %cap\n  %full = select i1 %exact, i1 %first, i1 %atcap\n  %pooled = icmp eq i64 %initial, 0\n");
            out.append("  br i1 %full, label %grow, label %ready\ngrow:\n  %too_big = icmp ugt i64 %cap, 9223372036854775807\n  %blocked = or i1 %too_big, %pooled\n  br i1 %blocked, label %fail, label %double\ndouble:\n");
            out.append("  %twice = shl i64 %cap, 1\n  %empty = icmp eq i64 %cap, 0\n  %newcap = select i1 %empty, i64 %initial, i64 %twice\n");
        } else if push {
            out.append("  %full = icmp eq i64 %n, %cap\n  br i1 %full, label %grow, label %ready\ngrow:\n");
            out.append("  %too_big = icmp ugt i64 %cap, 9223372036854775807\n  %blocked = or i1 %too_big, false\n  br i1 %blocked, label %fail, label %double\ndouble:\n");
            out.append("  %twice = shl i64 %cap, 1\n  %empty = icmp eq i64 %cap, 0\n  %newcap = select i1 %empty, i64 4, i64 %twice\n");
        } else { out.append("  %fits = icmp ule i64 %a1, %cap\n  br i1 %fits, label %ready, label %grow\ngrow:\n"); }
        let capacity = String.new(if push {"%newcap"} else {"%a1"});
        // Preserve the original realloc size and failure boundary even
        // though the private initialized prefix occupies half the bytes.
        if compact_index { out.append("  %size = ptrtoint ptr getelementptr (i64, ptr null, i64 1) to i64\n"); }
        else { out.append_string(fmt1("  %size = ptrtoint ptr getelementptr (~, ptr null, i64 1) to i64\n",element)); }
        out.append_string(fmt1("  %pair = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 ~, i64 %size)\n",capacity));
        out.append("  %bytes = extractvalue { i64, i1 } %pair, 0\n  %overflow = extractvalue { i64, i1 } %pair, 1\n  br i1 %overflow, label %fail, label %allocate\nallocate:\n");
        // A leased pointer must never reach realloc, including on the slow
        // scalar fallback of a bulk append. The outer export handles retry.
        if bounded { out.append("  br i1 %fixed, label %fail, label %owned\nowned:\n"); }
        out.append("  %old = load ptr, ptr %a0\n  %new = call ptr @realloc(ptr %old, i64 %bytes)\n  %null = icmp eq ptr %new, null\n  br i1 %null, label %fail, label %commit\ncommit:\n");
        out.append_string(fmt1("  store ptr %new, ptr %a0\n  store i64 ~, ptr %capp\n  br label %ready\nready:\n",capacity));
        if push {
            out.append_string(fmt3("  %data = load ptr, ptr %a0\n  %slot = getelementptr ~, ptr %data, i64 %n\n  store ~ ~, ptr %slot\n",element,element,input));
            out.append("  %next = add i64 %n, 1\n  store i64 %next, ptr %lenp\n");
        }
        out.append("  ret i8 0\nfail:\n  store i1 true, ptr %fault\n");
        if push && drop_id!=0 { crate.ir_glue.discard(out,element,"%a1",drop_id-1); }
        out.append("  ret i8 0\n");
    } else { m.fail("unsupported native Vec method"); return; }
    out.append("}\n");
    m.body.append_string(out);
}
