// Alternate ABI for a single verified synchronous call. The frame contains
// (input, length), two (destination, capacity) pairs and two commit lengths.
// A failed attempt publishes nothing. The owner can retry the ordinary ABI.
use core.string.String;
use crate.flow.Builder;
use crate.ir_body.Body;
use crate.ir_text.{id,number};
use crate.ir_format.{fmt1,fmt2};
use crate.seal_buffers.Transfer;

fn field(var b: Body, word: usize): String {
    return b.tmp(fmt1("getelementptr i64, ptr %frame, i64 ~",number(word)));
}

// A zero drop stamp is required on both normal and exceptional exits.
// Only fresh, still-empty descriptors can become loans.
fn attach(var b: Body, slot: usize, word: usize) {
    let ptr = field(b,word);
    let extent = field(b,word+1);
    let data = b.load(String.new("ptr"),ptr);
    let size = b.load(String.new("i64"),extent);
    let local = id("%l",slot);
    let length = b.tmp(fmt1("getelementptr { ptr, i64, i64 }, ptr ~, i32 0, i32 1",local));
    let capacity = b.tmp(fmt1("getelementptr { ptr, i64, i64 }, ptr ~, i32 0, i32 2",local));
    b.store(String.new("ptr"),data,local);
    if word==0 {
        b.store(String.new("i64"),size,length);
        b.store(String.new("i64"),size,capacity);
    } else {
        // Bit 63 distinguishes a fixed output slice from an owned vector.
        let tag = b.tmp(fmt1("or i64 ~, -9223372036854775808",size));
        b.store(String.new("i64"),String.new("0"),length);
        b.store(String.new("i64"),tag,capacity);
    }
    if b.drops[slot]!=0 { b.out.append_string(fmt1("  store i64 0, ptr %stamp~\n",number(slot))); }
}

pub fn redirect(var b: Body, f: Builder, pc: usize, plan: Transfer): bool {
    let op = f.blocks[pc];
    if op.kind!=7 || op.op!=8 { return false; }
    var callback = false;
    if pc==plan.zero {
        let n = b.load(String.new("i64"),id("%l",op.args[1].slot));
        let p = field(b,1);
        let len = b.load(String.new("i64"),p);
        let ok = b.tmp(fmt2("icmp eq i64 ~, ~",n,len));
        b.guard(ok,false,"frame_ok",op.other);
        attach(b,plan.input,0);
    } else if pc==plan.fill { callback = true; }
    else if pc!=plan.reserve {
        var i: usize = 0;
        while i<plan.commits.len() && plan.commits[i]!=pc && plan.starts_at[i]!=pc { i += 1; }
        if i==plan.commits.len() { return false; }
        if pc==plan.starts_at[i] {
            attach(b,plan.owners[i],2+i*2);
        } else {
            let at = b.tmp(fmt1("getelementptr { ptr, i64, i64 }, ptr %l~, i32 0, i32 1",number(plan.owners[i])));
            let length = b.load(String.new("i64"),at);
            let dest = field(b,6+i);
            b.store(String.new("i64"),length,dest);
            callback = true;
        }
    }
    if callback { b.out.append_string(fmt1("  store i32 0, ptr %l~\n",number(op.target.slot))); }
    else { b.out.append_string(fmt1("  store i8 0, ptr %l~\n",number(op.target.slot))); }
    b.jump(op.next);
    return true;
}
