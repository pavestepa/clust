// Late PURO rules for owned model fields. Only trust the bundled byte copy
// and verified places. No source names, declaration numbers or sizes of rows.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.ir_body.Body;
use crate.ir_module.Module;
use crate.nominals.Registry;
use crate.ir_text.{number,starts};
use crate.ir_format.{fmt1,fmt2,fmt3};
use crate.puro_graph.{method,direct};

extern "C" fn frontend_puro_models(): i32;

pub fn stage(): u8 {
    unsafe* { return frontend_puro_models() as u8; }
}

pub fn allowed(m: Module, index: usize, op: u8): bool {
    return stage()<11 || (index<m.storage.models.len() && (m.storage.models[index] & op)!=0);
}

fn width(key: String): usize {
    if bytes(key) { return 1; }
    if stage()>=11 { return crate.seal.snapshot_width(key); }
    return 0;
}

fn bytes(key: String): bool { return key.equals(String.new("$core_vec<u8>")); }

// Only the private liveness bits change width. Keep weak payloads, nested
// layouts, non-owning records and records ending on a word boundary unchanged.
pub fn narrow(m: Module, types: Registry, owner: usize, layout: usize): bool {
    if m.mode!=2 || stage()<5 || layout!=0 || owner>=types.instances.len() { return false; }
    let rec = types.instances[owner];
    let count = rec.fields.len();
    if !rec.handle || count<2 || count>8 || m.tracked(rec.ty.name,layout)!=0 { return false; }
    if stage()>=11 && crate.arco.compact_model(types,owner) { return true; }
    if !types.field_type(owner,layout,count-1).equals(String.new("bool")) { return false; }
    var i: usize = 0;
    while i<count-1 {
        if bytes(types.field_type(owner,layout,i)) { return true; }
        i += 1;
    }
    return false;
}

fn loan(block: Block, src: usize, dst: usize): bool {
    return block.kind==7 && block.op==4 && block.target.children.len()==0 && block.target.slot==dst &&
        block.args.len()==1 && direct(block.args[0],src);
}

fn snapshot(block: Block, functions: Array<Node>): bool {
    return block.kind==7 && block.op==8 && block.args.len()==1 && block.target.children.len()==0 &&
           starts(functions[block.slot].name,"$core_vec.copy$");
}

