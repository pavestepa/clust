// Tuple slots can carry a readonly descriptor instead of an owner. A
// descriptor has a distinct physical type even when the source type agrees.
use core.string.String;
use crate.hir.Node;
use crate.nominals.Registry;
use crate.value_types.ValueType;
use crate.expressions.copy_name;

// Return access follows a projected call even though no local owns it.
pub fn returned(value: Node): u8 {
    if value.kind==15 || value.kind==38 { return value.flags; }
    if value.kind==25 || value.kind==26 || value.kind==32 { return returned(value.children[0]); }
    return 0;
}

pub fn borrowed(value: Node): bool {
    if value.kind==12 || value.kind==31 { return true; }
    if value.kind==25 || value.kind==26 || value.kind==32 { return borrowed(value.children[0]); }
    return value.kind==13 && (value.name.equals(String.new("storage_view")) || value.name.equals(String.new("storage_view_mut")));
}

pub fn store(value: Node, var types: Registry): Node {
    let key = copy_name(value.ty);
    var result = Node.new(30,value.span);
    result.ty = String.new("view<");
    result.ty.append_string(key);
    result.ty.append(">");
    if types.referent(result.ty)==types.descriptors.len() {
        types.descriptors.push(key);
        types.markers.push(ValueType.new(copy_name(result.ty),8,8,true,false,true));
    }
    result.children.push(value);
    return result;
}

pub fn load(value: Node, types: Registry): Node {
    let id = types.referent(value.ty);
    if id==types.descriptors.len() { return value; }
    var result = Node.new(31,value.span);
    result.ty = copy_name(types.descriptors[id]);
    result.children.push(value);
    return result;
}

pub fn compatible(a: String, b: String, types: Registry): bool {
    if a.equals(b) { return true; }
    let x = types.referent(a);
    if x<types.descriptors.len() { return compatible(types.descriptors[x],b,types); }
    let y = types.referent(b);
    if y<types.descriptors.len() { return compatible(a,types.descriptors[y],types); }
    let i = types.shape(a);
    let j = types.shape(b);
    if i==types.products.len() || j==types.products.len() { return false; }
    if types.products[i].array!=types.products[j].array || types.products[i].length!=types.products[j].length { return false; }
    var k: usize = 0;
    while k<types.products[i].fields.len() {
        if !compatible(types.products[i].fields[k].name,types.products[j].fields[k].name,types) { return false; }
        k += 1;
    }
    return true;
}
