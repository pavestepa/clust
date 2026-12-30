use crate.ir_format.{fmt1,fmt2,fmt3,fmt4,fmt5,fmt6};
// Field replacement clears the live bit before dropping the old field.
// A failed constructor unwinds just the fields it has already published.
use core.string.String;
use crate.ir_text.{id,number};
use crate.ir_module.Module;
use crate.ir_body.{Body,Value};
use crate.hir.{Node,copy_place};
use crate.flow.Builder;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.expressions.copy_name;

pub class Write {
    pub pc: usize;
    pub field: usize;
    pub position: usize;
    pub slot: usize;
    pub layout: String;
    pub target: usize;
    pub init: bool;
    pub owner: usize;
    pub dynamic: bool;
    pub narrow: bool;
    new(pc: usize, field: usize, count: usize, layout: String, target: usize, init: bool) {
        self.pc = pc;
        self.field = field;
        self.position = field;
        self.slot = count;
        self.layout = layout;
        self.target = target;
        self.init = init;
        self.owner = 0;
        self.dynamic = false;
        self.narrow = false;
    }
}

pub fn root(f: Builder, path: Node): Node {
    var place = copy_place(path);
    var depth: usize = 0;
    while depth<16 && (f.locals[place.slot].flags & 3)!=0 && place.children.len()!=0 && place.children[0].kind==1 {
        var found = f.blocks.len();
        var i: usize = 0;
        while i<f.blocks.len() {
            let block = f.blocks[i];
            if block.kind==7 && (block.op==4 || block.op==12) && block.target.slot==place.slot && block.target.children.len()==0 {
                if found<f.blocks.len() { return place; }
                found = i;
            }
            i += 1;
        }
        if found==f.blocks.len() { break; }
        var parent = copy_place(f.blocks[found].args[0]);
        i = 1;
        while i<place.children.len() { parent.children.push(copy_place(place.children[i])); i += 1; }
        place = parent;
        depth += 1;
    }
    return place;
}

pub fn analyze(var b: Body, var m: Module, f: Builder, initializing: bool, types: Registry, items: Array<ModuleDecl>) {
    var step_id: usize = 0;
    while step_id<2*f.blocks.len() {
        let moving = step_id<f.blocks.len();
        let pc = step_id%f.blocks.len();
        step_id += 1;
        let block = f.blocks[pc];
        if block.kind!=7 { continue; }
        if moving && (block.op!=3 || block.args[0].children.len()==0) { continue; }
        if !moving && block.target.children.len()==0 { continue; }
        let path = if moving {root(f,block.args[0])} else {root(f,block.target)};
        let n = path.children.len();
        if n==0 || path.children[n-1].kind!=2 { continue; }
        let field = path.children[n-1].slot;
        let base = f.locals[path.slot];
        var key = copy_name(base.ty);
        var layout = base.layout+0;
        var i: usize = 0;
        while i+1<n {
            let step = path.children[i];
            if step.kind==1 && i==0 && (base.flags & 3)!=0 { i += 1; continue; }
            let owner = types.find(key);
            let shape = types.shape(key);
            if owner<types.instances.len() && (step.kind==2 || step.kind==3) {
                key = types.field_type(owner,layout,step.slot);
                layout = types.inner(layout,step.slot);
            } else if shape<types.products.len() && step.kind!=1 {
                let j: usize = if step.kind>=4 {0} else {step.slot};
                key = copy_name(types.products[shape].fields[j].name);
                layout = 0;
            } else { break; }
            i += 1;
        }
        let owner = types.find(key);
        if i+1!=n || owner==types.instances.len() || !types.instances[owner].handle { continue; }
        let child = types.field_type(owner,layout,field);
        let drop_id = crate.ir_composite.resolve(m,child,types.inner(layout,field),types,items);
        if drop_id==0 { continue; }
        crate.ir_composite.resolve(m,key,layout,types,items);
        let name = crate.ir_names.symbol(owner,layout,types,items);
        let init = initializing && f.parameters.len()!=0 && path.slot==f.parameters[0] && n==2 && path.children[0].kind==1;
        let count = types.instances[owner].fields.len();
        var write = Write.new(pc,field,count,name,drop_id-1,init);
        write.narrow = crate.puro_models.narrow(m,types,owner,layout);
        if m.tracked(key,layout)!=0 {
            write.layout.append(".payload");
            write.position = field+1;
            write.slot = count+1;
        }
        if moving { b.moves.push(write); continue; }
        if init {
            var j: usize = 0;
            while j<b.constructed.len() && b.writes[b.constructed[j]].field!=field { j += 1; }
            if j==b.constructed.len() { b.constructed.push(b.writes.len()); }
        }
        b.writes.push(write);
        b.resources = true;
    }
}

