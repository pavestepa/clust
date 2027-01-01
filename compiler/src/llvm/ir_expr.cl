use crate.ir_format.{fmt1,fmt2,fmt3,fmt4};
use core.string.String;
use crate.ir_body.{Body,Value};
use crate.ir_module.Module;
use crate.ir_text.{id,number,decimal,starts};
use crate.ir_values.{place,operand,source,aggregate};
use crate.ir_types.{reference,width};
use crate.expressions.copy_name;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;

fn call(var b: Body, var m: Module, f: Builder, block: Block, ty: String, unwind: usize,
        types: Registry, items: Array<ModuleDecl>): String {
    var target = id("@clust.f",block.slot);
    var i: usize = 0;
    if block.op==20 {
        let address = operand(b,m,f,block.args[0],types,items);
        if crate.io_calls.callback(source(f,block.args[0])) {
            // Call the foreign entry directly, without Clust's hidden fault pointer.
            let missing = b.tmp(fmt1("icmp eq ptr ~, null",address.text));
            b.guard(missing,true,"callback_ok",unwind);
            var actuals = String.new("");
            i = 1;
            while i<block.args.len() {
                if i>1 { actuals.append(", "); }
                let arg = operand(b,m,f,block.args[i],types,items);
                actuals.append_string(arg.typed());
                i += 1;
            }
            if f.locals[block.target.slot].ty.equals(String.new("()")) {
                b.out.append_string(fmt2("  call void ~(~) nounwind\n",address.text,actuals));
                return String.new("0");
            }
            return b.tmp(fmt3("call ~ ~(~) nounwind",ty,address.text,actuals));
        }
        target = copy_name(address.text);
        i = 1;
    }
    let pc = unwind-f.blocks.len();
    if block.op==8 { target.append_string(crate.puro_snapshots.target(m,b.index,pc)); }
    let compact = b.compact.len()!=0 && crate.provenance.contains(b.compact,pc);
    if compact { target.append(".index32"); }
    let pooled = crate.ir_pool.pooled(m,b.index,pc);
    let column = crate.ir_columns.lookup(m,b.index,pc,false);
    let read = crate.ir_columns.lookup(m,b.index,pc,true);
    var arg_id = block.args.len();
    var base: usize = 0;
    if read<m.columns.len() {
        let c = m.columns[read];
        let reader = c.readers[crate.ir_columns.reader(c,pc)];
        arg_id = reader.arg;
        base = reader.slot;
        target.append_string(crate.ir_columns.suffix(b.index,pc));
    }
    var args = String.new("ptr %fault");
    while i<block.args.len() {
        let arg = block.args[i];
        args.append(", ");
        if i==arg_id {
            let at = b.tmp(fmt1("load ptr, ptr %puro.base~",number(base)));
            args.append("ptr ");
            args.append_string(at);
        } else if arg.kind==2 {
            let at = place(b,m,f,arg,unwind,types,items);
            args.append("ptr ");
            args.append_string(at.text);
        } else if arg.kind==1 && reference(f.locals[arg.slot],types)!=0 {
            args.append_string(id("ptr %l",arg.slot));
        } else {
            let value = operand(b,m,f,arg,types,items);
            args.append_string(value.typed());
        }
        i += 1;
    }
    let site = crate.ir_regions.lookup(m,b.index,unwind-f.blocks.len());
    if column<m.columns.len() {
        let c = m.columns[column];
        target.append_string(c.suffix());
        var j: usize = 0;
        while j<c.calls.len() {
            if c.calls[j].pc==pc && c.calls[j].field==1 { args.append_string(id(", i64 ",if pooled {0} else if c.count==0 {4} else {c.count})); }
            j += 1;
        }
    } else if site<m.accesses.len() && m.accesses[site].kind==4 {
        target.append(".sized");
        args.append_string(id(", i64 ",if pooled {0} else {m.accesses[site].root}));
    }
    crate.ir_cleanup.consumed(b,block);
    var instruction = fmt3("call ~ ~(~)",ty,target,args);
    i = 0;
    while i<m.forward.len() {
        let hint = m.forward[i];
        if hint.id==b.index && hint.pc==unwind-f.blocks.len() && hint.root==block.slot { instruction.append(" alwaysinline"); }
        i += 1;
    }
    let result = b.tmp(instruction);
    if block.op==8 && m.packed.len()!=0 { crate.ir_columns.scatter(b,m,f,pc,types,items); }
    if block.op==20 || m.may_fault[block.slot] {
        let failed = b.tmp(String.new("load i1, ptr %fault"));
        b.guard(failed,true,"call_ok",unwind);
    }
    if compact && m.views[block.slot] { return crate.frontier.restore(b,pc,result); }
    if column<m.columns.len() && m.columns[column].snapshots.len()!=0 && m.views[block.slot] {
        let local = f.locals[block.target.slot];
        let logical = crate.ir_types.physical(local.ty,local.layout,types,items,m);
        return crate.ir_columns.restore(b,m.columns[column],block.target.slot,result,logical);
    }
    return result;
}

