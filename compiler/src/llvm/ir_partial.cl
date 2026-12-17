use crate.ir_format.{fmt1,fmt2,fmt3,fmt4,fmt5,fmt6};
// Static projected moves retain an owner until its remaining components
// have been destroyed. Index each distinct path once in source order.
use core.string.String;
use crate.hir.{Node,copy_place};
use crate.flow.{Builder,Block};
use crate.ir_body.Body;
use crate.ir_module.Module;
use crate.ir_text.{id,number};
use crate.ir_types.physical;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;

fn prefix(path: Node, base: Node): bool {
    if path.slot!=base.slot || path.children.len()<base.children.len() { return false; }
    var i: usize = 0;
    while i<base.children.len() {
        if path.children[i].kind!=base.children[i].kind || path.children[i].slot!=base.children[i].slot { return false; }
        i += 1;
    }
    return true;
}

fn extend(base: Node, kind: u8, slot: usize): Node {
    var path = copy_place(base);
    var step = Node.new(kind,base.span);
    step.slot = slot;
    path.children.push(step);
    return path;
}

class Walk {
    pub out: String;
    pub serial: usize;
    new(index: usize) {
        self.out = crate.ir_glue.begin(index,true);
        self.serial = 0;
    }

    pub fn visit(var self, var m: Module, paths: Array<Node>, base: Node, ptr: String, key: String, layout: usize,
                 types: Registry, items: Array<ModuleDecl>) {
        var i: usize = 0;
        var active: usize = 0;
        var flag = paths.len();
        while i<paths.len() {
            if prefix(paths[i],base) {
                if paths[i].children.len()==base.children.len() { flag = i; }
                active += 1;
            }
            i += 1;
        }
        let present = flag<paths.len();
        if active>0 { self.serial += 1; }
        let n = self.serial;
        if present {
            self.out.append_string(fmt4("  %moved_slot~ = getelementptr i8, ptr %moved, i64 ~\n  %moved_flag~ = load i8, ptr %moved_slot~\n",number(n),number(flag),number(n),number(n)));
            self.out.append_string(fmt6("  %present~ = icmp eq i8 %moved_flag~, 0\n  br i1 %present~, label %present_part~, label %absent_part~\npresent_part~:\n",number(n),number(n),number(n),number(n),number(n),number(n)));
            active -= 1;
        }
        if active==0 {
            let drop_id = crate.ir_composite.resolve(m,key,layout,types,items);
            if drop_id!=0 {
                if drop_id<=m.may_fault.len() { self.serial += 1; }
                crate.ir_glue.call(self.out,drop_id-1,ptr,self.serial,m.may_fault.len());
            }
        } else {
            let ty = physical(key,layout,types,items,m);
            let owner = types.find(key);
            let shape = types.shape(key);
            if owner<types.instances.len() && items[types.instances[owner].declaration].node_tag==10 {
                self.serial += 1;
                let label = self.serial+0;
                let count = types.instances[owner].fields.len();
                self.out.append_string(fmt5("  %tag_slot~ = getelementptr ~, ptr ~, i32 0, i32 0\n  %tag~ = load i32, ptr %tag_slot~\n",number(label),ty,ptr,number(label),number(label)));
                self.out.append_string(fmt2("  switch i32 %tag~, label %variants_done~ [\n",number(label),number(label)));
                i = 0;
                while i<count {
                    self.out.append_string(fmt3("    i32 ~, label %variant~_~\n",number(i),number(label),number(i)));
                    i += 1;
                }
                self.out.append("  ]\n");
                i = 0;
                while i<count {
                    let child = fmt2("%payload~_~",number(label),number(i));
                    self.out.append_string(fmt6("variant~_~:\n  ~ = getelementptr ~, ptr ~, i32 0, i32 ~\n",number(label),number(i),child,ty,ptr,number(i+1)));
                    let part = extend(base,3,i);
                    let field = types.field_type(owner,layout,i);
                    self.visit(m,paths,part,child,field,types.inner(layout,i),types,items);
                    self.out.append_string(fmt1("  br label %variants_done~\n",number(label)));
                    i += 1;
                }
                self.out.append_string(fmt1("variants_done~:\n",number(label)));
            } else if shape<types.products.len() || (owner<types.instances.len() && !types.instances[owner].handle) {
                let product = shape<types.products.len();
                let array = product && types.products[shape].array;
                let count = if !product {types.instances[owner].fields.len()}
                    else if array {types.products[shape].length} else {types.products[shape].fields.len()};
                if array && count>64 { m.fail("moving an element at a computed index needs drop flags"); return; }
                let start = self.serial+1;
                i = 0;
                while i<count {
                    self.serial += 1;
                    let width = String.new(if array {"i64"} else {"i32"});
                    self.out.append_string(fmt6("  %part~ = getelementptr ~, ptr ~, ~ 0, ~ ~\n",number(self.serial),ty,ptr,width,width,number(i)));
                    i += 1;
                }
                i = 0;
                while i<count {
                    let part = extend(base,if array {5} else {2},i);
                    let field = if product {crate.expressions.copy_name(types.products[shape].fields[if array {0} else {i}].name)}
                                else {types.field_type(owner,layout,i)};
                    self.visit(m,paths,part,id("%part",start+i),field,types.inner(layout,i),types,items);
                    i += 1;
                }
            } else { m.fail("unsupported partial cleanup path"); }
        }
        if present { self.out.append_string(fmt2("  br label %absent_part~\nabsent_part~:\n",number(n),number(n))); }
    }
}