// Match the complete straight-line assignment including the two parameter
// reborrows, destination reservation and cleanup. A second effect rejects it.
pub fn setter(var b: Body, var m: Module, f: Builder, functions: Array<Node>, types: Registry) {
    if f.parameters.len()!=2 || f.locals.len()!=7 || f.blocks.len()!=12 || b.writes.len()!=1 ||
       !f.result.equals(String.new("()")) { return; }
    let dst = f.parameters[0];
    let src = f.parameters[1];
    let write = b.writes[0];
    let source = f.locals[src].ty;
    let size = width(source);
    if (f.locals[dst].flags & 3)!=2 || (f.locals[src].flags & 3)!=1 || size==0 ||
       write.layout.len()==0 || write.position!=write.field || write.init { return; }
    let a = f.blocks[f.entry];
    let c = f.blocks[a.next];
    let d = f.blocks[c.next];
    let reserve = f.blocks[d.next];
    let arg = f.blocks[reserve.next];
    let call = f.blocks[arg.next];
    let store = f.blocks[call.next];
    if !loan(a,dst,a.target.slot) || !loan(c,src,c.target.slot) ||
       d.kind!=7 || d.op!=12 || d.args.len()!=1 || d.args[0].slot!=a.target.slot ||
       d.args[0].children.len()!=2 || d.args[0].children[0].kind!=1 || d.args[0].children[1].kind!=2 ||
       d.args[0].children[1].slot!=write.field || reserve.kind!=6 || !direct(reserve.target,d.target.slot) ||
       !loan(arg,c.target.slot,arg.target.slot) || !snapshot(call,functions) ||
       !direct(call.args[0],arg.target.slot) || !source.equals(f.locals[call.target.slot].ty) ||
       call.next!=write.pc || store.kind!=7 || store.op!=1 || !direct(store.target,d.target.slot) ||
       store.args.len()!=1 || store.args[0].kind!=1 || store.args[0].slot!=call.target.slot { return; }
    let end = f.blocks[store.next];
    let last = f.blocks[end.next];
    if end.kind!=5 || last.kind!=5 || f.blocks[last.next].kind!=2 { return; }
    let owner = types.find(f.locals[dst].ty);
    if owner==types.instances.len() || !source.equals(types.field_type(owner,f.locals[dst].layout,write.field)) { return; }
    if m.explain {
        if bytes(source) { m.explanation.append_string(fmt1("PURO ~ M1 direct byte snapshot\n",functions[b.index].name)); }
        else { m.explanation.append_string(fmt2("PURO ~ M1 typed snapshot stride=~\n",functions[b.index].name,number(size))); }
        if stage()>=2 { m.explanation.append("PURO M2 unchanged field guard\n"); }
        if stage()>=4 { m.explanation.append("PURO M4 destination storage reuse\n"); }
    }
    m.declare(String.new("declare void @llvm.memmove.p0.p0.i64(ptr, ptr, i64, i1 immarg)"));
    m.declare(String.new("declare ptr @realloc(ptr, i64)"));
    m.declare(String.new("declare void @free(ptr)"));
    let small = narrow(m,types,owner,f.locals[dst].layout);
    let one: usize = 1;
    b.out.append_string(fmt3("  %model.mask = getelementptr ~, ptr %a~, i32 0, i32 ~\n",write.layout,number(dst),number(write.slot)));
    let ty = String.new(if small {"i8"} else {"i64"});
    b.out.append_string(fmt3("  %model.bits = load ~, ptr %model.mask\n  %model.bit = and ~ %model.bits, ~\n",ty,ty,number(one << write.field)));
    b.out.append_string(fmt1("  %model.live = icmp ne ~ %model.bit, 0\n",ty));
    b.out.append("  br i1 %model.live, label %model.read, label %model.original\nmodel.read:\n");
    b.out.append_string(fmt3("  %model.slot = getelementptr ~, ptr %a~, i32 0, i32 ~\n",write.layout,number(dst),number(write.field)));
    b.out.append_string(fmt1("  %model.input = load { ptr, i64, i64 }, ptr %a~\n",number(src)));
    b.out.append("  %model.source = extractvalue { ptr, i64, i64 } %model.input, 0\n  %model.n = extractvalue { ptr, i64, i64 } %model.input, 1\n");
    b.out.append("  %model.prior = load { ptr, i64, i64 }, ptr %model.slot\n  %model.old = extractvalue { ptr, i64, i64 } %model.prior, 0\n  %model.cap = extractvalue { ptr, i64, i64 } %model.prior, 2\n");
    if m.storage.leases.len()!=0 && bytes(source) {
        // A scoped receiver can absorb the assignment without acquiring a
        // new owner. Oversize values take the ordinary owned replacement path.
        b.out.append("  %scope.local = icmp eq i64 %model.cap, -9223372036854775552\n  %scope.fits = icmp ule i64 %model.n, 256\n  %scope.use = and i1 %scope.local, %scope.fits\n");
        b.out.append("  br i1 %scope.use, label %scope.assign, label %scope.normal\nscope.assign:\n  call void @llvm.memmove.p0.p0.i64(ptr %model.old, ptr %model.source, i64 %model.n, i1 false)\n");
        b.out.append("  %scope.len = getelementptr { ptr, i64, i64 }, ptr %model.slot, i32 0, i32 1\n  store i64 %model.n, ptr %scope.len\n  ret i8 0\nscope.normal:\n");
    }
    b.out.append("  %model.owned = icmp sge i64 %model.cap, 0\n  %model.positive = icmp sgt i64 %model.n, 0\n  %model.ok = and i1 %model.owned, %model.positive\n  br i1 %model.ok, label %model.copy, label %model.original\nmodel.copy:\n");
    var count = String.new("%model.n");
    if size!=1 {
        count = String.new("%model.bytes");
        // Preserve the allocator's overflow path and publish element counts.
        b.out.append_string(fmt1("  %model.bound = icmp ule i64 %model.n, ~\n",number(18446744073709551615/size)));
        b.out.append("  br i1 %model.bound, label %model.sized, label %model.original\nmodel.sized:\n");
        b.out.append_string(fmt1("  %model.bytes = mul i64 %model.n, ~\n",number(size)));
    }
    if stage()>=2 {
        // copy() exposes capacity == length, even when the source has spare space.
        m.declare(String.new("declare i32 @memcmp(ptr, ptr, i64)"));
        b.out.append("  %model.len = extractvalue { ptr, i64, i64 } %model.prior, 1\n  %model.same = icmp eq i64 %model.len, %model.n\n  %model.exact = icmp eq i64 %model.cap, %model.n\n  %model.check = and i1 %model.same, %model.exact\n");
        b.out.append_string(fmt1("  br i1 %model.check, label %model.compare, label %model.change\nmodel.compare:\n  %model.diff = call i32 @memcmp(ptr %model.source, ptr %model.old, i64 ~)\n  %model.equal = icmp eq i32 %model.diff, 0\n  br i1 %model.equal, label %model.done, label %model.change\nmodel.change:\n",count));
    }
    if stage()>=4 {
        b.out.append_string(fmt1("  %model.fits = icmp uge i64 %model.cap, %model.n\n  br i1 %model.fits, label %model.reuse, label %model.alloc\nmodel.reuse:\n  call void @llvm.memmove.p0.p0.i64(ptr %model.old, ptr %model.source, i64 ~, i1 false)\n  br label %model.publish\nmodel.alloc:\n",count));
    }
    if bytes(source) && crate.provenance.contains(m.storage.rows,owner) {
        b.out.append("  %model.new = call ptr @clust.slots.take(i64 %model.n)\n");
    } else { b.out.append_string(fmt1("  %model.new = call ptr @realloc(ptr null, i64 ~)\n",count)); }
    b.out.append("  %model.null = icmp eq ptr %model.new, null\n  br i1 %model.null, label %model.fail, label %model.fill\nmodel.fail:\n  store i1 true, ptr %fault\n  ret i8 0\nmodel.fill:\n");
    b.out.append_string(fmt1("  call void @llvm.memmove.p0.p0.i64(ptr %model.new, ptr %model.source, i64 ~, i1 false)\n",count));
    if bytes(source) && m.storage.rows.len()!=0 { b.out.append("  call void @clust.slots.drop(ptr %model.old)\n"); }
    else { b.out.append("  call void @free(ptr %model.old)\n"); }
    b.out.append("  br label %model.publish\nmodel.publish:\n");
    if stage()>=4 { b.out.append("  %model.data = phi ptr \x5B%model.new, %model.fill], \x5B%model.old, %model.reuse]\n"); }
    else { b.out.append("  %model.data = getelementptr i8, ptr %model.new, i64 0\n"); }
    b.out.append("  %model.row = insertvalue { ptr, i64, i64 } zeroinitializer, ptr %model.data, 0\n  %model.used = insertvalue { ptr, i64, i64 } %model.row, i64 %model.n, 1\n  %model.value = insertvalue { ptr, i64, i64 } %model.used, i64 %model.n, 2\n  store { ptr, i64, i64 } %model.value, ptr %model.slot\n  br label %model.done\nmodel.done:\n  ret i8 0\nmodel.original:\n");
}

