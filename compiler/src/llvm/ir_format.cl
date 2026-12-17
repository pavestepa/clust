// Small, fixed-arity formatters for ASCII LLVM instruction templates.
// A tilde separates adjacent text fragments. Values are never reparsed.
use core.string.String;
use crate.diagnostic.append_scalar;

fn part(var out: String, pattern: str, offset: usize): usize {
    var i = offset;
    while i<str_byte_len(pattern) {
        let c = str_byte_at(pattern,i);
        i += 1;
        if c==126 { break; }
        append_scalar(out,c as u32);
    }
    return i;
}

pub fn fmt1(pattern: str, a: String): String {
    var out = String.new("");
    var i = part(out,pattern,0);
    out.append_string(a);
    part(out,pattern,i);
    return out;
}

pub fn fmt2(pattern: str, a: String, b: String): String {
    var out = String.new("");
    var i = part(out,pattern,0);
    out.append_string(a);
    i = part(out,pattern,i);
    out.append_string(b);
    part(out,pattern,i);
    return out;
}

pub fn fmt3(pattern: str, a: String, b: String, c: String): String {
    var out = String.new("");
    var i = part(out,pattern,0);
    out.append_string(a);
    i = part(out,pattern,i);
    out.append_string(b);
    i = part(out,pattern,i);
    out.append_string(c);
    part(out,pattern,i);
    return out;
}

pub fn fmt4(pattern: str, a: String, b: String, c: String, d: String): String {
    var out = String.new("");
    var i = part(out,pattern,0);
    out.append_string(a);
    i = part(out,pattern,i);
    out.append_string(b);
    i = part(out,pattern,i);
    out.append_string(c);
    i = part(out,pattern,i);
    out.append_string(d);
    part(out,pattern,i);
    return out;
}

pub fn fmt5(pattern: str, a: String, b: String, c: String, d: String, e: String): String {
    var out = String.new("");
    var i = part(out,pattern,0);
    out.append_string(a);
    i = part(out,pattern,i);
    out.append_string(b);
    i = part(out,pattern,i);
    out.append_string(c);
    i = part(out,pattern,i);
    out.append_string(d);
    i = part(out,pattern,i);
    out.append_string(e);
    part(out,pattern,i);
    return out;
}

pub fn fmt6(pattern: str, a: String, b: String, c: String, d: String, e: String, f: String): String {
    var out = String.new("");
    var i = part(out,pattern,0);
    out.append_string(a);
    i = part(out,pattern,i);
    out.append_string(b);
    i = part(out,pattern,i);
    out.append_string(c);
    i = part(out,pattern,i);
    out.append_string(d);
    i = part(out,pattern,i);
    out.append_string(e);
    i = part(out,pattern,i);
    out.append_string(f);
    part(out,pattern,i);
    return out;
}
