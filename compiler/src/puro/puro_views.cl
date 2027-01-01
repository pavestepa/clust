use crate.ir_format.{fmt1,fmt2,fmt3,fmt4};
// A copied range can borrow the input only when no operation can
// observe capacity, escape a reference or mutate the backing bytes.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.puro_graph.{Graph,Site,direct};
use crate.hir.Node;
use crate.ir_text.{starts,number};
use crate.ir_module.Module;
use crate.provenance.contains;

fn reader(f: Builder, functions: Array<Node>, safe: Array<bool>, views: Array<bool>): bool {
    if f.blocks.len()>512 || f.parameters.len()==0 || !f.locals[f.parameters[0]].ty.equals(String.new("$core_vec<u8>")) { return false; }
    var i: usize = 0;
    while i<f.locals.len() {
        let local = f.locals[i];
        let key = local.ty;
        let mode = local.flags & 3;
        let plain = crate.hir.integer(key)<12 || key.equals(String.new("()")) || key.equals(String.new("bool")) || key.equals(String.new("str"));
        if mode==2 || (!plain && !(mode==1 && crate.ir_types.vector(key))) { return false; }
        i += 1;
    }
    i = 0;
    while i<f.blocks.len() {
        let b = f.blocks[i];
        i += 1;
        if b.kind!=7 { continue; }
        let op = b.op;
        if op==1 || op==2 || op==4 || op==7 { continue; }
        if op==8 {
            if views[b.slot] && starts(functions[b.slot].name,"$core_vec.at$") { continue; }
            if !views[b.slot] && safe[b.slot] { continue; }
        }
        let name = b.name;
        if op==5 && (name.equals(String.new("!")) || name.equals(String.new("-")) || name.equals(String.new("~"))) { continue; }
        if op==6 {
            if name.len()==1 {
                let v = name.at(0);
                if v==43 || v==45 || v==42 || v==47 || v==37 || v==38 || v==124 || v==94 || v==60 || v==62 { continue; }
            }
            if name.equals(String.new("<=")) || name.equals(String.new(">=")) || name.equals(String.new("==")) || name.equals(String.new("!=")) { continue; }
        }
        return false;
    }
    return true;
}

pub fn readers(graphs: Array<Builder>, functions: Array<Node>, effects: Array<bool>, views: Array<bool>, foreign: Array<bool>, bytes: Array<u8>): Array<bool> {
    var safe: Array<bool> = [];
    var i: usize = 0;
    while i<graphs.len() {
        let name = functions[i].name;
        safe.push(!effects[i] && (bytes[i]==1 || (bytes[i]==2 && name.equals(String.new("$core_bytes_scan_byte"))) ||
                  starts(name,"$core_vec.len$") || starts(name,"$core_vec.at$")));
        i += 1;
    }
    var round: usize = 0;
    var changed = true;
    while changed && round<8 {
        changed = false;
        i = 0;
        while i<graphs.len() {
            if !safe[i] && !effects[i] && !foreign[i] && !views[i] && !starts(functions[i].name,"$core_vec.") &&
               reader(graphs[i],functions,safe,views) {
                safe[i] = true;
                changed = true;
            }
            i += 1;
        }
        round += 1;
    }
    return safe;
}

fn source(f: Builder, g: Graph, arg: Node): usize {
    let n = f.locals.len();
    var k = arg.slot+0;
    if !direct(arg,k) { return n; }
    var left: usize = 16;
    while left>0 {
        if (f.locals[k].flags & 3)!=1 || !f.locals[k].ty.equals(String.new("$core_vec<u8>")) { return n; }
        let def = g.defs[k];
        if def==g.n && contains(f.parameters,k) { return k; }
        if def>=g.n { return n; }
        let b = f.blocks[def];
        if b.kind!=7 || b.op!=4 || b.target.children.len()!=0 || !direct(b.args[0],b.args[0].slot) { return n; }
        k = b.args[0].slot;
        left -= 1;
    }
    return n;
}

pub fn initialized(f: Builder, def: usize, append: usize, reads: Array<usize>): bool {
    var seen: Array<u8> = [];
    while seen.len()<f.blocks.len() { seen.push(0); }
    var work: Array<usize> = [];
    var states: Array<u8> = [1];
    work.push(f.entry);
    var i: usize = 0;
    while i<work.len() {
        let at = work[i]+0;
        let state = states[i]+0;
        i += 1;
        if (seen[at] & state)!=0 { continue; }
        let joined = seen[at] | state;
        seen[at] = joined;
        if (at==append && state!=2) || (contains(reads,at) && state!=4) { return false; }
        let next: u8 = if at==def {2} else if at==append {4} else {state};
        let b = f.blocks[at];
        if b.kind>=3 { work.push(b.next); states.push(next); }
        if b.kind==4 || b.kind>=6 { work.push(b.other); states.push(state); }
    }
    return true;
}

pub fn view(f: Builder, g: Graph, def: usize, sites: Array<Site>, safe: Array<bool>, bytes: Array<u8>): usize {
    var reads: Array<usize> = [];
    var append = g.n+0;
    var i: usize = 0;
    while i<sites.len() {
        let s = sites[i];
        let kind = bytes[s.target];
        if kind==6 && s.arg==0 {
            if append!=g.n || source(f,g,f.blocks[s.call].args[1])==f.locals.len() { return g.n; }
            append = s.call;
        } else if s.kind==5 {
            if !g.copied(f,s.call,false) { return g.n; }
            reads.push(s.loan);
        } else if (s.arg==0 && safe[s.target]) || (s.arg==1 && kind==6) || (s.arg==2 && kind==7) {
            reads.push(s.loan);
        } else { return g.n; }
        i += 1;
    }
    if append==g.n || reads.len()==0 || !initialized(f,def,append,reads) { return g.n; }
    return append;
}

