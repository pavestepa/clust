// A cycle of scalar calls is fault-free when it has no local hazards and
// cannot reach any rejected callee. Process each edge once after seeding.
use core.string.String;
use crate.calls.Edges;
use crate.flow.{Block,Builder};
use crate.hir.Node;
use crate.nominals.Registry;
use crate.ir_text.starts;

pub fn numeric(ty: String, types: Registry): bool {
    if ty.equals(String.new("()")) || ty.equals(String.new("bool")) ||
       ty.equals(String.new("char")) || ty.equals(String.new("f32")) ||
       ty.equals(String.new("f64")) { return true; }
    if ty.equals(String.new("isize")) || ty.equals(String.new("usize")) ||
       ty.equals(String.new("i8")) || ty.equals(String.new("u8")) ||
       ty.equals(String.new("i16")) || ty.equals(String.new("u16")) ||
       ty.equals(String.new("i32")) || ty.equals(String.new("u32")) ||
       ty.equals(String.new("i64")) || ty.equals(String.new("u64")) ||
       ty.equals(String.new("i128")) || ty.equals(String.new("u128")) { return true; }
    let product = types.shape(ty);
    if product==types.products.len() || types.products[product].array { return false; }
    var i: usize = 0;
    while i<types.products[product].fields.len() {
        if !numeric(types.products[product].fields[i].name,types) { return false; }
        i += 1;
    }
    return true;
}

fn safe(block: Block, checked: bool, var edges: Edges): bool {
    if block.kind!=7 { return block.kind!=6; }
    if block.target.children.len()!=0 { return false; }
    let op = block.op;
    if op==8 {
        var i: usize = 0;
        while i<block.args.len() {
            if block.args[i].kind==2 { return false; }
            i += 1;
        }
        edges.add(block.slot);
        return true;
    }
    if op==1 { return true; }
    if op==2 || op==3 { return block.args[0].children.len()==0; }
    let name = block.name;
    if op==5 {
        return name.equals(String.new("!")) || name.equals(String.new("~")) ||
            (!checked && name.equals(String.new("-")));
    }
    if op!=6 { return false; }
    if name.equals(String.new("+")) || name.equals(String.new("-")) || name.equals(String.new("*")) {
        return !checked;
    }
    return name.equals(String.new("==")) || name.equals(String.new("!=")) ||
           name.equals(String.new("<")) || name.equals(String.new(">")) ||
           name.equals(String.new("<=")) || name.equals(String.new(">=")) ||
           name.equals(String.new("&")) || name.equals(String.new("|")) || name.equals(String.new("^"));
}

pub fn may_fault(functions: Array<Node>, graphs: Array<Builder>, types: Registry,
                 suspends: Array<bool>, foreign: Array<bool>, views: Array<bool>, checked: bool): Array<bool> {
    var edges = Edges.new();
    var rejected: Array<bool> = [];
    var i: usize = 0;
    while i<graphs.len() {
        let f = graphs[i];
        var ok = !suspends[i] && !foreign[i] && !views[i] && !starts(functions[i].name,"$core_") && numeric(f.result,types);
        var j: usize = 0;
        while ok && j<f.locals.len() {
            ok = (f.locals[j].flags & 3)==0 && numeric(f.locals[j].ty,types);
            j += 1;
        }
        j = 0;
        while ok && j<f.blocks.len() {
            ok = safe(f.blocks[j],checked,edges);
            j += 1;
        }
        edges.finish();
        rejected.push(!ok);
        i += 1;
    }
    let callers = edges.reverse();
    callers.propagate(rejected);
    return rejected;
}

// A local continuation may choose the next I/O step, but cannot own a
// resource, call out, unwind or suspend. Prove a finite path to return on
// every branch. Success alone is sufficient only for infallible operations.
pub fn resume_rejection(f: Builder, suspends: bool, view: bool): String {
    if suspends { return String.new("suspension"); }
    if view || f.result_access!=0 || crate.hir.integer(f.result)>=12 { return String.new("result ownership"); }
    if f.blocks.len()>64 || f.locals.len()>64 { return String.new("work limit"); }
    var i: usize = 0;
    while i<f.locals.len() {
        let local = f.locals[i];
        if (local.flags & 3)!=0 || (crate.hir.integer(local.ty)>=12 &&
           !local.ty.equals(String.new("bool")) && !local.ty.equals(String.new("()"))) {
            return String.new("loan or cleanup");
        }
        i += 1;
    }
    var returns: Array<bool> = [];
    var edges = Edges.new();
    i = 0;
    while i<f.blocks.len() {
        let b = f.blocks[i];
        if b.kind==7 && b.op==8 { return String.new("call"); }
        if !safe(b,true,edges) { return String.new("fault or unknown operation"); }
        returns.push(b.kind==2);
        i += 1;
    }
    var changed = true;
    while changed && !returns[f.entry] {
        changed = false;
        i = 0;
        while i<f.blocks.len() {
            let b = f.blocks[i];
            if !returns[i] && (b.kind==3 || b.kind==4 || b.kind==5 || b.kind==7) &&
               returns[b.next] && (b.kind!=4 || returns[b.other]) {
                returns[i] = true;
                changed = true;
            }
            i += 1;
        }
    }
    if !returns[f.entry] { return String.new("cycle or non-returning edge"); }
    return String.new("");
}