// M3. Prove a complete forwarding serializer. Only a scoped byte copy,
// its length and a single synchronous append may occur. Retain the original
// implementation for aliased input/output, including shared backing storage.
pub fn forward(var b: Body, var m: Module, f: Builder, functions: Array<Node>) {
    if f.parameters.len()!=2 || !f.result.equals(String.new("()")) || f.blocks.len()>48 { return; }
    let src = f.parameters[0];
    let dst = f.parameters[1];
    if !bytes(f.locals[src].ty) || !bytes(f.locals[dst].ty) ||
       (f.locals[src].flags & 3)!=1 || (f.locals[dst].flags & 3)!=2 { return; }
    // Tags: input, output, snapshot, zero, source length, append result.
    var tags: Array<u8> = [];
    while tags.len()<f.locals.len() { tags.push(0); }
    tags[src] = 1;
    tags[dst] = 2;
    var copied = false;
    var pc = f.entry+0;
    var fuel = f.blocks.len()+0;
    var sink = functions.len();
    while fuel>0 {
        fuel -= 1;
        let k = f.blocks[pc];
        pc = k.next;
        if k.kind==5 { continue; }
        if k.kind==2 {
            if sink==functions.len() { return; }
            if m.explain { m.explanation.append_string(fmt1("PURO ~ M3 scoped serialization loan\n",functions[b.index].name)); }
            b.out.append_string(fmt2("  %loan.src = load ptr, ptr %a~\n  %loan.dst = load ptr, ptr %a~\n",number(src),number(dst)));
            b.out.append("  %loan.separate = icmp ne ptr %loan.src, %loan.dst\n  br i1 %loan.separate, label %loan.append, label %loan.original\nloan.append:\n");
            b.out.append_string(fmt1("  %loan.lenp = getelementptr { ptr, i64, i64 }, ptr %a~, i32 0, i32 1\n  %loan.len = load i64, ptr %loan.lenp\n",number(src)));
            b.out.append_string(fmt3("  %loan.result = call i8 @clust.f~(ptr %fault, ptr %a~, ptr %a~, i64 0, i64 %loan.len)\n  ret i8 %loan.result\nloan.original:\n",number(sink),number(dst),number(src)));
            return;
        }
        if sink!=functions.len() || k.kind!=7 || k.target.children.len()!=0 || tags[k.target.slot]!=0 || k.args.len()==0 { return; }
        let x = k.args[0];
        let t = k.target.slot;
        if k.op==4 && k.args.len()==1 && (direct(x,x.slot) || (x.kind==2 && x.children.len()==0 && tags[x.slot]==3)) {
            if tags[x.slot]==0 || tags[x.slot]>3 { return; }
            let tag = tags[x.slot]+0;
            tags[t] = tag;
        } else if k.op==1 && k.args.len()==1 && x.kind==3 && x.bits==0 { tags[t] = 4; }
        else if k.op==1 && k.args.len()==1 && x.kind==1 && tags[x.slot]==3 { tags[t] = 3; }
        else if snapshot(k,functions) && direct(x,x.slot) && tags[x.slot]==1 && !copied {
            copied = true;
            tags[t] = 3;
        } else if k.op==8 && k.args.len()==1 && method(functions[k.slot].name)==3 && direct(x,x.slot) && tags[x.slot]==1 {
            tags[t] = 5;
        } else if k.op==8 && k.args.len()==4 && k.slot<m.bytes.len() && m.bytes[k.slot]==6 &&
                  direct(x,x.slot) && tags[x.slot]==2 && direct(k.args[1],k.args[1].slot) &&
                  tags[k.args[1].slot]==3 && k.args[2].kind==1 && tags[k.args[2].slot]==4 &&
                  k.args[3].kind==1 && tags[k.args[3].slot]==5 {
            sink = k.slot;
            tags[t] = 6;
        } else { return; }
    }
}

