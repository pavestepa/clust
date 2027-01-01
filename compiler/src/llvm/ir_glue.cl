use crate.ir_format.{fmt1,fmt2,fmt3,fmt4};
// A destructor failure is recorded once. Remaining elements still run
// with that failure pending, and a second failure terminates immediately.
use core.string.String;
use crate.ir_text.{id,number};
use crate.ir_module.Module;

pub fn begin(index: usize, moved: bool): String {
    var out = fmt1("define internal i8 @clust.f~(ptr %fault, ptr %v",number(index));
    if moved { out.append(", ptr %moved"); }
    out.append(") {\nentry:\n  %part_fault = alloca i1\n");
    return out;
}

pub fn finish(var out: String) {
    out.append("  ret i8 0\nabort:\n  call void @abort()\n  unreachable\n}\n");
}

pub fn call(var out: String, target: usize, ptr: String, n: usize, first: usize) {
    if target>=first {
        out.append_string(fmt2("  call i8 @clust.f~(ptr %fault, ptr ~)\n",number(target),ptr));
        return;
    }
    out.append_string(fmt2("  store i1 false, ptr %part_fault\n  call i8 @clust.f~(ptr %part_fault, ptr ~)\n",number(target),ptr));
    out.append_string(fmt4("  %failed~ = load i1, ptr %part_fault\n  br i1 %failed~, label %record~, label %next~\n",number(n),number(n),number(n),number(n)));
    out.append_string(fmt4("record~:\n  %pending~ = load i1, ptr %fault\n  br i1 %pending~, label %abort, label %first~\n",number(n),number(n),number(n),number(n)));
    out.append_string(fmt3("first~:\n  store i1 true, ptr %fault\n  br label %next~\nnext~:\n",number(n),number(n),number(n)));
}

pub fn adapter(var m: Module, drop_id: usize): usize {
    // A weak target owns a synthetic drop function directly after the
    // user functions. It too must report through a fresh fault flag.
    let first = m.may_fault.len()+m.observers.keys.len();
    if drop_id==0 || drop_id>first { return drop_id; }
    let key = id("$element$",drop_id);
    let known = m.drop_for(key);
    if known!=0 { return known; }
    let index = m.may_fault.len()+m.helpers;
    m.helpers += 1;
    if drop_id<=m.may_fault.len() { m.required.push(drop_id-1); }
    m.drop_keys.push(key);
    m.drop_layouts.push(0);
    m.drop_ids.push(index+1);
    var out = begin(index,false);
    call(out,drop_id-1,String.new("%v"),1,first);
    finish(out);
    m.glue.append_string(out);
    return index+1;
}

pub fn prefix(var out: String, element: String, target: usize) {
    out.append("  %count = load i64, ptr %lenp\n  store i64 0, ptr %lenp\n  %empty = icmp eq i64 %count, 0\n");
    out.append("  br i1 %empty, label %done, label %destroy\ndestroy:\n  %index = phi i64 [ 0, %entry ], [ %next, %destroy ]\n");
    out.append_string(fmt2("  %slot = getelementptr ~, ptr %data, i64 %index\n  call i8 @clust.f~(ptr %fault, ptr %slot)\n",element,number(target)));
    out.append("  %next = add nuw i64 %index, 1\n  %more = icmp ult i64 %next, %count\n  br i1 %more, label %destroy, label %done\ndone:\n");
}

pub fn discard(var out: String, element: String, input: str, target: usize) {
    out.append_string(fmt4("  %discard = alloca ~\n  store ~ ~, ptr %discard\n  call i8 @clust.f~(ptr %fault, ptr %discard)\n",element,element,String.new(input),number(target)));
}
