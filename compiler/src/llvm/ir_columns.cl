use crate.ir_format.{fmt1,fmt2,fmt3,fmt4,fmt5,fmt6};
// Packed rows have byte alignment. Keep the ordinary entry point for
// all callers whose vector descriptor still names the logical layout.
use core.string.String;
use crate.puro_columns.{Column,bit,Reader};
use crate.ir_body.Body;
use crate.ir_module.Module;
use crate.ir_text.{id,number};
use crate.flow.Builder;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;

pub fn compact(c: Column): String {
    var out = String.new("");
    let single = (c.mask & (c.mask-1))==0;
    if !single { out.append("<{ "); }
    var i: usize = 0;
    var comma = false;
    while i<c.leaves.len() {
        if (c.mask & bit(i))!=0 {
            if comma { out.append(", "); }
            out.append_string(id("i",8*c.leaves[i].width));
            comma = true;
        }
        i += 1;
    }
    if !single { out.append(" }>"); }
    return out;
}

pub fn pack(c: Column, var out: String, ty: String, packed: String, input: String): String {
    var value = String.new("poison");
    var i: usize = 0;
    var rank: usize = 0;
    while i<c.leaves.len() {
        if (c.mask & bit(i))!=0 {
            let leaf = c.leaves[i];
            let field = id("%field",rank);
            out.append_string(fmt4("  ~ = extractvalue ~ ~, ~\n",field,ty,input,leaf.indices()));
            if (c.mask & (c.mask-1))==0 { return field; }
            let name = id("%pack",rank);
            let scalar = id("i",8*leaf.width);
            out.append_string(fmt6("  ~ = insertvalue ~ ~, ~ ~, ~\n",name,packed,value,scalar,field,number(rank)));
            value = name;
            rank += 1;
        }
        i += 1;
    }
    return value;
}

pub fn lookup(m: Module, index: usize, pc: usize, readers: bool): usize {
    var i: usize = 0;
    while i<m.packed.len() {
        let c = m.columns[m.packed[i]];
        if c.owner==index {
            var j: usize = 0;
            if readers {
                while j<c.readers.len() {
                    if c.readers[j].pc==pc { return m.packed[i]; }
                    j += 1;
                }
            } else {
                while j<c.calls.len() {
                    if c.calls[j].pc==pc { return m.packed[i]; }
                    j += 1;
                }
            }
        }
        i += 1;
    }
    return m.columns.len();
}

pub fn reader(c: Column, pc: usize): usize {
    var j: usize = 0;
    while j<c.readers.len() && c.readers[j].pc!=pc { j += 1; }
    return j;
}

pub fn suffix(owner: usize, pc: usize): String { return fmt2(".packed~.~",number(owner),number(pc)); }

fn base_slot(c: Column, slot: usize): bool {
    var i: usize = 0;
    while i<c.writes.len() {
        if c.writes[i].slot==slot { return true; }
        i += 1;
    }
    i = 0;
    while i<c.readers.len() {
        if c.readers[i].slot==slot { return true; }
        i += 1;
    }
    return false;
}

pub fn slots(var b: Body, var m: Module, f: Builder, types: Registry, items: Array<ModuleDecl>) {
    var i: usize = 0;
    while i<m.packed.len() {
        let index = m.packed[i]+0;
        i += 1;
        if m.columns[index].owner!=b.index { continue; }
        var j: usize = 0;
        while j<m.columns[index].snapshots.len() {
            let slot = m.columns[index].snapshots[j].slot+0;
            let ty = crate.ir_types.physical(f.locals[slot].ty,f.locals[slot].layout,types,items,m);
            b.out.append_string(fmt2("  %puro.row~ = alloca ~\n",number(slot),ty));
            if base_slot(m.columns[index],slot) { b.out.append_string(fmt1("  %puro.base~ = alloca ptr\n",number(slot))); }
            j += 1;
        }
        j = 0;
        while j<m.columns[index].readers.len() {
            m.variants.push(crate.puro_columns.Access.new(index,j,0));
            j += 1;
        }
    }
}