// Read the descriptor at the use, never across a callback, write or suspension.
// The borrow ends at the original call. Preserve its bounds and unwind edge.
pub fn field_read(f: Builder, k: Block, functions: Array<Node>, m: Module): bool {
    if k.op!=8 || k.args.len()==0 || !direct(k.args[0],k.args[0].slot) { return false; }
    let p = k.args[0].slot;
    if (f.locals[p].flags & 3)!=1 || width(f.locals[p].ty)==0 { return false; }
    let op = method(functions[k.slot].name);
    if !((op==3 && k.args.len()==1) || (op==5 && k.args.len()==2 && m.views[k.slot])) { return false; }
    let path = crate.ir_fields.root(f,k.args[0]);
    return path.children.len()>=2 && path.children[path.children.len()-1].kind==2 &&
           (f.locals[path.slot].flags & 3)==1;
}

pub fn read(var b: Body, var m: Module, f: Builder, pc: usize, unwind: usize, types: Registry,
            items: Array<crate.modules.ModuleDecl>): String {
    if m.explain { m.explanation.append_string(fmt2("PURO f~ block ~ M3 immutable field read\n",number(b.index),number(pc))); }
    let k = f.blocks[pc];
    let ptr = crate.ir_values.place(b,m,f,k.args[0],unwind,types,items);
    let lenp = b.tmp(fmt1("getelementptr { ptr, i64, i64 }, ptr ~, i32 0, i32 1",ptr.text));
    let n = b.load(String.new("i64"),lenp);
    if k.args.len()==1 { return n; }
    let index = crate.ir_values.operand(b,m,f,k.args[1],types,items);
    let valid = b.tmp(fmt2("icmp ult i64 ~, ~",index.text,n));
    b.branch(valid,crate.ir_text.id("loan.ok",pc),crate.ir_text.id("loan.fail",pc));
    b.out.append_string(fmt3("loan.fail~:\n  store i1 true, ptr %fault\n  br label %b~\nloan.ok~:\n",number(pc),number(unwind),number(pc)));
    let data = b.load(String.new("ptr"),ptr.text);
    let bits = width(f.locals[k.args[0].slot].ty)*8;
    return b.tmp(fmt3("getelementptr i~, ptr ~, i64 ~",number(bits),data,index.text));
}

