use crate.ir_format.{fmt1,fmt2,fmt3,fmt4};
// A zero stamp denotes an uninitialized local. Successful replacement
// assigns the next stamp, so cleanup follows dynamic initialization order.
use core.string.String;
use crate.ir_body.Body;
use crate.ir_module.Module;
use crate.ir_text.{id,number};
use crate.flow.{Builder,Block};

pub fn allocate(var b: Body) {
    if !b.resources { return; }
    b.out.append("  %drop_fault = alloca i1\n  %clock = alloca i64\n  store i64 0, ptr %clock\n");
    var i: usize = 0;
    while i<b.drops.len() {
        if b.drops[i]!=0 {
            b.out.append_string(fmt2("  %stamp~ = alloca i64\n  store i64 0, ptr %stamp~\n",number(i),number(i)));
        }
        i += 1;
    }
}

pub fn initialize(var b: Body, local: usize) {
    crate.ir_partial.reset(b,local);
    let clock = b.tmp(String.new("load i64, ptr %clock"));
    let next = b.tmp(fmt1("add i64 ~, 1",clock));
    b.out.append_string(fmt3("  store i64 ~, ptr %clock\n  store i64 ~, ptr %stamp~\n",next,next,number(local)));
}

pub fn consumed(var b: Body, block: Block) {
    if !b.resources { return; }
    if block.op==3 && block.args[0].children.len()!=0 { crate.ir_partial.forget(b,block.args[0]); }
    if block.op!=3 && !crate.exits.consumes(block,true) { return; }
    var i: usize = if block.op==20 {1} else {0};
    while i<block.args.len() {
        let arg = block.args[i];
        if (arg.kind==1 || block.op==3) && arg.children.len()==0 && b.drops[arg.slot]!=0 {
            b.out.append_string(fmt1("  store i64 0, ptr %stamp~\n",number(arg.slot)));
        }
        i += 1;
    }
}

fn suffix(b: Body, local: usize): String {
    if b.moved[local]!=0 { return id(", ptr %moved",local); }
    return String.new("");
}

fn drop_call(var b: Body, local: usize, unwinding: bool): String {
    let target = b.drops[local]-1;
    let glue = unwinding && target>=b.glue_start;
    b.out.append(if glue {"  store i1 true, ptr %drop_fault\n"} else {"  store i1 false, ptr %drop_fault\n"});
    b.out.append_string(fmt3("  call i8 @clust.f~(ptr %drop_fault, ptr %l~~)\n",number(target),number(local),suffix(b,local)));
    if glue { return String.new("false"); }
    return b.tmp(String.new("load i1, ptr %drop_fault"));
}

pub fn replace(var b: Body, local: usize, ty: String, value: String, complete: bool, unwind: usize) {
    let target = b.drops[local]-1;
    let stamp = b.tmp(fmt1("load i64, ptr %stamp~",number(local)));
    let live = b.tmp(fmt1("icmp ne i64 ~, 0",stamp));
    let n = b.serial;
    b.out.append_string(fmt4("  br i1 ~, label %replace~, label %assign~\nreplace~:\n",live,number(n),number(n),number(n)));
    b.out.append_string(fmt4("  store i64 0, ptr %stamp~\n  call i8 @clust.f~(ptr %fault, ptr %l~~)\n",number(local),number(target),number(local),suffix(b,local)));
    let failed = b.tmp(String.new("load i1, ptr %fault"));
    if complete {
        b.out.append_string(fmt4("  br i1 ~, label %discard~, label %assign~\ndiscard~:\n",failed,number(n),number(n),number(n)));
        b.store(ty,value,id("%l",local));
        crate.ir_partial.reset(b,local);
        let second = drop_call(b,local,true);
        b.out.append_string(fmt4("  br i1 ~, label %double~, label %b~\ndouble~:\n  call void @abort()\n  unreachable\n",second,number(n),number(unwind),number(n)));
    } else {
        b.out.append_string(fmt3("  br i1 ~, label %b~, label %assign~\n",failed,number(unwind),number(n)));
    }
    b.out.append_string(fmt1("assign~:\n",number(n)));
    if complete { initialize(b,local); }
}

fn group(var b: Body, owners: Array<usize>, unwinding: bool) {
    b.serial += 1;
    let n = b.serial;
    b.out.append_string(fmt2("  br label %select~\nselect~:\n",number(n),number(n)));
    var latest = String.new("0");
    var selected = String.new("-1");
    var i: usize = 0;
    while i<owners.len() {
        let local = owners[i];
        let stamp = b.tmp(fmt1("load i64, ptr %stamp~",number(local)));
        let newer = b.tmp(fmt2("icmp ugt i64 ~, ~",stamp,latest));
        selected = b.tmp(fmt3("select i1 ~, i64 ~, i64 ~",newer,number(local),selected));
        latest = b.tmp(fmt3("select i1 ~, i64 ~, i64 ~",newer,stamp,latest));
        i += 1;
    }
    b.out.append_string(fmt2("  switch i64 ~, label %done~ [\n",selected,number(n)));
    i = 0;
    while i<owners.len() {
        let local = owners[i];
        b.out.append_string(fmt3("    i64 ~, label %drop~_~\n",number(local),number(n),number(local)));
        i += 1;
    }
    b.out.append("  ]\n");
    i = 0;
    while i<owners.len() {
        let local = owners[i];
        b.out.append_string(fmt3("drop~_~:\n  store i64 0, ptr %stamp~\n",number(n),number(local),number(local)));
        let failed = drop_call(b,local,unwinding);
        b.out.append_string(fmt3("  br i1 ~, label %failed~, label %select~\n",failed,number(n),number(n)));
        i += 1;
    }
    b.out.append_string(fmt1("failed~:\n",number(n)));
    if !unwinding {
        let pending = b.tmp(String.new("load i1, ptr %fault"));
        b.out.append_string(fmt4("  br i1 ~, label %abort~, label %pending~\npending~:\n",pending,number(n),number(n),number(n)));
        b.out.append_string(fmt2("  store i1 true, ptr %fault\n  br label %select~\nabort~:\n",number(n),number(n)));
    }
    b.out.append_string(fmt1("  call void @abort()\n  unreachable\ndone~:\n",number(n)));
}

pub fn end_storage(var b: Body, f: Builder, block: Block) {
    let unwinding = f.blocks[block.next].kind==1;
    var emitted = false;
    var scope = f.parents.len();
    while b.resources && scope!=0 {
        scope -= 1;
        var owners: Array<usize> = [];
        var i: usize = 0;
        while i<b.drops.len() {
            if b.drops[i]!=0 && f.owners[i]==scope && crate.provenance.contains(block.ends,i) { owners.push(i); }
            i += 1;
        }
        if owners.len()!=0 {
            group(b,owners,unwinding);
            emitted = true;
        }
    }
    if unwinding { crate.ir_fields.unwind(b,f); }
    if emitted && !unwinding {
        let failed = b.tmp(String.new("load i1, ptr %fault"));
        b.branch(failed,String.new("b1"),id("b",block.next));
    } else { b.jump(block.next); }
}