fn unary(var b: Body, var m: Module, name: String, key: String, v: Value, unwind: usize): String {
    let a = v.text;
    let ty = v.ty;
    if name.equals(String.new("assert")) {
        b.serial += 1;
        b.guard(a,false,"assert_ok",unwind);
    } else if name.equals(String.new("-")) {
        if ty.equals(String.new("float")) || ty.equals(String.new("double")) { return b.tmp(fmt2("fneg ~ ~",ty,a)); }
        if m.checked {
            let high: u128 = 1;
            let min = decimal(high << (width(key)-1));
            let bad = b.tmp(fmt3("icmp eq ~ ~, ~",ty,a,min));
            b.guard(bad,true,"neg_ok",unwind);
        }
        return b.tmp(fmt2("sub ~ 0, ~",ty,a));
    } else if name.equals(String.new("!")) || name.equals(String.new("~")) {
        return b.tmp(fmt2("xor ~ ~, -1",ty,a));
    } else if name.equals(String.new("io_print")) || name.equals(String.new("io_println")) {
        let tag = crate.hir.integer(key);
        let bits: usize = if tag<12 {width(key)} else {0};
        crate.ir_output.output(m,b,v,bits,tag<6,key.equals(String.new("str")),name.equals(String.new("io_println")),unwind);
    } else if name.equals(String.new("str_byte_len")) {
        return b.extract(ty,a,1);
    } else if name.equals(String.new("write_byte")) {
        m.declare(String.new("declare i32 @putchar(i32)"));
        let arg = b.tmp(fmt1("zext i8 ~ to i32",a));
        let result = b.tmp(fmt1("call i32 @putchar(i32 ~)",arg));
        let failed = b.tmp(fmt1("icmp slt i32 ~, 0",result));
        b.guard(failed,true,"write_ok",unwind);
    } else if name.equals(String.new("unicode_scalar_or_replacement")) {
        let high = b.tmp(fmt1("icmp ugt i32 ~, 1114111",a));
        let offset = b.tmp(fmt1("sub i32 ~, 55296",a));
        let surrogate = b.tmp(fmt1("icmp ult i32 ~, 2048",offset));
        let invalid = b.tmp(fmt2("or i1 ~, ~",high,surrogate));
        return b.tmp(fmt2("select i1 ~, i32 65533, i32 ~",invalid,a));
    } else { m.fail("unsupported LLVM unary operation"); }
    return String.new("0");
}

