// Prove the complete observer, including the zero seed, loop guard and
// both exits. Every read is a byte at i and every step advances by one.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.semantic_match.Walk;
use crate.ir_body.Body;
use crate.ir_format.{fmt1,fmt2};

pub fn sum(f: Builder, functions: Array<Node>, views: Array<bool>): bool {
    if !crate.semantic_match.input(f) || f.parameters.len()!=1 || !f.result.equals(String.new("u64")) { return false; }
    var w = Walk.new(f);
    w.closed = true;
    if !w.loan(f,f.parameters[0]) { return false; }
    let input = w.dst+0;
    if !w.seed(f,"u64") { return false; }
    let acc = w.dst+0;
    if !w.seed(f,"usize") { return false; }
    let index = w.dst+0;
    if !w.next(f,3) { return false; }
    let head = w.pc+0;
    if !w.read(f,index) { return false; }
    let i = w.dst+0;
    if !w.length(f,functions,input) { return false; }
    let len = w.dst+0;
    if !w.binary(f,"<",i,len) || !w.branch(f) { return false; }
    let exit = f.blocks[w.last].other+0;
    if !w.read(f,acc) { return false; }
    let prev = w.dst+0;
    if !w.loan(f,input) { return false; }
    let loan = w.dst+0;
    if !w.read(f,index) || !w.byte(f,functions,views,loan) || !w.cast_to(f,"u64") { return false; }
    let item = w.dst+0;
    if !w.update(f,acc,prev,item) || !w.increment(f,index,"usize") || !w.back(f,head) { return false; }
    w.pc = exit;
    return w.read(f,acc) && w.finish(f);
}

// Invariant on each successful edge: aggregate = sum(table).
// old <= aggregate <= 65536 * 255. The caller stores the byte immediately
// after this update, with no possible failure or observer in between.
pub fn replace(var b: Body, ptr: String, byte: String) {
    let old = b.tmp(fmt1("load i8, ptr ~",ptr));
    let before = b.tmp(fmt1("zext i8 ~ to i64",old));
    let after = b.tmp(fmt1("zext i8 ~ to i64",byte));
    let total = b.tmp(String.new("load i64, ptr %sem.aggregate"));
    let rest = b.tmp(fmt2("sub nuw i64 ~, ~",total,before));
    let next = b.tmp(fmt2("add nuw i64 ~, ~",rest,after));
    b.store(String.new("i64"),next,String.new("%sem.aggregate"));
}