// A dynamic index can select any slot. Allocate flags in index order
// before indexing the sparse paths of all other owners.
fn computed(path: Node): bool {
    return path.children.len()==1 && path.children[0].kind==4;
}

fn dense(var b: Body, var m: Module, f: Builder, path: Node, types: Registry, items: Array<ModuleDecl>) {
    if !computed(path) || b.drops[path.slot]==0 || b.moved[path.slot]!=0 { return; }
    let shape = types.shape(f.locals[path.slot].ty);
    if shape>=types.products.len() { return; }
    let product = types.products[shape];
    if !product.array || product.length==0 || product.length>64 { return; }
    if crate.ir_composite.resolve(m,product.fields[0].name,0,types,items)==0 { return; }
    var base = Node.new(2,path.span);
    base.slot = path.slot;
    var i: usize = 0;
    while i<product.length {
        b.paths.push(extend(base,5,i));
        i += 1;
    }
    b.moved[path.slot] = product.length;
}

fn record(var b: Body, var m: Module, path: Node, write: bool): usize {
    var i: usize = 0;
    var offset: usize = 0;
    while i<b.paths.len() {
        let other = b.paths[i];
        if other.slot==path.slot {
            if crate.returns.equal(other,path) { return offset; }
            if write && (prefix(other,path) || prefix(path,other)) {
                m.fail("replacing a partially moved element needs nested cleanup");
                return 0;
            }
            offset += 1;
        }
        i += 1;
    }
    b.moved[path.slot] = offset+1;
    b.paths.push(copy_place(path));
    return offset;
}

fn replacement(var b: Body, var m: Module, f: Builder, pc: usize, types: Registry, items: Array<ModuleDecl>) {
    let target = f.blocks[pc].target;
    let path = crate.ir_fields.root(f,target);
    var key = crate.expressions.copy_name(f.locals[path.slot].ty);
    var i: usize = 0;
    var fixed = true;
    while i<path.children.len() {
        let step = path.children[i];
        let shape = types.shape(key);
        if shape>=types.products.len() { return; }
        let product = types.products[shape];
        if product.array && step.kind>=4 {
            if step.kind==4 || product.length>64 || step.slot>=product.length { fixed = false; }
            key = crate.expressions.copy_name(product.fields[0].name);
        } else if step.kind==2 && !product.array {
            key = crate.expressions.copy_name(product.fields[step.slot].name);
        } else { return; }
        i += 1;
    }
    if i==0 { return; }
    let drop_id = crate.ir_composite.resolve(m,key,0,types,items);
    if drop_id==0 { return; }
    var write = crate.ir_fields.Write.new(pc,0,0,String.new(""),drop_id-1,false);
    write.owner = path.slot;
    if computed(target) {
        if b.moved[target.slot]==0 {
            m.fail("computed replacement requires a locally owned array of up to 64 elements");
            return;
        }
        i = 0;
        while i<b.paths.len() {
            if b.paths[i].slot==path.slot && b.paths[i].children.len()!=1 {
                m.fail("replacing a partially moved element needs nested cleanup");
                return;
            }
            i += 1;
        }
        write.dynamic = true;
        write.position = target.children[0].slot;
    } else {
        if !fixed || b.drops[path.slot]==0 { m.fail("replacing a resource element needs a drop flag"); return; }
        write.position = record(b,m,path,true);
    }
    b.writes.push(write);
    b.resources = true;
}