pub fn restore(var b: Body, c: Column, slot: usize, base: String, ty: String): String {
    var j: usize = 0;
    while j<c.snapshots.len() && c.snapshots[j].slot!=slot { j += 1; }
    if j==c.snapshots.len() { return crate.expressions.copy_name(base); }
    if base_slot(c,slot) { b.out.append_string(fmt2("  store ptr ~, ptr %puro.base~\n",base,number(slot))); }
    let mask = c.snapshots[j].mask;
    var value = String.new("zeroinitializer");
    var i: usize = 0;
    while i<c.leaves.len() {
        if (mask & bit(i))!=0 {
            let ptr = b.tmp(fmt2("getelementptr i8, ptr ~, i64 ~",base,number(c.offset(i))));
            let leaf = c.leaves[i];
            let scalar = id("i",8*leaf.width);
            let field = b.tmp(fmt2("load ~, ptr ~, align 1",scalar,ptr));
            value = b.tmp(fmt5("insertvalue ~ ~, ~ ~, ~",ty,value,scalar,field,leaf.indices()));
        }
        i += 1;
    }
    b.out.append_string(fmt3("  store ~ ~, ptr %puro.row~\n",ty,value,number(slot)));
    return id("%puro.row",slot);
}

pub fn load(var b: Body, m: Module, f: Builder, pc: usize, ty: String): String {
    if m.variant!=0 {
        let c = m.columns[m.variant-1];
        let r = c.readers[m.reader];
        var j: usize = 0;
        while j<r.loads.len() {
            if r.loads[j].pc==pc {
                let param = f.parameters[r.arg];
                let offset = c.offset(r.loads[j].field);
                let ptr = b.tmp(fmt2("getelementptr i8, ptr %a~, i64 ~",number(param),number(offset)));
                return b.tmp(fmt2("load ~, ptr ~, align 1",ty,ptr));
            }
            j += 1;
        }
    }
    var i: usize = 0;
    while i<m.packed.len() {
        let c = m.columns[m.packed[i]];
        i += 1;
        if c.owner!=b.index { continue; }
        var k: usize = 0;
        while k<c.loads.len() {
            let a = c.loads[k];
            if a.pc==pc {
                let base = b.tmp(fmt1("load ptr, ptr %l~",number(a.slot)));
                let ptr = b.tmp(fmt2("getelementptr i8, ptr ~, i64 ~",base,number(c.offset(a.field))));
                return b.tmp(fmt2("load ~, ptr ~, align 1",ty,ptr));
            }
            k += 1;
        }
    }
    return String.new("");
}

// Preserve writes even if the updating helper reports a fault. Scatter
// directly after the call, before branching to its unwind destination.
pub fn scatter(var b: Body, var m: Module, f: Builder, pc: usize, types: Registry, items: Array<ModuleDecl>) {
    var i: usize = 0;
    while i<m.packed.len() {
        let index = m.packed[i]+0;
        i += 1;
        if m.columns[index].owner!=b.index { continue; }
        var j: usize = 0;
        while j<m.columns[index].writes.len() && m.columns[index].writes[j].pc!=pc { j += 1; }
        if j==m.columns[index].writes.len() { continue; }
        let slot = m.columns[index].writes[j].slot+0;
        let local = f.locals[slot];
        let ty = crate.ir_types.physical(local.ty,local.layout,types,items,m);
        let c = m.columns[index];
        let mask = c.writes[j].field as u64;
        let row = b.tmp(fmt2("load ~, ptr %puro.row~",ty,number(slot)));
        let base = b.tmp(fmt1("load ptr, ptr %puro.base~",number(slot)));
        var k: usize = 0;
        while k<c.leaves.len() {
            if (mask & bit(k))!=0 {
                let ptr = b.tmp(fmt2("getelementptr i8, ptr ~, i64 ~",base,number(c.offset(k))));
                let leaf = c.leaves[k];
                let scalar = id("i",8*leaf.width);
                let value = b.tmp(fmt3("extractvalue ~ ~, ~",ty,row,leaf.indices()));
                b.out.append_string(fmt3("  store ~ ~, ptr ~, align 1\n",scalar,value,ptr));
            }
            k += 1;
        }
        return;
    }
}
