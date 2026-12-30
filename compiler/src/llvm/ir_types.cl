// Physical LLVM types follow the layouts selected by contract inference.
use core.string.String;
use crate.ir_format.fmt2;
use crate.ir_text.{id,number,starts};
use crate.ir_names.symbol;
use crate.nominals.Registry;
use crate.hir.Node;
use crate.modules.ModuleDecl;
use crate.ir_module.Module;

pub fn width(key: String): usize {
    let kind = crate.hir.integer(key);
    if kind<12 { return crate.integer.width(kind) as usize; }
    if key.equals(String.new("char")) { return 32; }
    if key.equals(String.new("bool")) { return 1; }
    return 0;
}

pub fn vector(key: String): bool { return starts(key,"$core_vec<"); }

pub fn plain(key: String, types: Registry): usize {
    let size = width(key);
    if size>0 { return (size+7)/8; }
    if key.equals(String.new("()")) { return 1; }
    if key.equals(String.new("f32")) { return 4; }
    if key.equals(String.new("f64")) { return 8; }
    let index = types.shape(key);
    if index>=types.products.len() { return 0; }
    let product = types.products[index];
    if product.fields.len()==0 { return 0; }
    let first = product.fields[0].name;
    var i: usize = 1;
    while i<product.fields.len() {
        if !product.fields[i].name.equals(first) { return 0; }
        i += 1;
    }
    let count = if product.array {product.length} else {product.fields.len()};
    return count*plain(first,types);
}

pub fn reference(local: Node, types: Registry): usize {
    if (local.flags & 3)!=0 { return 0; }
    let size = plain(local.ty,types);
    if size>16 { return size; }
    return 0;
}

pub fn physical(key: String, layout: usize, types: Registry, items: Array<ModuleDecl>, var m: Module): String {
    if key.equals(String.new("(usize,usize)")) { return String.new("{ i64, i64 }"); }
    let bits = width(key);
    if bits!=0 { return id("i",bits); }
    if key.equals(String.new("()")) { return String.new("i8"); }
    if key.equals(String.new("f32")) { return String.new("float"); }
    if key.equals(String.new("f64")) { return String.new("double"); }
    if key.equals(String.new("str")) || key.equals(String.new("$core_string")) { return String.new("{ ptr, i64 }"); }
    if vector(key) { return String.new("{ ptr, i64, i64 }"); }
    if crate.io_calls.pointer(key) || starts(key,"fn") || starts(key,"view<") || starts(key,"Task<") { return String.new("ptr"); }
    if crate.shared_calls.handle(key) { return String.new("{ i64 }"); }
    let shape = types.shape(key);
    var out = String.new("{ ");
    var i: usize = 0;
    if shape<types.products.len() {
        let product = types.products[shape];
        if product.array {
            let element = physical(product.fields[0].name,0,types,items,m);
            return fmt2("[~ x ~]",number(product.length),element);
        }
        while i<product.fields.len() {
            if i>0 { out.append(", "); }
            let field = physical(product.fields[i].name,0,types,items,m);
            out.append_string(field);
            i += 1;
        }
    } else {
        let owner = types.find(key);
        if owner>=types.instances.len() {
            m.fail("unsupported native aggregate element");
            return String.new("i8");
        }
        let instance = types.instances[owner];
        let kind = items[instance.declaration].node_tag;
        if kind==14 || kind==15 {
            return symbol(owner,layout,types,items);
        }
        if kind==10 { out.append("i32"); }
        while i<instance.fields.len() {
            if i>0 || kind==10 { out.append(", "); }
            let field = types.field_type(owner,layout,i);
            let name = physical(field,types.inner(layout,i),types,items,m);
            if kind==10 && field.equals(String.new("()")) { out.append("{  }"); }
            else { out.append_string(name); }
            i += 1;
        }
    }
    out.append(" }");
    return out;
}

pub fn slot(local: Node, types: Registry, items: Array<ModuleDecl>, var m: Module): String {
    if (local.flags & 3)!=0 { return String.new("ptr"); }
    return physical(local.ty,local.layout,types,items,m);
}