pub fn allocate(var b: Body) {
    var i: usize = 0;
    while i<b.constructed.len() {
        let field = b.writes[b.constructed[i]].field;
        b.out.append_string(fmt2("  %constructed~ = alloca i64\n  store i64 0, ptr %constructed~\n",number(field),number(field)));
        i += 1;
    }
}

fn mask_slot(var b: Body, ptr: String, ty: String, pos: usize, slot: usize): String {
    let offset = b.tmp(fmt2("ptrtoint ptr getelementptr (~, ptr null, i32 0, i32 ~) to i64",ty,number(pos)));
    let back = b.tmp(fmt1("sub i64 0, ~",offset));
    let parent = b.tmp(fmt2("getelementptr i8, ptr ~, i64 ~",ptr,back));
    return b.tmp(fmt3("getelementptr ~, ptr ~, i32 0, i32 ~",ty,parent,number(slot)));
}

fn panicking(var b: Body, target: usize, ptr: String): String {
    let glue = target>=b.glue_start;
    b.out.append(if glue {"  store i1 true, ptr %drop_fault\n"} else {"  store i1 false, ptr %drop_fault\n"});
    b.out.append_string(fmt2("  call i8 @clust.f~(ptr %drop_fault, ptr ~)\n",number(target),ptr));
    if glue { return String.new("false"); }
    return b.tmp(String.new("load i1, ptr %drop_fault"));
}

pub fn element_slot(var b: Body, pc: usize): String {
    var i: usize = 0;
    while i<b.writes.len() && b.writes[i].pc!=pc { i += 1; }
    if i==b.writes.len() || b.writes[i].layout.len()!=0 { return String.new(""); }
    let pos = b.writes[i].position+0;
    let owner = b.writes[i].owner+0;
    let index = if b.writes[i].dynamic {b.load(String.new("i64"),id("%l",pos))} else {number(pos)};
    return b.tmp(fmt2("getelementptr i8, ptr %moved~, i64 ~",number(owner),index));
}

fn read_mask(var b: Body, ptr: String, small: bool): String {
    if !small { return b.load(String.new("i64"),ptr); }
    let byte = b.load(String.new("i8"),ptr);
    return b.tmp(fmt1("zext i8 ~ to i64",byte));
}

fn write_mask(var b: Body, ptr: String, bits: String, small: bool) {
    if !small { b.store(String.new("i64"),bits,ptr); return; }
    let byte = b.tmp(fmt1("trunc i64 ~ to i8",bits));
    b.store(String.new("i8"),byte,ptr);
}

pub fn replace(var b: Body, pc: usize, dest: Value, value: String, element: String, unwind: usize): bool {
    var i: usize = 0;
    while i<b.writes.len() && b.writes[i].pc!=pc { i += 1; }
    if i==b.writes.len() { return false; }
    let field = b.writes[i].field+0;
    let small = b.writes[i].narrow;
    let pos = b.writes[i].position+0;
    let layout = copy_name(b.writes[i].layout);
    let slot = b.writes[i].slot+0;
    let target = b.writes[i].target+0;
    let ptr = dest.text;
    let one: usize = 1;
    let bit = one << field;
    b.serial += 1;
    let n = b.serial;
    var mask = String.new("");
    if element.len()!=0 {
        let flag = b.load(String.new("i8"),element);
        let live = b.tmp(fmt1("icmp eq i8 ~, 0",flag));
        b.out.append_string(fmt4("  br i1 ~, label %replace_field~, label %assign_field~\nreplace_field~:\n",live,number(n),number(n),number(n)));
        b.store(String.new("i8"),String.new("1"),element);
    } else {
        mask = mask_slot(b,ptr,layout,pos,slot);
        let bits = read_mask(b,mask,small);
        let set = b.tmp(fmt2("and i64 ~, ~",bits,number(bit)));
        let live = b.tmp(fmt1("icmp ne i64 ~, 0",set));
        b.out.append_string(fmt4("  br i1 ~, label %replace_field~, label %assign_field~\nreplace_field~:\n",live,number(n),number(n),number(n)));
        let cleared = b.tmp(fmt2("and i64 ~, ~",bits,number(!bit)));
        write_mask(b,mask,cleared,small);
    }
    b.out.append_string(fmt2("  call i8 @clust.f~(ptr %fault, ptr ~)\n",number(target),ptr));
    let failed = b.tmp(String.new("load i1, ptr %fault"));
    b.out.append_string(fmt4("  br i1 ~, label %discard_field~, label %assign_field~\ndiscard_field~:\n",failed,number(n),number(n),number(n)));
    b.store(dest.ty,value,ptr);
    let second = panicking(b,target,ptr);
    b.out.append_string(fmt5("  br i1 ~, label %double_field~, label %b~\ndouble_field~:\n  call void @abort()\n  unreachable\nassign_field~:\n",second,number(n),number(unwind),number(n),number(n)));
    b.store(dest.ty,value,ptr);
    if element.len()!=0 {
        b.store(String.new("i8"),String.new("0"),element);
        return true;
    }
    let old = read_mask(b,mask,small);
    let marked = b.tmp(fmt2("or i64 ~, ~",old,number(bit)));
    write_mask(b,mask,marked,small);
    if b.writes[i].init {
        let clock = b.tmp(String.new("load i64, ptr %clock"));
        let next = b.tmp(fmt1("add i64 ~, 1",clock));
        b.out.append_string(fmt3("  store i64 ~, ptr %clock\n  store i64 ~, ptr %constructed~\n",next,next,number(field)));
    }
    return true;
}

