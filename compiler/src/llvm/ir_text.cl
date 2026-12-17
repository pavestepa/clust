// LLVM identifiers and literal bytes use ASCII even for Unicode source paths.
use core.string.String;
use crate.diagnostic.{append_number,append_scalar};

pub fn number(value: usize): String {
    var out = String.new("");
    append_number(out,value);
    return out;
}

pub fn decimal(value: u128): String {
    var divisor: u128 = 1;
    while divisor <= value/10 { divisor *= 10; }
    var out = String.new("");
    while divisor>0 {
        append_number(out,((value/divisor)%10) as usize);
        divisor /= 10;
    }
    return out;
}

pub fn hex(var out: String, value: u64, digits: usize, upper: bool) {
    var i = digits;
    while i>0 {
        i -= 1;
        let digit = ((value >> ((i*4) as u64)) & 15) as u32;
        let base: u32 = if digit<10 {48} else if upper {55} else {87};
        append_scalar(out,base+digit);
    }
}

// LLVM spells binary32 constants using the bits of the widened double.
// Reposition the significand exactly, including subnormals and signed zero.
pub fn float_text(raw: u64, narrow: bool): String {
    var bits = raw;
    if narrow {
        let sign = (raw & 2147483648) << 32;
        var exponent = (raw >> 23) & 255;
        var fraction = raw & 8388607;
        if exponent==255 { exponent = 2047; }
        else if exponent!=0 { exponent += 896; }
        else if fraction!=0 {
            exponent = 897;
            while fraction<8388608 {
                fraction = fraction << 1;
                exponent -= 1;
            }
            fraction -= 8388608;
        }
        bits = sign | (exponent << 52) | (fraction << 29);
    }
    var out = String.new("0x");
    hex(out,bits,16,true);
    return out;
}

pub fn starts(text: String, prefix: str): bool {
    let n = str_byte_len(prefix);
    if text.len()<n { return false; }
    var i: usize = 0;
    while i<n {
        if text.at(i)!=str_byte_at(prefix,i) { return false; }
        i += 1;
    }
    return true;
}

pub fn id(prefix: str, index: usize): String {
    var out = String.new(prefix);
    append_number(out,index);
    return out;
}

pub fn ir_bytes(text: String): String {
    var out = String.new("");
    var i: usize = 0;
    while i<text.len() {
        out.append("\\");
        hex(out,text.at(i) as u64,2,true);
        i += 1;
    }
    return out;
}

pub fn nominal(key: String): String {
    var out = String.new("%class.");
    var i: usize = 0;
    while i<key.len() {
        hex(out,key.at(i) as u64,2,false);
        i += 1;
    }
    return out;
}
