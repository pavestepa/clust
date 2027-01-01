// Future reads distinguish the current value of a place from a later
// replacement. Disjoint fields and distinct constant indices stay independent.
use core.string.String;
use crate.types.SyntaxNode;
use crate.source.Span;
use crate.loader.site;

fn root(node: SyntaxNode): bool {
    if node.kind==11 { return true; }
    if node.kind==15 || node.kind==18 || node.kind==24 { return root(node.children[0]); }
    return false;
}

fn depth(node: SyntaxNode): usize {
    if node.kind==11 { return 0; }
    if node.kind==15 { return depth(node.children[0]); }
    return 1+depth(node.children[0]);
}

fn matches(a: SyntaxNode, b: SyntaxNode, covers: bool): bool {
    if a.kind==15 { return matches(a.children[0],b,covers); }
    if b.kind==15 { return matches(a,b.children[0],covers); }
    let x = depth(a);
    let y = depth(b);
    if x>y { return !covers && matches(a.children[0],b,false); }
    if y>x { return matches(a,b.children[0],covers); }
    if x==0 { return a.names[0].equals(b.names[0]); }
    if a.kind!=b.kind && covers { return false; }
    if a.kind==18 && b.kind==18 && !a.names[0].equals(b.names[0]) { return false; }
    if a.kind==24 && b.kind==24 {
        if a.children[1].kind==10 && b.children[1].kind==10 {
            let first = crate.constants.parse(a.children[1].names[0],10,false);
            let second = crate.constants.parse(b.children[1].names[0],10,false);
            if first.error==0 && second.error==0 {
                if first.raw!=second.raw { return false; }
            } else if covers { return false; }
        } else if covers { return false; }
    }
    return matches(a.children[0],b.children[0],covers);
}

// A path is live until a covering assignment or a control transfer. Keep
// evidence of a read even when the path then exits through a return.
fn join(a: u8, b: u8): u8 {
    let used = (a | b) & 2;
    if (a & b & 4)!=0 { return used | 4; }
    if (a & 5)==1 || (b & 5)==1 { return used | 1; }
    return used;
}

fn address(node: SyntaxNode, target: SyntaxNode, state: u8): u8 {
    if node.kind==18 || node.kind==15 { return address(node.children[0],target,state); }
    if node.kind==24 {
        let base = address(node.children[0],target,state);
        return read(node.children[1],target,base);
    }
    return state;
}

fn scan(node: SyntaxNode, start: usize, target: SyntaxNode, state: u8): u8 {
    var next = state;
    var i = start;
    while i<node.children.len() && next==1 {
        next = read(node.children[i],target,next);
        i += 1;
    }
    return next;
}

fn read(node: SyntaxNode, target: SyntaxNode, state: u8): u8 {
    if state!=1 { return state; }
    let k = node.kind;
    if root(node) {
        if matches(node,target,false) { return 3; }
        return address(node,target,state);
    }
    if k==14 {
        var next = address(node.children[0],target,state);
        if !node.names[0].equals(String.new("=")) { next = read(node.children[0],target,next); }
        next = read(node.children[1],target,next);
        if root(node.children[0]) && matches(node.children[0],target,true) { return next & 6; }
        return next;
    }
    if k==37 || k==38 {
        let test = read(node.children[0],target,state);
        let yes = read(node.children[1],target,test);
        if k==38 { return test | (yes & 2); }
        let no = if node.children.len()==3 {read(node.children[2],target,test)} else {test};
        return join(yes,no);
    }
    if k==44 {
        let test = read(node.children[0],target,state);
        var merged: u8 = (test & 2) | 4;
        var i: usize = 1;
        while i<node.children.len() {
            merged = join(merged,scan(node.children[i],1,target,test));
            i += 1;
        }
        return merged;
    }
    if k==13 && (node.names[0].equals(String.new("&&")) || node.names[0].equals(String.new("||"))) {
        let left = read(node.children[0],target,state);
        return join(left,read(node.children[1],target,left));
    }
    if k==34 || k==35 { return 6; }
    if k==33 { return scan(node,0,target,state) | 4; }
    if k==32 { return read(node.children[node.children.len()-1],target,state); }
    if k==1 || k==2 || k==3 || k==9 || k==58 { return state; }
    if k==43 { return if matches_name(target,node.children[0].names[0]) {3} else {state}; }
    if k==49 || k==25 { return read(node.children[0],target,state); }
    return scan(node,if k==56 {1} else {0},target,state);
}

fn matches_name(target: SyntaxNode, name: String): bool {
    if target.kind==11 { return target.names[0].equals(name); }
    return matches_name(target.children[0],name);
}

// Start in the innermost containing statement. Continue outside its block
// only on paths that resume normally. A loop can reach the same use again.
fn resume(node: SyntaxNode, target: SyntaxNode): u8 {
    if node.span.source!=target.span.source || node.span.start>target.span.start || node.span.end<target.span.end { return 0; }
    var i: usize = 0;
    var state: u8 = 1;
    while i<node.children.len() {
        let current = node.children[i];
        if current.span.source==target.span.source && current.span.start<=target.span.start && current.span.end>=target.span.end {
            state = resume(current,target);
            if node.kind==30 {
                if current.kind==33 { return state | 4; }
                state = scan(node,i+1,target,state);
            }
            if node.kind==38 && i==1 && state==1 { return 3; }
            break;
        }
        i += 1;
    }
    return state;
}

pub class Reads {
    spans: Array<Span>;
    new() {
        let spans: Array<Span> = [];
        self.spans = spans;
    }
    pub fn collect(var self, node: SyntaxNode, body: SyntaxNode) {
        var i: usize = 0;
        while i<node.children.len() {
            let child = node.children[i];
            // An if expression can supply the owner of a field from
            // either arm. Its final name is an expression statement.
            if (node.kind==16 || node.kind==17 || node.kind==31 || (node.kind==14 && i==1) ||
                ((node.kind==19 || node.kind==56) && i>0) || (node.kind==32 && i+1==node.children.len())) && root(child) &&
               (resume(body,child) & 2)!=0 { self.spans.push(site(child.span)); }
            self.collect(child,body);
            i += 1;
        }
    }
    pub fn needed(self, span: Span): bool {
        var i: usize = 0;
        while i<self.spans.len() {
            let current = self.spans[i];
            if current.source==span.source && current.start==span.start && current.end==span.end { return true; }
            i += 1;
        }
        return false;
    }
}
