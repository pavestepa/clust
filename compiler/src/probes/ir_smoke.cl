// Standalone emitter exercise. Compile this overlay with the frontend's
// shared modules (diagnostic, expressions, loader, source and dependencies).
mod ir_text;
mod ir_body;
mod ir_module;
mod ir_math;
mod ir_output;
mod ir_effects;

use core.string.String;
use crate.ir_text.{float_text,decimal};
use crate.ir_module.Module;
use crate.ir_body.{Body,Value};
use crate.ir_math.binary;
use crate.ir_output.output;

extern "C" fn write(fd: i32, data: Array<u8>): i64;

fn scalar(value: str): Value {
    return Value.new(String.new("i32"),String.new(value));
}

fn program(): String {
    var m = Module.new();
    var b = Body.new();
    m.body.append("define i32 @main() {\nentry:\n");
    let sum = binary(m,b,String.new("+"),scalar("40"),scalar("2"),true,32,32,true,1);
    let result = Value.new(String.new("i32"),sum);
    output(m,b,result,32,true,false,true,1);
    let message = m.literal(String.new("a\x00b"));
    let text = Value.new(String.new("{ ptr, i64 }"),message);
    output(m,b,text,0,false,true,true,1);
    binary(m,b,String.new("+"),scalar("2147483647"),scalar("1"),true,32,32,true,2);
    b.out.append("  ret i32 1\nb1:\n  ret i32 2\nb2:\n  ret i32 0\n}\n");
    m.body.append_string(b.out);
    assert(m.error.len()==0);
    return m.finish();
}

pub fn main(): i32 {
    assert(decimal(340282366920938463463374607431768211455).equals(String.new("340282366920938463463374607431768211455")));
    assert(float_text(2147483648,true).equals(String.new("0x8000000000000000")));
    assert(float_text(1,true).equals(String.new("0x36A0000000000000")));
    assert(float_text(1065353216,true).equals(String.new("0x3FF0000000000000")));
    let bytes = crate.loader.bytes(program());
    let size = bytes.len() as i64;
    unsafe* { if write(1,bytes)!=size { return 1; } }
    return 0;
}
