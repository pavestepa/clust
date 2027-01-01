// The frontend creates opaque cell handles. Only generated calls may load
// their scalar or record payload, then compare and commit a replacement.
use core.string.String;
use crate.hir.Node;
use crate.nominals.Registry;
use crate.value_types.ValueType;
use crate.diagnostic.{Diagnostic,append_name};
use crate.source.Span;
use crate.loader.site;

pub fn handle(key: String): bool {
    let prefix = "$shared_";
    if key.len()<=prefix.len() { return false; }
    var i: usize = 0;
    while i<prefix.len() {
        if key.at(i)!=prefix[i] { return false; }
        i += 1;
    }
    return true;
}

fn part(name: String, start: usize, end: usize): String {
    var bytes: Array<u8> = [];
    var i = start;
    while i<end { bytes.push(name.at(i)); i += 1; }
    var text = String.new("");
    append_name(text,bytes);
    return text;
}

pub fn key(name: String): String {
    let prefix = "$shared_new_";
    if name.len()<=prefix.len() { return String.new(""); }
    var i: usize = 0;
    while i<prefix.len() {
        if name.at(i)!=prefix[i] { return String.new(""); }
        i += 1;
    }
    var result = String.new("$shared_");
    result.append_string(part(name,i,name.len()));
    return result;
}

pub fn payload(name: String, span: Span, var types: Registry, var errors: Array<Diagnostic>): String {
    if !handle(name) || !crate.claims.shared_payload(name) {
        errors.push(Diagnostic.new("E0318",String.new("shared requires a matching integer or boolean payload"),site(span)));
        return String.new("");
    }
    if name.at(8)!=36 { return part(name,8,name.len()); }
    var fields: Array<ValueType> = [];
    var i: usize = 8;
    while i<name.len() {
        i += 1;
        while i<name.len() && name.at(i)!=36 { i += 1; }
        i += 1;
        let start = i;
        while i<name.len() && name.at(i)!=36 { i += 1; }
        fields.push(types.canonical(part(name,start,i),span,errors));
    }
    let ty = types.tuple(fields,span,errors);
    return crate.expressions.copy_name(ty.name);
}

pub fn scalar(name: String): bool {
    return crate.hir.integer(name)<12 || name.equals(String.new("()")) || name.equals(String.new("bool")) ||
        name.equals(String.new("str")) || name.equals(String.new("char")) || name.equals(String.new("f32")) ||
        name.equals(String.new("f64"));
}

// Task arguments can own aggregates, but cannot smuggle a borrowed view
// or a nested task into the worker. Stop traversing recursive class edges.
pub fn transferable(name: String, types: Registry, var seen: Array<usize>): bool {
    if scalar(name) || handle(name) { return true; }
    var i: usize = 0;
    let id = types.find(name);
    if id<types.instances.len() {
        while i<seen.len() {
            if seen[i]==id { return true; }
            i += 1;
        }
        seen.push(id);
        i = 0;
        while i<types.instances[id].fields.len() {
            if !transferable(types.instances[id].fields[i].name,types,seen) { return false; }
            i += 1;
        }
        return true;
    }
    let shape = types.shape(name);
    if shape==types.products.len() { return false; }
    while i<types.products[shape].fields.len() {
        if !transferable(types.products[shape].fields[i].name,types,seen) { return false; }
        i += 1;
    }
    return true;
}

fn permitted(node: Node, var work: Array<usize>): bool {
    let k = node.kind;
    if k==1 && node.flags!=0 { return false; }
    if k==2 { return scalar(node.ty) && (node.slot==0 || (node.flags & 3)==0); }
    if k==4 || k==10 || k==11 { return true; }
    if k==15 { work.push(node.slot); }
    else if k==13 {
        let op = node.name;
        if !op.equals(String.new("-")) && !op.equals(String.new("!")) && !op.equals(String.new("~")) &&
           !op.equals(String.new("str_byte_len")) { return false; }
    } else if k==14 {
        let op = node.name;
        let binary = op.equals(String.new("+")) || op.equals(String.new("-")) || op.equals(String.new("*")) ||
            op.equals(String.new("/")) || op.equals(String.new("%")) || op.equals(String.new("==")) ||
            op.equals(String.new("!=")) || op.equals(String.new("<")) || op.equals(String.new("<=")) ||
            op.equals(String.new(">")) || op.equals(String.new(">=")) || op.equals(String.new("&&")) ||
            op.equals(String.new("||")) || op.equals(String.new("&")) || op.equals(String.new("|")) ||
            op.equals(String.new("^")) || op.equals(String.new("<<")) || op.equals(String.new(">>")) ||
            op.equals(String.new("str_equal")) || op.equals(String.new("str_byte_at"));
        if !binary { return false; }
    } else if k!=1 && k!=3 && k!=5 && k!=6 && k!=7 && k!=16 && k!=19 && k!=22 { return false; }
    var i: usize = 0;
    while i<node.children.len() {
        if !permitted(node.children[i],work) { return false; }
        i += 1;
    }
    return true;
}

// Only leaves start ready. Calls in a recursive component can never prove
// one another pure. Unrelated code cannot affect the requested roots.
pub fn verify(functions: Array<Node>, targets: Array<usize>, sites: Array<Span>, var errors: Array<Diagnostic>) {
    if targets.len()==0 || errors.len()>0 { return; }
    var edges = crate.calls.Edges.new();
    var pending: Array<usize> = [];
    var ready: Array<usize> = [];
    var i: usize = 0;
    while i<functions.len() {
        var deps: Array<usize> = [];
        var valid = permitted(functions[i],deps);
        var j: usize = 0;
        while j<deps.len() {
            if deps[j]<functions.len() { edges.add(deps[j]); }
            else { valid = false; }
            j += 1;
        }
        edges.finish();
        pending.push(if valid {deps.len()} else {18446744073709551615});
        if valid && deps.len()==0 { ready.push(i); }
        i += 1;
    }
    let callers = edges.reverse();
    i = 0;
    while i<ready.len() {
        let id = ready[i];
        var j = callers.starts[id];
        while j<callers.starts[id+1] {
            let other = callers.targets[j];
            let count = pending[other]-1;
            pending[other] = count;
            if count==0 { ready.push(other); }
            j += 1;
        }
        i += 1;
    }
    i = 0;
    while i<targets.len() {
        if targets[i]>=pending.len() || pending[targets[i]]!=0 {
            errors.push(Diagnostic.new("E0318",String.new("shared callbacks require a pure, terminating call chain"),site(sites[i])));
            return;
        }
        i += 1;
    }
}