fn strings(var b: Body, var m: Module, op: String, a: Value, c: Value, unwind: usize): String {
    let ty = a.ty;
    if op.equals(String.new("str_byte_at")) {
        let n = b.extract(ty,a.text,1);
        let ok = b.tmp(fmt2("icmp ult i64 ~, ~",c.text,n));
        b.guard(ok,false,"byte_ok",unwind);
        let data = b.extract(ty,a.text,0);
        let ptr = b.tmp(fmt2("getelementptr i8, ptr ~, i64 ~",data,c.text));
        return b.tmp(fmt1("load i8, ptr ~",ptr));
    }
    if op.equals(String.new("str_join")) {
        m.declare(String.new("declare ptr @clust_text_join_v1(ptr,i64,ptr,i64)"));
        m.text_runtime = true;
        let x = b.extract(ty,a.text,0);
        let n = b.extract(ty,a.text,1);
        let y = b.extract(ty,c.text,0);
        let k = b.extract(ty,c.text,1);
        let data = b.tmp(fmt4("call ptr @clust_text_join_v1(ptr ~, i64 ~, ptr ~, i64 ~)",x,n,y,k));
        let failed = b.tmp(fmt1("icmp eq ptr ~, null",data));
        b.guard(failed,true,"join_ok",unwind);
        let len = b.tmp(fmt2("add i64 ~, ~",n,k));
        let desc = b.tmp(fmt2("insertvalue ~ zeroinitializer, ptr ~, 0",ty,data));
        return b.tmp(fmt3("insertvalue ~ ~, i64 ~, 1",ty,desc,len));
    }
    if op.equals(String.new("str_slice")) {
        m.declare(crate.ir_runtime.boundary());
        let data = b.extract(ty,a.text,0);
        let length = b.extract(ty,a.text,1);
        let start = b.extract(c.ty,c.text,0);
        let end = b.extract(c.ty,c.text,1);
        let left = b.tmp(fmt3("call i1 @clust.str.boundary(ptr ~, i64 ~, i64 ~)",data,length,start));
        let right = b.tmp(fmt3("call i1 @clust.str.boundary(ptr ~, i64 ~, i64 ~)",data,length,end));
        let both = b.tmp(fmt2("and i1 ~, ~",left,right));
        let ordered = b.tmp(fmt2("icmp ule i64 ~, ~",start,end));
        let valid = b.tmp(fmt2("and i1 ~, ~",both,ordered));
        b.guard(valid,false,"slice_ok",unwind);
        let ptr = b.tmp(fmt2("getelementptr i8, ptr ~, i64 ~",data,start));
        let bytes = b.tmp(fmt2("sub i64 ~, ~",end,start));
        let result = b.tmp(fmt2("insertvalue ~ zeroinitializer, ptr ~, 0",ty,ptr));
        return b.tmp(fmt3("insertvalue ~ ~, i64 ~, 1",ty,result,bytes));
    }
    if !op.equals(String.new("str_prefix")) && !op.equals(String.new("str_suffix")) &&
       !op.equals(String.new("str_equal")) { m.fail("unknown LLVM string operation"); return String.new(""); }
    let n = b.extract(ty,a.text,1);
    let k = b.extract(ty,c.text,1);
    let pred = if op.equals(String.new("str_equal")) {"eq"} else {"uge"};
    let same = b.tmp(fmt3("icmp ~ i64 ~, ~",String.new(pred),n,k));
    let count = b.tmp(fmt2("select i1 ~, i64 ~, i64 0",same,k));
    var x = b.extract(ty,a.text,0);
    if op.equals(String.new("str_suffix")) {
        let offset = b.tmp(fmt2("sub i64 ~, ~",n,count));
        x = b.tmp(fmt2("getelementptr i8, ptr ~, i64 ~",x,offset));
    }
    let y = b.extract(ty,c.text,0);
    m.declare(String.new("declare i32 @memcmp(ptr, ptr, i64)"));
    let cmp = b.tmp(fmt3("call i32 @memcmp(ptr ~, ptr ~, i64 ~)",x,y,count));
    let equal = b.tmp(fmt1("icmp eq i32 ~, 0",cmp));
    return b.tmp(fmt2("and i1 ~, ~",same,equal));
}