// M1, native inputs. Recognize an induction from zero with exactly one
// push(src[i]) per iteration and no observable final index. Keep the entire
// prefix (including assertions, clear and reserve) and the original loop.
// Values 1..3 identify the parameters, 4 zero, 5 induction, 6 comparison,
// 7 address, 8 byte, 9 one, 10 increment, 11 consumed byte.
fn import_loop(f: Builder, functions: Array<Node>, start: usize): bool {
    if f.parameters.len()!=3 || f.blocks.len()>128 || !f.result.equals(String.new("()")) { return false; }
    let src = f.parameters[0];
    let size = f.parameters[1];
    let dst = f.parameters[2];
    if !f.locals[src].ty.equals(String.new("*falseu8")) || !f.locals[size].ty.equals(String.new("usize")) ||
       !bytes(f.locals[dst].ty) || (f.locals[src].flags & 3)!=0 || (f.locals[size].flags & 3)!=0 ||
       (f.locals[dst].flags & 3)!=2 { return false; }
    var tags: Array<u8> = [];
    while tags.len()<f.locals.len() { tags.push(0); }
    tags[src] = 1;
    tags[size] = 2;
    tags[dst] = 3;
    var pc = f.entry+0;
    var fuel = f.blocks.len()+0;
    var phase: u8 = 0;
    var counter = f.locals.len();
    var exit = f.blocks.len();
    while fuel>0 {
        fuel -= 1;
        let here = pc+0;
        let k = f.blocks[here];
        pc = k.next;
        if k.kind==5 { continue; }
        if k.kind==3 {
            if phase==0 && here==start { phase = 1; continue; }
            if phase!=4 || pc!=f.blocks[start].next { return false; }
            pc = exit;
            phase = 5;
            continue;
        }
        if phase==5 { return k.kind==2; }
        if k.kind==4 && phase==1 && k.target.kind==1 && tags[k.target.slot]==6 {
            exit = k.other;
            phase = 2;
            continue;
        }
        if k.kind==6 && phase==3 && k.target.slot==counter && k.target.children.len()==0 { continue; }
        if k.kind!=7 || k.target.children.len()!=0 || k.args.len()==0 { return false; }
        let t = k.target.slot;
        let x = k.args[0];
        let a: u8 = if x.kind==1 || x.kind==2 {tags[x.slot]} else {0};
        var c: u8 = 0;
        if k.args.len()==2 && k.args[1].kind==1 { c = tags[k.args[1].slot]; }
        if t==src || t==size || t==dst || (phase!=0 && tags[t]!=0 && !(t==counter && phase==3 && k.op==6)) { return false; }
        if k.op==1 && x.kind==3 && f.locals[t].ty.equals(String.new("usize")) {
            tags[t] = if x.bits==0 {4} else if x.bits==1 {9} else {0};
        } else if (k.op==1 && x.kind==1) || (k.op==2 && x.kind==2 && x.children.len()==0) {
            if phase==1 && a==4 && counter==f.locals.len() {
                counter = x.slot;
                tags[counter] = 5;
                tags[t] = 5;
            } else {
                if phase!=0 && a==0 { return false; }
                tags[t] = a;
            }
        } else if k.op==4 && direct(x,x.slot) && a==3 { tags[t] = 3; }
        else if phase==0 && k.op==6 && k.name.equals(String.new("<=")) { tags[t] = 0; }
        else if phase==0 && k.op==5 && k.name.equals(String.new("assert")) { tags[t] = 0; }
        else if phase==0 && k.op==8 && a==3 && (method(functions[k.slot].name)==2 ||
                starts(functions[k.slot].name,"$core_vec.clear$")) { tags[t] = 0; }
        else if phase==1 && k.op==6 && k.name.equals(String.new("<")) && a==5 && c==2 { tags[t] = 6; }
        else if phase==2 && k.op==6 && k.name.equals(String.new("raw_add")) && a==1 && c==5 { tags[t] = 7; }
        else if phase==2 && k.op==5 && k.name.equals(String.new("raw_read")) && a==7 { tags[t] = 8; }
        else if phase==2 && k.op==8 && method(functions[k.slot].name)==1 && direct(x,x.slot) && a==3 && c==8 {
            tags[t] = 11;
            phase = 3;
        } else if phase==3 && k.op==6 && k.name.equals(String.new("+")) && a==5 && c==9 && t==counter {
            tags[t] = 10;
            phase = 4;
        } else { return false; }
    }
    return false;
}

