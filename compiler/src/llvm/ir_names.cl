// The symbol spelling is part of the baseline IR contract. In particular,
// two instantiations with different embedded borrows must not share a name.
use core.string.String;
use crate.ir_text.{nominal,starts,number};
use crate.expressions.copy_name;
use crate.diagnostic.append_name;
use crate.loader.before;
use crate.modules.ModuleDecl;
use crate.nominals.Registry;

fn arguments(key: String, start: usize): Array<String> {
    var fields: Array<String> = [];
    var buffer: Array<u8> = [];
    var depth: usize = 0;
    var i = start+1;
    while i<key.len() {
        let c = key.at(i);
        if depth==0 && (c==44 || c==62) {
            var name = String.new("");
            append_name(name,buffer);
            fields.push(name);
            buffer.clear();
        } else {
            if c==40 || c==60 || c==123 { depth += 1; }
            if depth>0 && (c==41 || c==62 || c==125) { depth -= 1; }
            buffer.push(c);
        }
        i += 1;
    }
    return fields;
}

fn debug_type(key: String, layout: usize, types: Registry, items: Array<ModuleDecl>): String {
    let descriptor = types.referent(key);
    if descriptor<types.descriptors.len() {
        var name = String.new("StoredView(");
        name.append_string(debug_type(types.descriptors[descriptor],0,types,items));
        name.append(")");
        return name;
    }
    let shape = types.shape(key);
    if shape<types.products.len() && !types.products[shape].array && !key.equals(String.new("()")) {
        var name = String.new("Tuple([");
        var i: usize = 0;
        while i<types.products[shape].fields.len() {
            if i!=0 { name.append(", "); }
            name.append_string(debug_type(types.products[shape].fields[i].name,0,types,items));
            i += 1;
        }
        name.append("])");
        return name;
    }
    let owner = types.find(key);
    if owner==types.instances.len() || !types.instances[owner].handle { return crate.hir.debug_name(key); }
    var name = String.new("Class { name: \"");
    let base = class_name(owner,types,items);
    var i: usize = 0;
    while i<base.len() {
        if base.at(i)==34 || base.at(i)==92 { name.append("\\"); }
        crate.diagnostic.append_scalar(name,base.at(i) as u32);
        i += 1;
    }
    name.append("\", copy: ");
    name.append(if types.instances[owner].ty.copyable {"true"} else {"false"});
    name.append(", storage: ");
    if layout==0 { name.append("None"); }
    else { name.append_string(storage(owner,layout,types,items)); }
    name.append(" }");
    return name;
}

fn class_name(owner: usize, types: Registry, items: Array<ModuleDecl>): String {
    let instance = types.instances[owner];
    let decl = items[instance.declaration];
    let count = crate.signatures.generic_count(decl.nodes);
    if count==0 { return copy_name(instance.ty.name); }
    let args = arguments(instance.ty.name,decl.name.len());
    if args.len()!=count { return copy_name(instance.ty.name); }
    var name = copy_name(decl.name);
    name.append("<{");
    var pass: usize = 0;
    while pass<2 {
        if pass==1 { name.append("};{"); }
        var previous = count;
        while true {
            var best = count;
            var i: usize = 0;
            while i<count {
                let key = decl.nodes[i].names[0];
                if (decl.nodes[i].kind==5)==(pass==1) &&
                   (previous==count || before(decl.nodes[previous].names[0],key)) &&
                   (best==count || before(key,decl.nodes[best].names[0])) { best = i; }
                i += 1;
            }
            if best==count { break; }
            if previous!=count { name.append(", "); }
            name.append("\"");
            name.append_string(decl.nodes[best].names[0]);
            name.append("\": ");
            if pass==0 { name.append_string(debug_type(args[best],0,types,items)); }
            else { name.append_string(args[best]); }
            previous = best;
        }
        pass += 1;
    }
    name.append("}>");
    return name;
}

fn storage(owner: usize, layout: usize, types: Registry, items: Array<ModuleDecl>): String {
    let decl = items[types.instances[owner].declaration];
    var text = String.new("Some([");
    var i: usize = 0;
    var j: usize = 0;
    while i<decl.nodes.len() {
        let field = decl.nodes[i];
        i += 1;
        if field.kind!=54 || (field.flags & 2)!=0 { continue; }
        if j>0 { text.append(", "); }
        text.append("RecordField { name: \"");
        text.append_string(field.names[0]);
        text.append("\", ty: ");
        let key = types.field_type(owner,layout,j);
        text.append_string(debug_type(key,types.inner(layout,j),types,items));
        text.append(", private: ");
        text.append(if (field.flags & 1)!=0 {"true"} else {"false"});
        text.append(", source: SourceId(");
        text.append_string(number(field.span.source_origin().source));
        text.append(") }");
        j += 1;
    }
    text.append("])");
    return text;
}

pub fn symbol(owner: usize, layout: usize, types: Registry, items: Array<ModuleDecl>): String {
    var name = class_name(owner,types,items);
    if layout!=0 {
        name.append("$");
        name.append_string(storage(owner,layout,types,items));
    }
    return nominal(name);
}