fn reaches(graphs: Array<Builder>, start: usize, target: usize): bool {
    var seen: Array<bool> = [];
    while seen.len()<graphs.len() { seen.push(false); }
    var todo: Array<usize> = [start];
    var i: usize = 0;
    while i<todo.len() {
        let at = todo[i]+0;
        i += 1;
        if at==target { return true; }
        if seen[at] { continue; }
        seen[at] = true;
        var j: usize = 0;
        while j<graphs[at].blocks.len() {
            let b = graphs[at].blocks[j];
            if b.kind==7 && b.op==8 { todo.push(b.slot); }
            j += 1;
        }
    }
    return false;
}

pub fn forwarding(var m: Module, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>, remaining: usize) {
    var inputs: Array<usize> = [];
    var borrowed: Array<bool> = [];
    while inputs.len()<graphs.len() { inputs.push(0); borrowed.push(false); }
    var i: usize = 0;
    var count: usize = 0;
    while i<m.regions.len() {
        let p = m.regions[i];
        i += 1;
        if p.kind!=4 || m.inline[p.id] { continue; }
        if borrowed[p.id] { inputs[p.id] = 0; continue; }
        borrowed[p.id] = true;
        let f = graphs[p.id];
        let g = Graph.new(f);
        let k = source(f,g,f.blocks[p.call].args[1]);
        var j: usize = 0;
        while j<f.parameters.len() {
            if f.parameters[j]==k { inputs[p.id] = j+1; count += 1; }
            j += 1;
        }
    }
    i = 0;
    var budget = remaining;
    while count>0 && i<graphs.len() {
        let caller = i+0;
        i += 1;
        if effects[caller] || borrowed[caller] || m.inline[caller] { continue; }
        let f = graphs[caller];
        var j: usize = 0;
        while j<f.blocks.len() {
            let pc = j+0;
            let b = f.blocks[j];
            j += 1;
            if b.kind!=7 || b.op!=8 || inputs[b.slot]==0 { continue; }
            let cost = graphs[b.slot].blocks.len();
            if cost>1024 || cost>budget || b.args.len()<inputs[b.slot] { continue; }
            let graph = Graph.new(f);
            if source(f,graph,b.args[inputs[b.slot]-1])==f.locals.len() || reaches(graphs,b.slot,caller) { continue; }
            m.forward.push(crate.puro_regions.Use.new(caller,pc,b.slot,0));
            if m.explain {
                let name = functions[caller].name;
                let to = functions[b.slot].name;
                m.explanation.append_string(fmt3("PURO ~: inline=true at block ~ forwarding readonly range to ~\n",name,number(pc),to));
            }
            budget -= cost;
            count -= 1;
            inputs[b.slot] = 0;
        }
    }
}

pub fn emit(var b: crate.ir_body.Body, var m: Module, f: Builder, pc: usize, root: usize, types: crate.nominals.Registry,
            items: Array<crate.modules.ModuleDecl>): String {
    let block = f.blocks[pc];
    let unwind = pc+f.blocks.len();
    let src = crate.ir_values.place(b,m,f,block.args[1],unwind,types,items);
    let start = crate.ir_values.operand(b,m,f,block.args[2],types,items);
    let count = crate.ir_values.operand(b,m,f,block.args[3],types,items);
    let ptr = b.tmp(fmt1("getelementptr { ptr, i64, i64 }, ptr ~, i32 0, i32 1",src.text));
    let len = b.tmp(fmt1("load i64, ptr ~",ptr));
    let valid = b.tmp(fmt2("icmp ule i64 ~, ~",start.text,len));
    let room = b.tmp(fmt2("sub i64 ~, ~",len,start.text));
    let fits = b.tmp(fmt2("icmp ule i64 ~, ~",count.text,room));
    let ok = b.tmp(fmt2("and i1 ~, ~",valid,fits));
    b.out.append_string(fmt4("  br i1 ~, label %range.valid~, label %range.error~\nrange.error~:\n",ok,number(root),number(root),number(root)));
    crate.ir_expr.operation(b,m,f,block,String.new("i8"),unwind,types,items);
    b.out.append_string(fmt1("  unreachable\nrange.valid~:\n",number(root)));
    let data = b.tmp(fmt1("load ptr, ptr ~",src.text));
    let start_ptr = b.tmp(fmt2("getelementptr i8, ptr ~, i64 ~",data,start.text));
    let base = b.tmp(fmt1("insertvalue { ptr, i64, i64 } zeroinitializer, ptr ~, 0",start_ptr));
    let slice = b.tmp(fmt2("insertvalue { ptr, i64, i64 } ~, i64 ~, 1",base,count.text));
    let result = b.tmp(fmt2("insertvalue { ptr, i64, i64 } ~, i64 ~, 2",slice,count.text));
    b.out.append_string(fmt2("  store { ptr, i64, i64 } ~, ptr %puro.view~\n",result,number(root)));
    return String.new("0");
}
