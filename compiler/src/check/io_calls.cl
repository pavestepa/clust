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

pub fn callback(key: String): bool {
    return key.len()>7 && key.at(0)==102 && key.at(1)==110 && key.at(2)==67 && key.at(7)==58;
}

pub fn callback_value(key: String): bool {
    return pointer(key) || key.equals(String.new("i32")) || key.equals(String.new("u32")) ||
           key.equals(String.new("i64")) || key.equals(String.new("u64")) || word(key);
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

// The unit pointee denotes an opaque address. Never load or offset it.
fn pointee(key: String, types: crate.nominals.Registry, items: Array<crate.modules.ModuleDecl>): bool {
    return key.equals(String.new("()")) || types.memory_type(key,items);
}

// A writable slot can be both read and replaced. Changing the permissions
// of a pointer held in that slot would allow a read-only address to be
// installed where a later load expects a writable one.
fn permissions(source: String, target: String): bool {
    if writable(target) && !writable(source) { return false; }
    let inner_source = element(source);
    let inner_target = element(target);
    if !pointer(inner_source) || !pointer(inner_target) { return true; }
    if writable(target) { return inner_source.equals(inner_target); }
    return permissions(inner_source,inner_target);
}

pub fn cast(value: Node, target: String, span: Span, depth: usize, types: crate.nominals.Registry,
            items: Array<crate.modules.ModuleDecl>, var errors: Array<Diagnostic>): Node {
    let source = pointer(value.ty);
    let dest = pointer(target);
    if (!source && !word(value.ty)) || (!dest && !word(target)) {
        return fail(span,"E0312","invalid cast",errors);
    }
    if depth==0 { return fail(span,"E0500","raw operation requires an explicit unsafe block (unsafe* { ... })",errors); }
    var result = Node.new(13,span);
    result.ty = copy_name(target);
    if source && dest {
        if !permissions(value.ty,target) || !pointee(element(value.ty),types,items) || !pointee(element(target),types,items) {
            return fail(span,"E0503","pointer casts require plain or opaque pointees and cannot upgrade readonly access",errors);
        }
        result.kind = 22;
    } else {
        let ty = if source {element(value.ty)} else {element(target)};
        if !pointee(ty,types,items) { return fail(span,"E0503","address casts require a plain or opaque pointee",errors); }
        result.name = if !source {String.new("raw_recover")} else if value.ty.at(1)==116 {String.new("raw_expose_mut")} else {String.new("raw_expose")};
    }
    result.children.push(value);
    return result;
}

// Layout queries share the checker's target layout, including tail padding.
pub fn layout_query(expr: crate.types.SyntaxNode, name: String, ty: crate.value_types.ValueType,
                    types: crate.nominals.Registry, items: Array<crate.modules.ModuleDecl>, var errors: Array<Diagnostic>): Node {
    if !types.memory_type(ty.name,items) {
        return fail(expr.span,"E0505","layout query requires a plain memory type",errors);
    }
    var value = Node.new(10,expr.span);
    value.ty = String.new("usize");
    if !name.equals(String.new("offset_of")) {
        if expr.children.len()!=1 { return fail(expr.span,"E0313","layout query takes no values",errors); }
        value.bits = if name.equals(String.new("size_of")) {ty.size as u128} else {ty.align as u128};
        return value;
    }
    if !types.c_record(ty.name,items) || expr.children.len()!=2 || expr.children[0].kind!=11 {
        return fail(expr.span,"E0505","offset_of requires a repr(C) struct and a field name",errors);
    }
    let instance = types.instances[types.find(ty.name)];
    let fields = items[instance.declaration].nodes;
    var layouts: Array<crate.layout.Layout> = [];
    var i: usize = 0;
    while i<instance.fields.len() {
        let field = instance.fields[i];
        layouts.push(crate.layout.Layout.new(field.size,field.align));
        if fields[i].names[0].equals(expr.children[0].names[0]) {
            if (fields[i].flags & 1)!=0 { return fail(expr.span,"E0352","private field offset is inaccessible",errors); }
            let shape = crate.layout.compound(layouts,false);
            value.bits = shape.offsets[i] as u128;
            return value;
        }
        i += 1;
    }
    return fail(expr.span,"E0351","unknown repr(C) field",errors);
}
