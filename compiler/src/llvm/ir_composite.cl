use crate.ir_format.{fmt1,fmt2,fmt3,fmt4,fmt5,fmt6};
// Destruction is shared by all owners with the same physical layout.
// A class mask only describes its live fields. It is independent of the
// initialization clock used to order separate local owners.
use core.string.String;
use crate.ir_text.{id,number,starts};
use crate.ir_module.Module;
use crate.ir_glue.{begin,finish,call};
use crate.ir_types.{physical,vector};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.expressions.copy_name;

pub class Parts {
    pub key: String;
    pub layout: usize;
    pub target: usize;
    pub mask: bool;
    new(key: String, layout: usize, target: usize, mask: bool) {
        self.key = key;
        self.layout = layout;
        self.target = target;
        self.mask = mask;
    }
}

fn lookup(m: Module, key: String, layout: usize): usize {
    var i: usize = 0;
    while i<m.parts.len() {
        if m.parts[i].layout==layout && m.parts[i].key.equals(key) { break; }
        i += 1;
    }
    return i;
}

pub fn masked(m: Module, key: String, layout: usize): bool {
    let index = lookup(m,key,layout);
    return index<m.parts.len() && m.parts[index].mask;
}

fn variants(var out: String, ty: String, drops: Array<usize>, first: usize) {
    out.append_string(fmt1("  %tag_slot0 = getelementptr ~, ptr %v, i32 0, i32 0\n",ty));
    out.append("  %tag0 = load i32, ptr %tag_slot0\n  switch i32 %tag0, label %after0 [\n");
    var i: usize = 0;
    while i<drops.len() {
        if drops[i]!=0 { out.append_string(fmt2("    i32 ~, label %variant0_~\n",number(i),number(i))); }
        i += 1;
    }
    out.append("  ]\n");
    i = 0;
    while i<drops.len() {
        if drops[i]!=0 {
            out.append_string(fmt4("variant0_~:\n  %payload0_~ = getelementptr ~, ptr %v, i32 0, i32 ~\n",number(i),number(i),ty,number(i+1)));
            call(out,drops[i]-1,id("%payload0_",i),1,first);
            out.append("  br label %after0\n");
        }
        i += 1;
    }
    out.append("after0:\n");
}

pub fn fields(var out: String, ty: String, drops: Array<usize>, own: usize, first: usize, mask: bool, offset: usize, small: bool) {
    var serial: usize = 0;
    if own!=0 {
        if own<=first { serial += 1; }
        call(out,own-1,String.new("%v"),serial,first);
    }
    var i: usize = 0;
    var k: usize = 0;
    while i<drops.len() {
        if drops[i]!=0 {
            if mask {
                let one: usize = 1;
                out.append_string(fmt3("  %mask_slot~ = getelementptr ~, ptr %v, i32 0, i32 ~\n",number(k),ty,number(drops.len()+offset)));
                if small {
                    out.append_string(fmt4("  %byte~ = load i8, ptr %mask_slot~\n  %mask~ = zext i8 %byte~ to i64\n",number(k),number(k),number(k),number(k)));
                } else {
                    out.append_string(fmt2("  %mask~ = load i64, ptr %mask_slot~\n",number(k),number(k)));
                }
                out.append_string(fmt3("  %bit~ = and i64 %mask~, ~\n",number(k),number(k),number(one << i)));
                out.append_string(fmt6("  %live~ = icmp ne i64 %bit~, 0\n  br i1 %live~, label %live_field~, label %after~\nlive_field~:\n",number(k),number(k),number(k),number(k),number(k),number(k)));
            }
            out.append_string(fmt3("  %field~ = getelementptr ~, ptr %v, i32 0, i32 ~\n",number(k),ty,number(i+offset)));
            if drops[i]<=first { serial += 1; }
            call(out,drops[i]-1,id("%field",k),serial,first);
            if mask { out.append_string(fmt2("  br label %after~\nafter~:\n",number(k),number(k))); }
            k += 1;
        }
        i += 1;
    }
}

fn array_drop(var out: String, ty: String, count: usize, target: usize, first: usize) {
    out.append("  br label %before0\nbefore0:\n  br label %loop0\nloop0:\n  %index0 = phi i64 [ 0, %before0 ], [ %step0, %continue0 ]\n");
    out.append_string(fmt1("  %element0 = getelementptr ~, ptr %v, i64 0, i64 %index0\n",ty));
    call(out,target,String.new("%element0"),1,first);
    out.append_string(fmt1("  br label %continue0\ncontinue0:\n  %step0 = add i64 %index0, 1\n  %more0 = icmp ult i64 %step0, ~\n",number(count)));
    out.append("  br i1 %more0, label %loop0, label %after0\nafter0:\n");
}

pub fn resolve(var m: Module, key: String, layout: usize, types: Registry, items: Array<ModuleDecl>): usize {
    if starts(key,"Task<") || crate.shared_calls.handle(key) { return crate.ir_frames.runtime_drop(m,key); }
    // A destructor referenced only by a nested payload has no ordinary
    // call site. Queue it at first discovery, including Vec and String.
    let own = m.layout_drop(key,layout);
    if own!=0 && own<=m.may_fault.len() && !crate.provenance.contains(m.discovered,own) {
        m.discovered.push(own);
        m.required.push(own-1);
    }
    let weak_id = m.tracked(key,layout);
    if weak_id!=0 { return m.may_fault.len()+weak_id; }
    if vector(key) || key.equals(String.new("$core_string")) || starts(key,"view<") { return own; }
    let owner = types.find(key);
    let shape = types.shape(key);
    if owner==types.instances.len() && shape==types.products.len() { return own; }
    let known = lookup(m,key,layout);
    if known<m.parts.len() { return m.parts[known].target; }
    m.parts.push(Parts.new(copy_name(key),layout,own,false));
    var drops: Array<usize> = [];
    var i: usize = 0;
    var any = false;
    var mask = false;
    var sum = false;
    var count: usize = 0;
    if owner<types.instances.len() {
        let inst = types.instances[owner];
        mask = inst.handle;
        sum = items[inst.declaration].node_tag==10;
        while i<inst.fields.len() {
            let field = types.field_type(owner,layout,i);
            let d = resolve(m,field,types.inner(layout,i),types,items);
            if d!=0 { any = true; }
            drops.push(d);
            i += 1;
        }
    } else {
        let product = types.products[shape];
        if product.array {
            count = product.length;
            if count==0 { return own; }
        }
        while i<product.fields.len() {
            let d = resolve(m,product.fields[i].name,0,types,items);
            if d!=0 { any = true; }
            drops.push(d);
            i += 1;
        }
    }
    if !any { return own; }
    if mask && drops.len()>64 { m.fail("a class with more than 64 fields needs a wider liveness mask"); return 0; }
    let ty = physical(key,layout,types,items,m);
    let first = m.may_fault.len()+m.observers.keys.len();
    let index = m.may_fault.len()+m.helpers;
    m.helpers += 1;
    var out = begin(index,false);
    if sum { variants(out,ty,drops,first); }
    else if count!=0 { array_drop(out,ty,count,drops[0]-1,first); }
    else { fields(out,ty,drops,own,first,mask,0,crate.puro_models.narrow(m,types,owner,layout)); }
    finish(out);
    m.glue.append_string(out);
    m.parts[known].target = index+1;
    m.parts[known].mask = mask;
    return index+1;
}