pub fn operation(var b: Body, var m: Module, f: Builder, block: Block, ty: String, unwind: usize,
                 types: Registry, items: Array<ModuleDecl>): String {
    let k = block.op;
    if k==21 { return crate.ir_atomics.emit(b,m,f,block,unwind,types,items); }
    if k==8 || k==20 { return call(b,m,f,block,ty,unwind,types,items); }
    if k==9 || k==10 { return aggregate(b,m,f,block,ty,types,items); }
    let dest = f.locals[block.target.slot];
    if k==14 {
        if m.tracked(dest.ty,dest.layout)!=0 { return crate.ir_weak.allocate(b,m,ty,unwind,unwind-f.blocks.len()); }
        return String.new("zeroinitializer");
    }
    if k==5 && (block.name.equals(String.new("raw_addr")) || block.name.equals(String.new("raw_addr_mut"))) {
        let path = place(b,m,f,block.args[0],unwind,types,items);
        return copy_name(path.text);
    }
    if k==5 && block.name.equals(String.new("task_ready")) {
        let path = place(b,m,f,block.args[0],unwind,types,items);
        let task = b.load(String.new("ptr"),path.text);
        m.runtime = true;
        m.declare(String.new("declare i32 @clust_task_ready_v1(ptr)"));
        let ready = b.tmp(fmt1("call i32 @clust_task_ready_v1(ptr ~)",task));
        return b.tmp(fmt1("icmp ne i32 ~, 0",ready));
    }
    if k==5 && block.name.equals(String.new("weak_identity")) {
        let path = place(b,m,f,block.args[0],unwind,types,items);
        return crate.ir_weak.token(b,m,f,block,path.text,types,items);
    }
    if k==2 || k==3 || k==4 || k==11 || k==12 || k==16 || k==17 || k==18 || k==13 {
        let addr = place(b,m,f,block.args[0],unwind,types,items);
        if k==2 || k==3 || k==18 {
            let loaded = b.load(addr.ty,addr.text);
            if k==2 && crate.shared_calls.handle(f.locals[block.target.slot].ty) {
                crate.ir_shared.retain(b,addr.ty,loaded);
            }
            return loaded;
        }
        if k==11 { return b.load(String.new("i32"),addr.text); }
        if k==13 {
            let second = place(b,m,f,block.args[1],unwind,types,items);
            let base = f.locals[block.args[0].slot];
            let other = f.locals[block.args[1].slot];
            let left = crate.ir_weak.identity(b,m,base.ty,base.layout,addr.text,types,items);
            let right = crate.ir_weak.identity(b,m,other.ty,other.layout,second.text,types,items);
            return b.tmp(fmt2("icmp eq ptr ~, ~",left,right));
        }
        return copy_name(addr.text);
    }
    if block.args.len()==0 { m.fail("unsupported LLVM operation"); return String.new(""); }
    let a = operand(b,m,f,block.args[0],types,items);
    if k==15 && m.tracked(dest.ty,dest.layout)!=0 { crate.ir_weak.complete(b,ty,a.text,if m.observers.families {m.tracked(dest.ty,dest.layout)} else {0}); }
    if k==1 || k==15 { return copy_name(a.text); }
    let key = source(f,block.args[0]);
    if starts(block.name,"shared_") { return crate.ir_shared.operation(b,m,f,block,a,ty,types,items); }
    if k==5 && block.name.equals(String.new("weak_alive")) { return crate.ir_weak.alive(b,a.text); }
    if k==5 && block.name.equals(String.new("raw_callback_null")) { return String.new("null"); }
    if k==5 && block.name.equals(String.new("raw_field")) {
        let record = crate.ir_types.physical(crate.io_calls.element(key),0,types,items,m);
        return b.tmp(fmt3("getelementptr ~, ptr ~, i32 0, i32 ~",record,a.text,number(block.slot)));
    }
    if k==5 && block.name.equals(String.new("raw_read")) { return b.load(ty,a.text); }
    if k==5 && block.name.equals(String.new("raw_recover")) { return b.tmp(fmt1("inttoptr i64 ~ to ptr",a.text)); }
    if k==5 && (block.name.equals(String.new("raw_expose")) || block.name.equals(String.new("raw_expose_mut"))) {
        return b.tmp(fmt1("ptrtoint ptr ~ to i64",a.text));
    }
    if k==5 { return unary(b,m,block.name,key,a,unwind); }
    let signed = crate.hir.integer(key)<6;
    if k==7 {
        if crate.io_calls.pointer(key) && crate.io_calls.pointer(block.name) { return copy_name(a.text); }
        let target = width(block.name);
        if target==0 || width(key)==0 || key.equals(String.new("bool")) {
            m.fail("unsupported LLVM cast source");
            return String.new("");
        }
        return crate.ir_math.cast(b,a,width(key),signed,ty,target);
    }
    if k==6 {
        let c = operand(b,m,f,block.args[1],types,items);
        if block.name.equals(String.new("raw_write")) {
            b.store(c.ty,c.text,a.text);
            return String.new("0");
        }
        if block.name.equals(String.new("raw_add")) || block.name.equals(String.new("raw_sub")) {
            let element = crate.ir_types.physical(crate.io_calls.element(key),0,types,items,m);
            let delta = if block.name.equals(String.new("raw_sub")) {b.tmp(fmt1("sub i64 0, ~",c.text))} else {copy_name(c.text)};
            return b.tmp(fmt3("getelementptr ~, ptr ~, i64 ~",element,a.text,delta));
        }
        if (crate.io_calls.pointer(key) || crate.io_calls.callback(key)) && (block.name.equals(String.new("==")) || block.name.equals(String.new("!="))) {
            let pred = if block.name.equals(String.new("==")) {"eq"} else {"ne"};
            return b.tmp(fmt3("icmp ~ ptr ~, ~",String.new(pred),a.text,c.text));
        }
        if block.name.equals(String.new("weak_access")) { return crate.ir_weak.access(b,m,f,block,a,c,ty,unwind,types,items); }
        if starts(block.name,"str_") { return strings(b,m,block.name,a,c,unwind); }
        if block.name.equals(String.new("assert_disjoint")) {
            let distinct = b.tmp(fmt3("icmp ne ~ ~, ~",a.ty,a.text,c.text));
            b.serial += 1;
            b.guard(distinct,false,"disjoint_ok",unwind);
            return String.new("0");
        }
        let other = source(f,block.args[1]);
        let checked = m.checked;
        return crate.ir_math.binary(m,b,block.name,a,c,signed,width(key),width(other),checked,unwind);
    }
    m.fail("unsupported LLVM operation");
    return String.new("");
}
