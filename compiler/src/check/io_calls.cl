// Trusted library requests are lowered to typed HIR. No file or socket
// operation is executed by the checker.
use core.string.String;
use crate.hir.{Node,integer,fail};
use crate.source.Span;
use crate.diagnostic.Diagnostic;
use crate.expressions.copy_name;

pub fn operation(key: String): String {
    if key.equals(String.new("$intrinsic.tcp_accept")) { return String.new("tcp_accept"); }
    if key.equals(String.new("$intrinsic.tcp_connect")) { return String.new("tcp_connect"); }
    if key.equals(String.new("$intrinsic.tcp_listen")) { return String.new("tcp_listen"); }
    if key.equals(String.new("$intrinsic.file_read_block")) { return String.new("file_read_block"); }
    if key.equals(String.new("$intrinsic.file_write_block")) { return String.new("file_write_block"); }
    if key.equals(String.new("$intrinsic.socket_read_block")) { return String.new("socket_read_block"); }
    if key.equals(String.new("$intrinsic.socket_write_block")) { return String.new("socket_write_block"); }
    return String.new("");
}

pub fn pointer(key: String): bool { return key.len()>=6 && key.at(0)==42; }

pub fn scalar(key: String): bool {
    return integer(key)<12 || key.equals(String.new("bool")) || key.equals(String.new("char")) ||
        key.equals(String.new("f32")) || key.equals(String.new("f64"));
}

fn word(key: String): bool {
    return key.equals(String.new("isize")) || key.equals(String.new("usize"));
}

pub fn element(key: String): String {
    var name = String.new("");
    var i: usize = if key.at(1)==116 {5} else {6};
    while i<key.len() {
        crate.diagnostic.append_scalar(name,key.at(i) as u32);
        i += 1;
    }
    return name;
}

pub fn writable(key: String): bool { return pointer(key) && key.at(1)==116; }

// Limit pointer conversions to the scalar forms supported by the port.
// In particular a cast never grants write access to a readonly address.
pub fn cast(value: Node, target: String, span: Span, depth: usize, var errors: Array<Diagnostic>): Node {
    let source = pointer(value.ty);
    let dest = pointer(target);
    if (!source && !word(value.ty)) || (!dest && !word(target)) {
        return fail(span,"E0312","invalid cast",errors);
    }
    if depth==0 { return fail(span,"E0500","raw operation requires an explicit unsafe block (unsafe* { ... })",errors); }
    var result = Node.new(13,span);
    result.ty = copy_name(target);
    if source && dest {
        if (writable(target) && !writable(value.ty)) || !scalar(element(value.ty)) || !scalar(element(target)) {
            return fail(span,"E0503","pointer casts require scalar pointees and cannot upgrade readonly access",errors);
        }
        result.kind = 22;
    } else {
        let ty = if source {element(value.ty)} else {element(target)};
        if !scalar(ty) { return fail(span,"E0503","address casts require a scalar pointee",errors); }
        result.name = if !source {String.new("raw_recover")} else if value.ty.at(1)==116 {String.new("raw_expose_mut")} else {String.new("raw_expose")};
    }
    result.children.push(value);
    return result;
}
