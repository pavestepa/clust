// Operation 21 is a system-scope memory effect, even when the result is
// unused. The verifier has checked widths, permissions and both orders.
use core.string.String;
use crate.atomics.{RELAXED,ACQUIRE,RELEASE,ACQ_REL,SEQ_CST};
use crate.ir_body.Body;
use crate.ir_format.{fmt1,fmt2,fmt3,fmt4,fmt5,fmt6};
use crate.ir_module.Module;
use crate.ir_text.{id,number};
use crate.ir_values.{operand,source};
use crate.flow.{Builder,Block};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;

fn ordering(code: usize): String {
    if code==RELAXED { return String.new("monotonic"); }
    if code==ACQUIRE { return String.new("acquire"); }
    if code==RELEASE { return String.new("release"); }
    if code==ACQ_REL { return String.new("acq_rel"); }
    assert(code==SEQ_CST);
    return String.new("seq_cst");
}

fn opcode(name: String): String {
    if name.equals(String.new("atomic_exchange")) { return String.new("xchg"); }
    if name.equals(String.new("atomic_fetch_add")) { return String.new("add"); }
    if name.equals(String.new("atomic_fetch_sub")) { return String.new("sub"); }
    if name.equals(String.new("atomic_fetch_and")) { return String.new("and"); }
    if name.equals(String.new("atomic_fetch_or")) { return String.new("or"); }
    assert(name.equals(String.new("atomic_fetch_xor")));
    return String.new("xor");
}

pub fn emit(var b: Body, var m: Module, f: Builder, block: Block, unwind: usize,
            types: Registry, items: Array<ModuleDecl>): String {
    let order = ordering(block.slot%8);
    if block.args.len()==0 {
        b.out.append_string(fmt1("  fence ~\n",order));
        return String.new("0");
    }
    let ptr = operand(b,m,f,block.args[0],types,items);
    let word = crate.io_calls.element(source(f,block.args[0]));
    let bits = crate.ir_types.width(word);
    let alignment = number(bits/8);
    let ty = id("i",bits);
    // Misaligned atomic accesses cannot be repaired by an ordinary byte copy.
    let address = b.tmp(fmt1("ptrtoint ptr ~ to i64",ptr.text));
    let low = b.tmp(fmt2("and i64 ~, ~",address,number(bits/8-1)));
    let aligned = b.tmp(fmt1("icmp eq i64 ~, 0",low));
    let present = b.tmp(fmt1("icmp ne ptr ~, null",ptr.text));
    let valid = b.tmp(fmt2("and i1 ~, ~",present,aligned));
    b.guard(valid,false,"atomic_ok",unwind);
    if block.args.len()==1 {
        return b.tmp(fmt4("load atomic ~, ptr ~ ~, align ~",ty,ptr.text,order,alignment));
    }
    let value = operand(b,m,f,block.args[1],types,items);
    if block.name.equals(String.new("atomic_store")) {
        b.out.append_string(fmt4("  store atomic ~, ptr ~ ~, align ~\n",value.typed(),ptr.text,order,alignment));
        return String.new("0");
    }
    if block.args.len()==3 {
        let desired = operand(b,m,f,block.args[2],types,items);
        let failure = ordering(block.slot/8);
        let pair = b.tmp(fmt6("cmpxchg ptr ~, ~, ~ ~ ~, align ~",ptr.text,value.typed(),desired.typed(),order,failure,alignment));
        return b.extract(fmt1("{ ~, i1 }",ty),pair,0);
    }
    return b.tmp(fmt5("atomicrmw ~ ptr ~, ~ ~, align ~",opcode(block.name),ptr.text,value.typed(),order,alignment));
}