pub fn analyze(var b: Body, var m: Module, f: Builder, types: Registry, items: Array<ModuleDecl>) {
    while b.moved.len()<f.locals.len() { b.moved.push(0); }
    var i: usize = 0;
    while i<f.blocks.len() {
        let block = f.blocks[i];
        if block.kind==7 {
            dense(b,m,f,block.target,types,items);
            if block.op==3 { dense(b,m,f,block.args[0],types,items); }
        }
        i += 1;
    }
    i = 0;
    while i<f.blocks.len() {
        let block = f.blocks[i];
        i += 1;
        if block.kind!=7 || block.op!=3 || block.args[0].children.len()==0 { continue; }
        let path = block.args[0];
        let root = path.slot;
        if crate.ir_fields.moved(b,i-1) || b.drops[block.target.slot]==0 { continue; }
        if b.drops[root]==0 { m.fail("moving a part out of a borrowed value needs its owner's drop flags"); return; }
        if computed(path) && b.moved[root]!=0 { continue; }
        var j: usize = 0;
        while j<path.children.len() {
            if path.children[j].kind==4 || path.children[j].kind==1 {
                m.fail("moving an element at a computed index needs drop flags");
                return;
            }
            j += 1;
        }
        record(b,m,path,false);
    }
    i = 0;
    while i<f.blocks.len() {
        if f.blocks[i].kind==7 && f.blocks[i].target.children.len()!=0 {
            replacement(b,m,f,i,types,items);
        }
        i += 1;
    }
    i = 0;
    while i<f.locals.len() {
        if b.moved[i]!=0 {
            let index = m.may_fault.len()+m.helpers;
            m.helpers += 1;
            var walk = Walk.new(index);
            var paths: Array<Node> = [];
            var j: usize = 0;
            while j<b.paths.len() {
                if b.paths[j].slot==i { paths.push(copy_place(b.paths[j])); }
                j += 1;
            }
            let local = f.locals[i];
            var base = Node.new(2,local.span);
            base.slot = i;
            walk.visit(m,paths,base,String.new("%v"),local.ty,local.layout,types,items);
            crate.ir_glue.finish(walk.out);
            m.glue.append_string(walk.out);
            b.drops[i] = index+1;
        }
        i += 1;
    }
}

pub fn allocate(var b: Body) {
    var i: usize = 0;
    while i<b.moved.len() {
        let count = b.moved[i]+0;
        if count!=0 {
            b.out.append_string(fmt2("  %moved~ = alloca ~ x i8]\n",number(i),id("[",count)));
            reset(b,i);
        }
        i += 1;
    }
}

pub fn reset(var b: Body, i: usize) {
    let count = b.moved[i]+0;
    if count!=0 { b.out.append_string(fmt2("  store ~ x i8] zeroinitializer, ptr %moved~\n",id("[",count),number(i))); }
}

pub fn forget(var b: Body, path: Node) {
    let root = path.slot;
    let count = b.moved[root]+0;
    if count!=0 && computed(path) {
        let index = b.load(String.new("i64"),id("%l",path.children[0].slot));
        let flag = b.tmp(fmt2("getelementptr i8, ptr %moved~, i64 ~",number(root),index));
        b.out.append_string(fmt1("  store i8 1, ptr ~\n",flag));
        return;
    }
    var i: usize = 0;
    var offset: usize = 0;
    while i<b.paths.len() {
        if b.paths[i].slot==root {
            if crate.returns.equal(b.paths[i],path) {
                let ptr = b.tmp(fmt3("getelementptr ~ x i8], ptr %moved~, i64 0, i64 ~",id("[",count),number(root),number(offset)));
                b.out.append_string(fmt1("  store i8 1, ptr ~\n",ptr));
                return;
            }
            offset += 1;
        }
        i += 1;
    }
}
