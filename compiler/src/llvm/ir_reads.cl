use crate.ir_format.{fmt2,fmt3,fmt4};
// A scalar kernel with a stable vector descriptor can load its length and
// data once. The bounds check remains on each read's own failure edge.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.ir_body.Body;
use crate.ir_module.Module;
use crate.ir_text.{id,number,starts};
use crate.ir_types.{physical,vector};
use crate.ir_effects.numeric;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.returns.Fact;
use crate.provenance.contains;

fn allowed(block: Block, functions: Array<Node>, f: Builder): bool {
    if block.kind!=7 { return true; }
    if block.target.children.len()!=0 || contains(f.parameters,block.target.slot) { return false; }
    let op = block.op;
    if op==1 || op==2 || op==4 || op==7 { return true; }
    if op==6 {
        let n = block.name;
        return n.equals(String.new("+")) || n.equals(String.new("-")) || n.equals(String.new("*")) ||
          n.equals(String.new("/")) || n.equals(String.new("%")) || n.equals(String.new("&")) ||
          n.equals(String.new("|")) || n.equals(String.new("^")) || n.equals(String.new("<")) ||
          n.equals(String.new("<=")) || n.equals(String.new(">")) || n.equals(String.new(">=")) ||
          n.equals(String.new("==")) || n.equals(String.new("!="));
    }
    if op!=8 || block.args.len()==0 || block.args[0].kind!=2 { return false; }
    let name = functions[block.slot].name;
    if starts(name,"$core_vec.len$") { return block.args.len()==1; }
    return starts(name,"$core_vec.at$") && block.args.len()==2 && (f.locals[block.target.slot].flags & 3)==1;
}

pub fn analyze(var b: Body, m: Module, f: Builder, functions: Array<Node>, facts: Array<Fact>, writes: Array<Fact>,
               types: Registry, items: Array<ModuleDecl>) {
    if b.resources || !numeric(f.result,types) { return; }
    var i: usize = 0;
    var candidate = false;
    while i<f.locals.len() {
        let local = f.locals[i];
        let mode = local.flags & 3;
        if mode==2 { return; }
        if !numeric(local.ty,types) {
            if mode!=1 || !vector(local.ty) { return; }
            if contains(f.parameters,i) { candidate = true; }
        }
        i += 1;
    }
    if !candidate { return; }
    i = 0;
    while i<f.blocks.len() {
        if !allowed(f.blocks[i],functions,f) { return; }
        i += 1;
    }
    let flow = crate.provenance.Flow.new(f,facts,writes,types,items);
    if flow.rows.len()==0 { return; }
    i = 0;
    while i<f.blocks.len() {
        let block = f.blocks[i];
        var root = f.locals.len();
        if block.kind==7 && block.op==8 {
            let origins = flow.resolve(i,block.args[0]);
            if origins.places.len()==1 && origins.places[0].children.len()==0 {
                let p = origins.places[0].slot;
                if contains(f.parameters,p) && vector(f.locals[p].ty) && (f.locals[p].flags & 3)==1 {
                    root = p;
                }
            }
        }
        // The scalar shortcut indexes logical elements. Packed rows require
        // their physical stride and may also need a snapshot or write-back.
        if root<f.locals.len() && crate.ir_columns.lookup(m,b.index,i,false)<m.columns.len() {
            root = f.locals.len();
        }
        b.reads.push(root);
        i += 1;
    }
}

pub fn entry(var b: Body, f: Builder) {
    var i: usize = 0;
    while i<f.parameters.len() {
        let p = f.parameters[i];
        if contains(b.reads,p) {
            b.out.append_string(fmt2("  %vec.lenp~ = getelementptr { ptr, i64, i64 }, ptr %a~, i32 0, i32 1\n",number(p),number(p)));
            b.out.append_string(fmt4("  %vec.len~ = load i64, ptr %vec.lenp~\n  %vec.data~ = load ptr, ptr %a~\n",number(p),number(p),number(p),number(p)));
        }
        i += 1;
    }
}

pub fn read(var b: Body, var m: Module, f: Builder, pc: usize, unwind: usize,
            types: Registry, items: Array<ModuleDecl>): String {
    let p = b.reads[pc];
    let block = f.blocks[pc];
    if block.args.len()==1 { return id("%vec.len",p); }
    let index = crate.ir_values.operand(b,m,f,block.args[1],types,items);
    let valid = b.tmp(fmt2("icmp ult i64 ~, %vec.len~",index.text,number(p)));
    b.branch(valid,id("vec.ok",pc),id("vec.fail",pc));
    b.out.append_string(fmt3("vec.fail~:\n  store i1 true, ptr %fault\n  br label %b~\nvec.ok~:\n",number(pc),number(unwind),number(pc)));
    let ty = physical(f.locals[block.target.slot].ty,0,types,items,m);
    return b.tmp(fmt3("getelementptr ~, ptr %vec.data~, i64 ~",ty,number(p),index.text));
}