// A borrow can expose a class before the first completed owner needs
// drop glue. Finalize the liveness word after discovering all owners.
pub class Record {
    pub owner: usize;
    pub layout: usize;
    pub text: String;
    pub mask: bool;
    new(owner: usize, layout: usize, text: String, mask: bool) {
        self.owner = owner;
        self.layout = layout;
        self.text = text;
        self.mask = mask;
    }
}

pub fn finish(var m: Module, types: Registry) {
    var i: usize = 0;
    while i<m.records.len() {
        let rec = m.records[i];
        var out = crate.expressions.copy_name(rec.text);
        if rec.mask || crate.ir_composite.masked(m,types.instances[rec.owner].ty.name,rec.layout) {
            if crate.puro_models.narrow(m,types,rec.owner,rec.layout) {
                out.append(", i8");
                if m.explain {
                    m.explanation.append_string(fmt2("PURO ~ M5 compact ~-field row mask\n",types.instances[rec.owner].ty.name,number(types.instances[rec.owner].fields.len())));
                }
            } else { out.append(", i64"); }
        }
        out.append(" }");
        m.declare(out);
        i += 1;
    }
}

pub fn declare(key: String, layout: usize, types: Registry, items: Array<ModuleDecl>, var m: Module) {
    if vector(key) || key.equals(String.new("$core_string")) { return; }
    if crate.io_calls.pointer(key) { return; }
    let owner = types.find(key);
    if owner==types.instances.len() {
        let shape = types.shape(key);
        if shape<types.products.len() {
            var j: usize = 0;
            while j<types.products[shape].fields.len() {
                declare(types.products[shape].fields[j].name,0,types,items,m);
                j += 1;
            }
        }
        return;
    }
    let instance = types.instances[owner];
    if m.tracked(key,layout)!=0 {
        crate.ir_weak.declare(m,key,layout,types,items);
        return;
    }
    var position: usize = 0;
    while position<m.records.len() {
        if m.records[position].owner==owner && m.records[position].layout==layout { return; }
        position += 1;
    }
    let kind = items[instance.declaration].node_tag;
    var out = if kind==14 || kind==15 {symbol(owner,layout,types,items)} else {String.new("")};
    out.append(" = type { ");
    var i: usize = 0;
    var empty = true;
    while i<instance.fields.len() {
        let child = types.field_type(owner,layout,i);
        let nested = types.inner(layout,i);
        declare(child,nested,types,items,m);
        if i>0 { out.append(", "); }
        let field = physical(child,nested,types,items,m);
        if !field.equals(String.new("{  }")) { empty = false; }
        out.append_string(field);
        i += 1;
    }
    if kind!=14 && kind!=15 { return; }
    if empty {
        if i>0 { out.append(", "); }
        out.append("i8");
    }
    // A borrowed class may be the first reference to an owning field.
    // Discover its destructor before any later vector-element adapter.
    var mask = false;
    i = 0;
    while i<instance.fields.len() {
        let field = types.field_type(owner,layout,i);
        if crate.ir_composite.resolve(m,field,types.inner(layout,i),types,items)!=0 { mask = true; }
        i += 1;
    }
    if mask && i>64 { m.fail("a class with more than 64 fields needs a wider liveness mask"); return; }
    m.records.push(Record.new(owner,layout,out,mask));
}

// A borrow of a descriptor can still alias the storage behind it.
pub fn shared_writes(m: Module, key: String, layout: usize, types: Registry, depth: usize): bool {
    if depth>16 || m.tracked(key,layout)!=0 || vector(key) || key.equals(String.new("$core_string")) ||
       starts(key,"fn") || starts(key,"view<") || starts(key,"$core_cell") { return true; }
    var i: usize = 0;
    let owner = types.find(key);
    if owner<types.instances.len() {
        while i<types.instances[owner].fields.len() {
            if shared_writes(m,types.field_type(owner,layout,i),types.inner(layout,i),types,depth+1) { return true; }
            i += 1;
        }
    }
    let product = types.shape(key);
    if product<types.products.len() {
        while i<types.products[product].fields.len() {
            if shared_writes(m,types.products[product].fields[i].name,0,types,depth+1) { return true; }
            i += 1;
        }
    }
    return false;
}
