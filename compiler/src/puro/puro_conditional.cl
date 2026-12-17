use crate.ir_format.{fmt3,fmt5};
// If-convert a repeated guarded arithmetic update. Speculate only copies
// of definitely initialized private integers. Preserve the checked update.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.puro_graph.Graph;
use crate.provenance.contains;
use crate.ir_text.number;
use crate.ir_module.Module;
use crate.ir_body.Body;

pub class Guard {
    pub branch: usize;
    pub rhs: usize;
    pub predicate: usize;
    pub neutral: String;
    new(branch: usize, rhs: usize, predicate: usize, neutral: String) {
        self.branch = branch;
        self.rhs = rhs;
        self.predicate = predicate;
        self.neutral = neutral;
    }
}

fn single(f: Builder, g: Graph, pc: usize): bool {
    return pc!=f.entry && g.prev.starts[pc]+1==g.prev.starts[pc+1];
}

fn copy(f: Builder, g: Graph, pc: usize): bool {
    let b = f.blocks[pc];
    return single(f,g,pc) && b.kind==7 && b.op==2 && b.target.children.len()==0 && b.args[0].children.len()==0;
}

fn unit(f: Builder, g: Graph, pc: usize): bool {
    let b = f.blocks[pc];
    return single(f,g,pc) && b.kind==7 && b.op==1 && b.target.children.len()==0 && b.args[0].kind==3 &&
        b.args[0].ty.equals(String.new("()")) && single(f,g,b.next) && f.blocks[b.next].kind==3;
}

fn ready(f: Builder, g: Graph, at: usize, slot: usize): bool {
    var work: Array<usize> = [at];
    var seen: Array<bool> = [];
    while seen.len()<g.n { seen.push(false); }
    var i: usize = 0;
    var left: usize = 512;
    while i<work.len() {
        let pc = work[i]+0;
        i += 1;
        if seen[pc] { continue; }
        if left==0 || (pc==f.entry && !contains(f.parameters,slot)) { return false; }
        seen[pc] = true;
        left -= 1;
        var j = g.prev.starts[pc]+0;
        while j<g.prev.starts[pc+1] {
            let from_pc = g.prev.targets[j];
            let b = f.blocks[from_pc];
            j += 1;
            if b.kind==5 && contains(b.ends,slot) { return false; }
            if b.kind==7 {
                if b.target.slot==slot && b.target.children.len()==0 && b.next==pc && b.other!=pc { continue; }
                if b.op==3 && b.args[0].slot==slot { return false; }
            }
            work.push(from_pc);
        }
    }
    return true;
}

fn repeats(f: Builder, join: usize, target: usize): bool {
    var todo: Array<usize> = [join];
    var seen: Array<bool> = [];
    while seen.len()<f.blocks.len() { seen.push(false); }
    var i: usize = 0;
    var left: usize = 512;
    while i<todo.len() && left>0 {
        let pc = todo[i]+0;
        i += 1;
        if pc==target { return true; }
        if seen[pc] { continue; }
        seen[pc] = true;
        left -= 1;
        let b = f.blocks[pc];
        if b.kind>=3 { todo.push(b.next); }
        if b.kind==4 || b.kind>=6 { todo.push(b.other); }
    }
    return false;
}

fn update(f: Builder, g: Graph, pc: usize, exposed: Array<bool>, var guards: Array<Guard>) {
    let branch = f.blocks[pc];
    let yes = f.blocks[branch.next];
    if !single(f,g,branch.next) || yes.kind!=6 || yes.target.children.len()!=0 { return; }
    let lhs = yes.next;
    if !copy(f,g,lhs) { return; }
    let rhs = f.blocks[lhs].next;
    if !copy(f,g,rhs) { return; }
    let at = f.blocks[rhs].next;
    let op = f.blocks[at];
    if !single(f,g,at) || op.kind!=7 || op.op!=6 || op.target.children.len()!=0 || op.name.len()!=1 { return; }
    let code = op.name.at(0);
    if code!=43 && code!=45 && code!=124 && code!=94 && code!=42 && code!=38 { return; }
    let acc = f.blocks[lhs].args[0].slot;
    let term = f.blocks[rhs].args[0].slot;
    let a = f.blocks[lhs].target.slot;
    let b = f.blocks[rhs].target.slot;
    if yes.target.slot!=acc || op.target.slot!=acc || op.args[0].kind!=1 || op.args[1].kind!=1 ||
       op.args[0].slot!=a || op.args[1].slot!=b || a==b || a==acc || b==acc || a==term || b==term ||
       contains(f.parameters,a) || contains(f.parameters,b) || contains(f.parameters,acc) || g.defs[a]!=lhs || g.defs[b]!=rhs { return; }
    let keys: Array<usize> = [acc,term,a,b];
    var i: usize = 0;
    while i<keys.len() {
        let k = keys[i];
        if exposed[k] || crate.hir.integer(f.locals[k].ty)>=12 || !f.locals[k].ty.equals(f.locals[acc].ty) { return; }
        i += 1;
    }
    let end = f.blocks[op.next];
    if !single(f,g,op.next) || end.kind!=5 || end.ends.len()!=2 || end.ends[0]!=a || end.ends[1]!=b { return; }
    let no = branch.other;
    if !unit(f,g,no) || !unit(f,g,end.next) || f.blocks[no].target.slot!=f.blocks[end.next].target.slot { return; }
    let join = f.blocks[f.blocks[no].next].next;
    if f.blocks[f.blocks[end.next].next].next!=join || !repeats(f,join,pc) || !ready(f,g,pc,acc) || !ready(f,g,pc,term) { return; }
    let neutral = if code==42 {"1"} else if code==38 {"-1"} else {"0"};
    guards.push(Guard.new(pc,rhs,branch.target.slot,String.new(neutral)));
}

pub fn select(var m: Module, var b: Body, name: String, f: Builder) {
    if m.mode!=2 || f.blocks.len()>2048 { return; }
    var i: usize = 0;
    while i<f.blocks.len() && f.blocks[i].kind!=6 { i += 1; }
    if i==f.blocks.len() { return; }
    let g = Graph.new(f);
    let exposed = crate.puro_ranges.exposed(f);
    i = 0;
    while i<g.n && b.guards.len()<16 {
        if f.blocks[i].kind==4 && f.blocks[i].target.kind==1 {
            let n = b.guards.len();
            update(f,g,i,exposed,b.guards);
            if m.explain && n<b.guards.len() {
                let neutral = b.guards[n].neutral;
                m.explanation.append_string(fmt3("PURO ~: guarded scalar update b~, neutral ~\n",name,number(i),neutral));
            }
        }
        i += 1;
    }
}

pub fn branch(b: Body, pc: usize): bool {
    var i: usize = 0;
    while i<b.guards.len() {
        if b.guards[i].branch==pc { return true; }
        i += 1;
    }
    return false;
}

pub fn term(var b: Body, var m: Module, f: Builder, pc: usize, ty: String, types: crate.nominals.Registry,
            items: Array<crate.modules.ModuleDecl>): String {
    var i: usize = 0;
    while i<b.guards.len() {
        if b.guards[i].rhs==pc {
            let predicate = b.guards[i].predicate+0;
            let test = crate.ir_values.load_local(b,m,f,predicate,types,items);
            let value = crate.ir_expr.operation(b,m,f,f.blocks[pc],ty,f.blocks.len()+pc,types,items);
            let neutral = crate.expressions.copy_name(b.guards[i].neutral);
            return b.tmp(fmt5("select i1 ~, ~ ~, ~ ~",test.text,ty,value,ty,neutral));
        }
        i += 1;
    }
    return String.new("");
}
