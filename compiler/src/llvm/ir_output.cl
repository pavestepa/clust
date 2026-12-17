// Thread a write failure through the caller's unwind block. A Clust str
// is a byte range, so a zero byte cannot terminate a print early.
use core.string.String;
use crate.ir_body.{Body,Value};
use crate.ir_module.Module;
use crate.ir_text.{id,number};
use crate.ir_math.cast;
use crate.diagnostic.append_number;

fn checked(var b: Body, result: String, unwind: usize) {
    let bad = b.binary("icmp slt",String.new("i32"),result,String.new("0"));
    b.guard(bad,true,"output_ok",unwind);
}

fn byte(var b: Body, arg: String, unwind: usize) {
    var instruction = String.new("call i32 @putchar(i32 ");
    instruction.append_string(arg);
    instruction.append(")");
    let result = b.tmp(instruction);
    checked(b,result,unwind);
}

fn text(var b: Body, value: String, unwind: usize) {
    let slice = String.new("{ ptr, i64 }");
    let ptr = b.extract(slice,value,0);
    let len = b.extract(slice,value,1);
    let n = b.serial;
    let start = id("start",n);
    let loop_name = id("print",n);
    let index = id("%index",n);
    let next = id("%next",n);
    let advance = id("advance",n);
    let printed = id("printed",n);
    let output = id("byte",n);
    b.out.append("  br label %");
    b.out.append_string(start);
    b.out.append("\n");
    b.out.append_string(start);
    b.out.append(":\n  br label %");
    b.out.append_string(loop_name);
    b.out.append("\n");
    b.out.append_string(loop_name);
    b.out.append(":\n  ");
    b.out.append_string(index);
    b.out.append(" = phi i64 [0, %");
    b.out.append_string(start);
    b.out.append("], [");
    b.out.append_string(next);
    b.out.append(", %");
    b.out.append_string(advance);
    b.out.append("]\n");
    let done = b.binary("icmp eq",String.new("i64"),index,len);
    b.branch(done,printed,output);
    b.out.append_string(output);
    b.out.append(":\n");
    var gep = String.new("getelementptr i8, ptr ");
    gep.append_string(ptr);
    gep.append(", i64 ");
    gep.append_string(index);
    let address = b.tmp(gep);
    let loaded = b.load(String.new("i8"),address);
    var widen = String.new("zext i8 ");
    widen.append_string(loaded);
    widen.append(" to i32");
    let arg = b.tmp(widen);
    byte(b,arg,unwind);
    b.out.append("  br label %");
    b.out.append_string(advance);
    b.out.append("\n");
    b.out.append_string(advance);
    b.out.append(":\n  ");
    b.out.append_string(next);
    b.out.append(" = add i64 ");
    b.out.append_string(index);
    b.out.append(", 1\n  br label %");
    b.out.append_string(loop_name);
    b.out.append("\n");
    b.out.append_string(printed);
    b.out.append(":\n");
}

// Pass the source kind independently of the physical type. A borrowed
// string slice and a managed string can have the same LLVM layout.
pub fn output(var m: Module, var b: Body, value: Value, integer_width: usize,
              signed: bool, slice: bool, newline: bool, unwind: usize) {
    m.declare(String.new("declare i32 @putchar(i32)"));
    if integer_width!=0 {
        if integer_width>64 { m.fail("wide integer output needs decimal conversion"); return; }
        let arg = cast(b,value,integer_width,signed,String.new("i64"),64);
        let format = m.literal(String.new(if signed {"%lld\x00"} else {"%llu\x00"}));
        let ptr = b.extract(String.new("{ ptr, i64 }"),format,0);
        m.declare(String.new("declare i32 @printf(ptr, ...)"));
        var print = String.new("call i32 (ptr, ...) @printf(ptr ");
        print.append_string(ptr);
        print.append(", i64 ");
        print.append_string(arg);
        print.append(")");
        let result = b.tmp(print);
        checked(b,result,unwind);
    } else if slice {
        text(b,value.text,unwind);
    } else if value.ty.equals(String.new("i1")) {
        let yes = m.literal(String.new("true"));
        let no = m.literal(String.new("false"));
        var select = String.new("select i1 ");
        select.append_string(value.text);
        select.append(", { ptr, i64 } ");
        select.append_string(yes);
        select.append(", { ptr, i64 } ");
        select.append_string(no);
        let chosen = b.tmp(select);
        text(b,chosen,unwind);
    } else { m.fail("unsupported scalar output type"); return; }
    if newline { byte(b,String.new("10"),unwind); }
}
