use crate.ir_format.{fmt1,fmt2,fmt3,fmt4};
use core.string.String;
use crate.adapters.Symbol;
use crate.flow.Builder;
use crate.hir.Node;
use crate.ir_text.{id,number};
use crate.ir_module.Module;
use crate.ir_types.{width,physical};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.expressions.copy_name;

pub fn lookup(name: String, symbols: Array<Symbol>): usize {
    var i: usize = 0;
    while i<symbols.len() && !symbols[i].name.equals(name) { i += 1; }
    return i;
}

fn supported(key: String, imported: bool): bool {
    if crate.io_calls.pointer(key) || crate.io_calls.callback(key) { return true; }
    if imported && (key.equals(String.new("f32")) || key.equals(String.new("f64"))) { return true; }
    let bits = width(key);
    return crate.hir.integer(key)<12 && (bits==32 || bits==64);
}

pub fn wrapper(var m: Module, index: usize, f: Builder, link: Symbol, types: Registry, items: Array<ModuleDecl>) {
    if !supported(f.result,true) && !f.result.equals(String.new("()")) {
        m.fail("unsupported scalar LLVM import signature");
        return;
    }
    let ret = physical(f.result,f.layout,types,items,m);
    let unit = f.result.equals(String.new("()"));
    let c_ret = if unit {String.new("void")} else {copy_name(ret)};
    let symbol = link.symbol;
    if crate.ir_text.starts(symbol,"clust_std_") { m.runtime = true; }
    if link.library.len()>0 && !crate.loader.contains(m.libraries,link.library) {
        m.libraries.push(copy_name(link.library));
    }
    var params = String.new("ptr %fault");
    var args = String.new("");
    var signature = String.new("");
    var setup = String.new("");
    var i: usize = 0;
    while i<f.parameters.len() {
        let local = f.locals[f.parameters[i]];
        if i>0 { args.append(", "); signature.append(", "); }
        params.append(", ");
        if local.ty.equals(String.new("$core_vec<u8>")) {
            params.append_string(id("ptr %a",i));
            signature.append("ptr, i64");
            args.append_string(fmt2("ptr %data~, i64 %len~",number(i),number(i)));
            setup.append_string(fmt2("  %data~ = load ptr, ptr %a~\n",number(i),number(i)));
            setup.append_string(fmt2("  %lenp~ = getelementptr { ptr, i64, i64 }, ptr %a~, i32 0, i32 1\n",number(i),number(i)));
            setup.append_string(fmt2("  %len~ = load i64, ptr %lenp~\n",number(i),number(i)));
        } else {
            if !supported(local.ty,true) || (local.flags & 3)!=0 {
                m.fail("unsupported scalar LLVM import signature");
                return;
            }
            let ty = physical(local.ty,local.layout,types,items,m);
            let name = fmt2("~ %a~",ty,number(i));
            params.append_string(name);
            args.append_string(name);
            signature.append_string(ty);
        }
        i += 1;
    }
    m.declare(fmt3("declare ~ @~(~)",c_ret,symbol,signature));
    m.body.append_string(fmt4("define internal ~ @clust.f~(~) {\n~  ",ret,number(index),params,setup));
    if !unit { m.body.append("%result = "); }
    m.body.append_string(fmt3("call ~ @~(~) nounwind\n",c_ret,symbol,args));
    if unit { m.body.append("  ret i8 0\n}\n"); }
    else { m.body.append_string(fmt1("  ret ~ %result\n}\n",ret)); }
}