pub fn materialize(var b: Body, var m: Module, f: Builder, functions: Array<Node>, pc: usize): bool {
    if b.resources || !import_loop(f,functions,pc) { return false; }
    if m.explain { m.explanation.append_string(fmt1("PURO ~ M1 direct byte import\n",functions[b.index].name)); }
    m.declare(String.new("declare void @llvm.memmove.p0.p0.i64(ptr, ptr, i64, i1 immarg)"));
    let src = crate.ir_text.id("%a",f.parameters[0]);
    let n = crate.ir_text.id("%a",f.parameters[1]);
    let dst = crate.ir_text.id("%a",f.parameters[2]);
    b.out.append_string(fmt1("b~:\n",number(pc)));
    let lenp = b.tmp(fmt1("getelementptr { ptr, i64, i64 }, ptr ~, i32 0, i32 1",dst));
    let capp = b.tmp(fmt1("getelementptr { ptr, i64, i64 }, ptr ~, i32 0, i32 2",dst));
    let data = b.load(String.new("ptr"),dst);
    let len = b.load(String.new("i64"),lenp);
    var cap = b.load(String.new("i64"),capp);
    if m.storage.leases.len()!=0 {
        let local = b.tmp(fmt1("icmp eq i64 ~, -9223372036854775552",cap));
        cap = b.tmp(fmt2("select i1 ~, i64 256, i64 ~",local,cap));
    }
    let empty = b.tmp(fmt1("icmp eq i64 ~, 0",len));
    let fits = b.tmp(fmt2("icmp uge i64 ~, ~",cap,n));
    let owned = b.tmp(fmt1("icmp sge i64 ~, 0",cap));
    let room = b.tmp(fmt2("and i1 ~, ~",fits,owned));
    let ready = b.tmp(fmt2("and i1 ~, ~",room,empty));
    // A forward loop can read its prior stores. Require disjoint ranges
    // including the descriptor whose length changes at every scalar push.
    let p = b.tmp(fmt1("ptrtoint ptr ~ to i64",src));
    let q = b.tmp(fmt1("ptrtoint ptr ~ to i64",data));
    let r = b.tmp(fmt1("ptrtoint ptr ~ to i64",dst));
    let disjoint = separate(b,p,n,q,n);
    let stable = separate(b,p,n,r,String.new("24"));
    let safe = b.tmp(fmt2("and i1 ~, ~",disjoint,stable));
    let fast = b.tmp(fmt2("and i1 ~, ~",ready,safe));
    b.branch(fast,String.new("model.import"),crate.ir_text.id("b",f.blocks[pc].next));
    b.out.append_string(fmt3("model.import:\n  call void @llvm.memmove.p0.p0.i64(ptr ~, ptr ~, i64 ~, i1 false)\n",data,src,n));
    b.store(String.new("i64"),n,lenp);
    b.out.append("  ret i8 0\n");
    return true;
}

