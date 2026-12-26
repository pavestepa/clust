use crate.ir_format.{fmt1,fmt2,fmt3,fmt4};
// Stack vector accesses use a private descriptor. The original owner
// stays empty, so its normal cleanup cannot free stack memory.
use core.string.String;
use crate.ir_text.{id,number};
use crate.ir_module.Module;
use crate.ir_body.Body;
use crate.flow.Builder;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;

pub fn lookup(m: Module, index: usize, pc: usize): usize {
    var i: usize = 0;
    while i<m.accesses.len() {
        let a = m.accesses[i];
        if a.id==index && a.pc==pc { return i; }
        i += 1;
    }
    return i;
}

pub fn skip(m: Module, index: usize, pc: usize): bool {
    let i = lookup(m,index,pc);
    return i<m.accesses.len() && (m.accesses[i].kind==2 || m.accesses[i].kind==3);
}

pub fn slots(var b: Body, var m: Module, f: Builder) {
    var i: usize = 0;
    if m.logical.len()!=0 {
        while i<m.accesses.len() {
            if m.accesses[i].id==b.index && m.accesses[i].kind==10 {
                b.out.append("  %sem.aggregate = alloca i64\n");
                break;
            }
            i += 1;
        }
        i = 0;
    }
    while i<m.regions.len() {
        let p = m.regions[i];
        if p.id==b.index && p.kind==4 {
            b.out.append_string(fmt1("  %puro.view~ = alloca { ptr, i64, i64 }\n",number(p.root)));
        }
        if p.id==b.index && (p.kind==3 || p.kind==7) {
            let element = crate.ir_collections.element_key(f.locals[p.root].ty);
            let width = crate.ir_types.width(element);
            b.out.append_string(fmt4("  %puro.stack~ = alloca [~ x i~]\n  %puro.view~ = alloca { ptr, i64, i64 }\n",number(p.root),number(p.count),number(width),number(p.root)));
            if m.regions[i].kind==7 {
                m.declare(String.new("declare void @llvm.lifetime.start.p0(i64 immarg, ptr nocapture)"));
                m.declare(String.new("declare void @llvm.lifetime.end.p0(i64 immarg, ptr nocapture)"));
            }
        }
        i += 1;
    }
}

pub fn prepare(var b: Body, m: Module, pc: usize) {
    var i: usize = 0;
    while i<m.regions.len() {
        let p = m.regions[i];
        if p.id==b.index && p.def==pc && (p.kind==3 || p.kind==7) {
            if p.kind==7 {
                b.out.append_string(fmt2("  call void @llvm.lifetime.start.p0(i64 ~, ptr %puro.stack~)\n",number(p.count),number(p.root)));
            }
            let base = b.tmp(fmt1("insertvalue { ptr, i64, i64 } zeroinitializer, ptr %puro.stack~, 0",number(p.root)));
            let desc = b.tmp(fmt2("insertvalue { ptr, i64, i64 } ~, i64 ~, 2",base,number(p.count)));
            b.out.append_string(fmt2("  store { ptr, i64, i64 } ~, ptr %puro.view~\n",desc,number(p.root)));
        }
        i += 1;
    }
}

pub fn operation(var b: Body, var m: Module, f: Builder, pc: usize, at: usize, types: Registry, items: Array<ModuleDecl>): String {
    let root = m.accesses[at].root+0;
    let kind = m.accesses[at].kind+0;
    if kind==9 { return b.tmp(String.new("load i64, ptr %sem.aggregate")); }
    if kind==6 || kind==7 || kind==8 {
        let args = f.blocks[pc].args;
        let index = crate.ir_values.operand(b,m,f,args[1],types,items);
        let base = b.tmp(fmt1("load ptr, ptr %l~",number(root)));
        let pointer = b.tmp(fmt2("getelementptr i8, ptr ~, i64 ~",base,index.text));
        if kind==6 { return pointer; }
        let value = crate.ir_values.operand(b,m,f,args[2],types,items);
        if kind==8 { crate.semantic_incremental.replace(b,pointer,value.text); }
        b.store(String.new("i8"),value.text,pointer);
        return String.new("0");
    }
    if kind==5 { return crate.puro_views.emit(b,m,f,pc,root,types,items); }
    if kind==1 { return id("%puro.view",root); }
    if kind==2 {
        let value = crate.ir_values.operand(b,m,f,f.blocks[pc].args[1],types,items);
        let len = b.tmp(fmt1("getelementptr { ptr, i64, i64 }, ptr %puro.view~, i32 0, i32 1",number(root)));
        let index = b.tmp(fmt1("load i64, ptr ~",len));
        let ptr = b.tmp(fmt3("getelementptr ~, ptr %puro.stack~, i64 ~",value.ty,number(root),index));
        b.store(value.ty,value.text,ptr);
        let next = b.tmp(fmt1("add nuw i64 ~, 1",index));
        b.store(String.new("i64"),next,len);
    }
    return String.new("0");
}

pub fn end_scope(var b: Body, m: Module, ends: Array<usize>) {
    var i: usize = 0;
    while i<m.regions.len() {
        let p = m.regions[i];
        if p.id==b.index && p.kind==7 && crate.provenance.contains(ends,p.root) {
            b.out.append_string(fmt2("  call void @llvm.lifetime.end.p0(i64 ~, ptr %puro.stack~)\n",number(p.count),number(p.root)));
        }
        i += 1;
    }
}
