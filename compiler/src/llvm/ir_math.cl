// Generated arithmetic must never rely on LLVM poison for invalid operands.
use core.string.String;
use crate.expressions.copy_name;
use crate.ir_module.Module;
use crate.ir_body.{Body,Value};
use crate.ir_text.{decimal,number};

pub fn cast(var b: Body, source: Value, width: usize, signed: bool, dest: String, bits: usize): String {
    if width==bits { return copy_name(source.text); }
    let opcode = if width>bits {"trunc "} else if signed {"sext "} else {"zext "};
    var out = String.new(opcode);
    out.append_string(source.typed());
    out.append(" to ");
    out.append_string(dest);
    return b.tmp(out);
}

fn float_op(op: String): str {
    if op.equals(String.new("+")) { return "fadd"; }
    if op.equals(String.new("-")) { return "fsub"; }
    if op.equals(String.new("*")) { return "fmul"; }
    if op.equals(String.new("/")) { return "fdiv"; }
    if op.equals(String.new("%")) { return "frem"; }
    if op.equals(String.new("==")) { return "fcmp oeq"; }
    if op.equals(String.new("!=")) { return "fcmp une"; }
    if op.equals(String.new("<")) { return "fcmp olt"; }
    if op.equals(String.new("<=")) { return "fcmp ole"; }
    if op.equals(String.new(">")) { return "fcmp ogt"; }
    if op.equals(String.new(">=")) { return "fcmp oge"; }
    return "";
}

fn int_op(op: String, signed: bool): str {
    if op.equals(String.new("+")) { return "add"; }
    if op.equals(String.new("-")) { return "sub"; }
    if op.equals(String.new("*")) { return "mul"; }
    if op.equals(String.new("/")) { return if signed {"sdiv"} else {"udiv"}; }
    if op.equals(String.new("%")) { return if signed {"srem"} else {"urem"}; }
    if op.equals(String.new("<<")) { return "shl"; }
    if op.equals(String.new(">>")) { return if signed {"ashr"} else {"lshr"}; }
    if op.equals(String.new("&")) { return "and"; }
    if op.equals(String.new("|")) { return "or"; }
    if op.equals(String.new("^")) { return "xor"; }
    if op.equals(String.new("==")) { return "icmp eq"; }
    if op.equals(String.new("!=")) { return "icmp ne"; }
    if op.equals(String.new("<")) { return if signed {"icmp slt"} else {"icmp ult"}; }
    if op.equals(String.new("<=")) { return if signed {"icmp sle"} else {"icmp ule"}; }
    if op.equals(String.new(">")) { return if signed {"icmp sgt"} else {"icmp ugt"}; }
    if op.equals(String.new(">=")) { return if signed {"icmp sge"} else {"icmp uge"}; }
    return "";
}

fn checked_op(var m: Module, var b: Body, op: str, signed: bool, left: Value, right: Value, unwind: usize): String {
    var name = String.new(if signed {"@llvm.s"} else {"@llvm.u"});
    name.append(op);
    name.append(".with.overflow.");
    name.append_string(left.ty);
    var pair = String.new("{ ");
    pair.append_string(left.ty);
    pair.append(", i1 }");
    var signature = copy_name(pair);
    signature.append(" ");
    signature.append_string(name);
    signature.append("(");
    var declaration = String.new("declare ");
    declaration.append_string(signature);
    declaration.append_string(left.ty);
    declaration.append(", ");
    declaration.append_string(left.ty);
    declaration.append(")");
    m.declare(declaration);
    var instruction = String.new("call ");
    instruction.append_string(signature);
    instruction.append_string(left.typed());
    instruction.append(", ");
    instruction.append_string(right.typed());
    instruction.append(")");
    let result = b.tmp(instruction);
    let failed = b.extract(pair,result,1);
    b.guard(failed,true,"arith_ok",unwind);
    return b.extract(pair,result,0);
}

fn division(var b: Body, left: Value, right: Value, width: usize, signed: bool, unwind: usize) {
    let zero = b.binary("icmp eq",left.ty,right.text,String.new("0"));
    if signed {
        let high: u128 = 1;
        let min = b.binary("icmp eq",left.ty,left.text,decimal(high << (width-1)));
        let minus_one = b.binary("icmp eq",left.ty,right.text,String.new("-1"));
        let overflow = b.binary("and",String.new("i1"),min,minus_one);
        let invalid = b.binary("or",String.new("i1"),zero,overflow);
        b.guard(invalid,true,"div_ok",unwind);
    } else { b.guard(zero,true,"div_ok",unwind); }
}

pub fn binary(var m: Module, var b: Body, op: String, left: Value, right: Value,
              signed: bool, width: usize, count_width: usize, checked: bool, unwind: usize): String {
    if left.ty.equals(String.new("float")) || left.ty.equals(String.new("double")) {
        let code = float_op(op);
        if code=="" {
            m.fail("unsupported LLVM floating-point operation");
            return String.new("");
        }
        return b.binary(code,left.ty,left.text,right.text);
    }
    if left.ty.len()==0 || left.ty.at(0)!=105 {
        m.fail("unsupported LLVM aggregate binary operation");
        return String.new("");
    }
    let code = int_op(op,signed);
    if code=="" {
        m.fail("unsupported LLVM binary operation");
        return String.new("");
    }
    if checked && (code=="add" || code=="sub" || code=="mul") {
        return checked_op(m,b,code,signed,left,right,unwind);
    }
    if code=="shl" || code=="ashr" || code=="lshr" {
        if checked {
            let invalid = b.binary("icmp uge",right.ty,right.text,number(width));
            b.guard(invalid,true,"shift_ok",unwind);
        }
        let masked = b.binary("and",right.ty,right.text,number(width-1));
        let count = Value.new(copy_name(right.ty),masked);
        let amount = cast(b,count,count_width,false,left.ty,width);
        return b.binary(code,left.ty,left.text,amount);
    }
    if op.equals(String.new("/")) || op.equals(String.new("%")) {
        division(b,left,right,width,signed,unwind);
    }
    return b.binary(code,left.ty,left.text,right.text);
}