fn separate(var b: Body, p: String, n: String, q: String, size: String): String {
    let a = b.tmp(fmt2("sub i64 ~, ~",q,p));
    let c = b.tmp(fmt2("sub i64 ~, ~",p,q));
    let left = b.tmp(fmt2("icmp uge i64 ~, ~",a,n));
    let right = b.tmp(fmt2("icmp uge i64 ~, ~",c,size));
    return b.tmp(fmt2("and i1 ~, ~",left,right));
}

// M2 scalar case. Only compare already initialized fields of a live
// mutable class parameter. Never load a constructor's destination.
pub fn changed(var b: Body, var m: Module, f: Builder, k: Block, functions: Array<Node>, ty: String, ptr: String,
               value: String, pc: usize, types: Registry): bool {
    let name = functions[b.index].name;
    if crate.construction_state.method(name,String.new("$init")) { return false; }
    let path = crate.ir_fields.root(f,k.target);
    if path.children.len()!=2 || path.children[0].kind!=1 || path.children[1].kind!=2 ||
       !crate.provenance.contains(f.parameters,path.slot) { return false; }
    let rec = f.locals[path.slot];
    let owner = types.find(rec.ty);
    if (rec.flags & 3)!=2 || owner>=types.instances.len() || !types.instances[owner].handle ||
       m.tracked(rec.ty,rec.layout)!=0 { return false; }
    let field = types.field_type(owner,rec.layout,path.children[1].slot);
    let bits = crate.ir_types.width(field);
    if bits==0 || bits>64 || !ty.equals(fmt1("i~",number(bits))) { return false; }
    if m.explain {
        if bits==1 { m.explanation.append_string(fmt1("PURO ~ M2 changed boolean field\n",name)); }
        else { m.explanation.append_string(fmt2("PURO ~ M2 changed scalar field ~\n",name,ty)); }
    }
    let old = b.load(ty,ptr);
    let diff = b.tmp(fmt3("icmp ne ~ ~, ~",ty,old,value));
    b.branch(diff,crate.ir_text.id("model.write",pc),crate.ir_text.id("b",k.next));
    b.out.append_string(fmt1("model.write~:\n",number(pc)));
    b.store(ty,value,ptr);
    return true;
}