pub fn export_c(var m: Module, index: usize, f: Builder, symbol: String, args: String, ret: String, direct: bool) {
    let unit = f.result.equals(String.new("()"));
    var valid = !m.views[index] && !symbol.equals(String.new("abort")) && (unit || supported(f.result,false));
    // A foreign caller owns the bytes. Expose a stack descriptor only for
    // a verified read loan. Consuming and mutable parameters cannot use it.
    var signature = String.new("");
    var setup = String.new("");
    var i: usize = 0;
    while i<f.parameters.len() {
        let p = f.parameters[i];
        let local = f.locals[p];
        if i>0 { signature.append(", "); }
        if local.ty.equals(String.new("$core_vec<u8>")) && (local.flags & 3)==1 {
            let n = number(p);
            signature.append_string(fmt2("ptr %bytes~, i64 %size~",n,n));
            setup.append_string(fmt1("  %a~ = alloca { ptr, i64, i64 }\n",n));
            setup.append_string(fmt2("  store ptr %bytes~, ptr %a~\n",n,n));
            setup.append_string(fmt2("  %len~ = getelementptr { ptr, i64, i64 }, ptr %a~, i32 0, i32 1\n",n,n));
            setup.append_string(fmt2("  store i64 %size~, ptr %len~\n",n,n));
            setup.append_string(fmt2("  %cap~ = getelementptr { ptr, i64, i64 }, ptr %a~, i32 0, i32 2\n",n,n));
            setup.append_string(fmt2("  store i64 %size~, ptr %cap~\n",n,n));
        } else if supported(local.ty,false) && (local.flags & 3)==0 {
            if crate.io_calls.pointer(local.ty) || crate.io_calls.callback(local.ty) { signature.append_string(id("ptr %a",p)); }
            else { signature.append_string(fmt2("i~ %a~",number(width(local.ty)),number(p))); }
        } else { valid = false; }
        i += 1;
    }
    if !valid { m.fail("unsupported LLVM C export signature"); return; }
    let c_ret = if unit {String.new("void")} else {copy_name(ret)};
    if direct {
        m.body.append_string(fmt3("define ~ @~.clust.f2(~, ptr %frame) nounwind {\n",c_ret,symbol,signature));
        m.body.append("  %prior = load ptr, ptr @clust.fault_site\n");
    } else { m.body.append_string(fmt3("define ~ @~(~) nounwind {\n",c_ret,symbol,signature)); }
    m.body.append_string(setup);
    m.body.append("  %fault = alloca i1\n  store i1 false, ptr %fault\n  ");
    if !unit { m.body.append("%r = "); }
    if direct { m.body.append_string(fmt2("call ~ @clust.f~.buffers(ptr %fault, ptr %frame",ret,number(index))); }
    else { m.body.append_string(fmt2("call ~ @clust.f~(ptr %fault",ret,number(index))); }
    if args.len()!=0 { m.body.append(", "); m.body.append_string(args); }
    m.body.append(")\n  %failed = load i1, ptr %fault\n  br i1 %failed, label %panic, label %ok\npanic:\n");
    if direct {
        m.body.append("  store ptr %prior, ptr @clust.fault_site\n  %retry = getelementptr i64, ptr %frame, i64 6\n  store i64 -1, ptr %retry\n");
        m.body.append_string(fmt1("  ret ~ 0\nok:\n",ret));
    } else { m.body.append("  call void @abort()\n  unreachable\nok:\n"); }
    if unit { m.body.append("  ret void\n}\n"); }
    else { m.body.append_string(fmt1("  ret ~ %r\n}\n",ret)); }
}

pub fn entry(var m: Module, index: usize, f: Builder, types: Registry, items: Array<ModuleDecl>) {
    m.declare(String.new("declare i64 @write(i32, ptr, i64)"));
    if f.parameters.len()!=0 { m.fail("LLVM main requires zero parameters"); return; }
    let ty = physical(f.result,f.layout,types,items,m);
    let unit = f.result.equals(String.new("()"));
    if !unit && !ty.equals(String.new("i32")) { m.fail("LLVM entry requires an i32 or unit result"); return; }
    m.executable = true;
    if m.declares(String.new("declare i32 @clust_std_argc_v1()")) {
        m.declare(String.new("declare void @clust_std_init_v1(i32, ptr)"));
        m.body.append("define i32 @main(i32 %argc, ptr %argv) {\n  call void @clust_std_init_v1(i32 %argc, ptr %argv)\n");
    } else {
        m.body.append("define i32 @main() {\n");
    }
    m.body.append("  %fault = alloca i1\n  store i1 false, ptr %fault\n");
    m.body.append_string(fmt2("  %r = call ~ @clust.f~(ptr %fault)\n",ty,number(index)));
    if m.text_runtime {
        m.runtime = true;
        m.declare(String.new("declare void @clust_text_finish_v1()"));
        m.body.append("  call void @clust_text_finish_v1()\n");
    }
    m.body.append("  %failed = load i1, ptr %fault\n  br i1 %failed, label %panic, label %success\npanic:\n");
    m.body.append("  call void @clust.report_fault()\n  ret i32 101\nsuccess:\n");
    m.body.append(if unit {"  ret i32 0\n}\n"} else {"  ret i32 %r\n}\n"});
}