pub fn unwind(var b: Body, f: Builder) {
    if b.constructed.len()==0 { return; }
    b.serial += 1;
    let n = b.serial;
    b.out.append_string(fmt2("  br label %constructed_select~\nconstructed_select~:\n",number(n),number(n)));
    var latest = String.new("0");
    var selected = String.new("-1");
    var cases = String.new("");
    var i: usize = 0;
    while i<b.constructed.len() {
        let field = b.writes[b.constructed[i]].field+0;
        let stamp = b.tmp(fmt1("load i64, ptr %constructed~",number(field)));
        let newer = b.tmp(fmt2("icmp ugt i64 ~, ~",stamp,latest));
        selected = b.tmp(fmt3("select i1 ~, i64 ~, i64 ~",newer,number(field),selected));
        latest = b.tmp(fmt3("select i1 ~, i64 ~, i64 ~",newer,stamp,latest));
        cases.append_string(fmt3("    i64 ~, label %constructed_drop~_~\n",number(field),number(n),number(field)));
        i += 1;
    }
    b.out.append_string(fmt3("  switch i64 ~, label %constructed_done~ [\n~  ]\n",selected,number(n),cases));
    i = 0;
    while i<b.constructed.len() {
        let k = b.constructed[i]+0;
        let field = b.writes[k].field+0;
        let small = b.writes[k].narrow;
        let pos = b.writes[k].position+0;
        let slot = b.writes[k].slot+0;
        let ty = copy_name(b.writes[k].layout);
        let target = b.writes[k].target+0;
        let one: usize = 1;
        let bit = one << field;
        b.out.append_string(fmt3("constructed_drop~_~:\n  store i64 0, ptr %constructed~\n",number(n),number(field),number(field)));
        let self_slot = f.parameters[0];
        let base = b.load(String.new("ptr"),id("%l",self_slot));
        let parent = if pos==field {copy_name(base)} else {b.load(String.new("ptr"),base)};
        let ptr = b.tmp(fmt3("getelementptr ~, ptr ~, i32 0, i32 ~",ty,parent,number(pos)));
        let mask = mask_slot(b,ptr,ty,pos,slot);
        let bits = read_mask(b,mask,small);
        let set = b.tmp(fmt2("and i64 ~, ~",bits,number(bit)));
        let live = b.tmp(fmt1("icmp ne i64 ~, 0",set));
        b.out.append_string(fmt6("  br i1 ~, label %constructed_live~_~, label %constructed_select~\nconstructed_live~_~:\n",live,number(n),number(field),number(n),number(n),number(field)));
        let cleared = b.tmp(fmt2("and i64 ~, ~",bits,number(!bit)));
        write_mask(b,mask,cleared,small);
        let failed = panicking(b,target,ptr);
        b.out.append_string(fmt3("  br i1 ~, label %constructed_abort~, label %constructed_select~\n",failed,number(n),number(n)));
        i += 1;
    }
    b.out.append_string(fmt2("constructed_abort~:\n  call void @abort()\n  unreachable\nconstructed_done~:\n",number(n),number(n)));
}

// A move from a class clears its field bit in the owner itself. This
// also covers projections reached through a temporary borrow.
pub fn moved(b: Body, pc: usize): bool {
    var i: usize = 0;
    while i<b.moves.len() {
        if b.moves[i].pc==pc { return true; }
        i += 1;
    }
    return false;
}

pub fn forget(var b: Body, var m: Module, f: Builder, pc: usize, types: Registry, items: Array<ModuleDecl>) {
    var i: usize = 0;
    while i<b.moves.len() && b.moves[i].pc!=pc { i += 1; }
    if i==b.moves.len() { return; }
    let field = b.moves[i].field+0;
    let small = b.moves[i].narrow;
    let pos = b.moves[i].position+0;
    let layout = copy_name(b.moves[i].layout);
    let slot = b.moves[i].slot+0;
    let path = crate.ir_values.place(b,m,f,f.blocks[pc].args[0],0,types,items);
    let mask = mask_slot(b,path.text,layout,pos,slot);
    let bits = read_mask(b,mask,small);
    let one: usize = 1;
    let cleared = b.tmp(fmt2("and i64 ~, ~",bits,number(!(one << field))));
    write_mask(b,mask,cleared,small);
}
