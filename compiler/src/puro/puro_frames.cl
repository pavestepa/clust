use crate.ir_format.{fmt2};
// An activation lends one slot to its synchronous children. Recursion
// never becomes ready. Spawned and indirect calls retain separate frames.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.ir_text.number;

fn scalar(ty: String): bool {
    return ty.equals(String.new("()")) || (crate.io_calls.scalar(ty) && crate.ir_types.width(ty)<=64);
}

fn own(f: Builder, views: Array<bool>): usize {
    if !scalar(f.result) || f.locals.len()>496 { return 0; }
    // Match the scalar prefix emitted by ir_frames.header. Account for
    // alignment before every field and the trailing i64 child array.
    var bytes: usize = 16;
    var i: usize = 0;
    while i<f.locals.len() {
        let key = f.locals[i].ty;
        if (f.locals[i].flags & 3)!=0 || !scalar(key) { return 0; }
        var width = (crate.ir_types.width(key)+7)/8;
        if key.equals(String.new("()")) { width = 1; }
        if key.equals(String.new("f32")) { width = 4; }
        if key.equals(String.new("f64")) { width = 8; }
        if width!=1 && width!=2 && width!=4 && width!=8 { return 0; }
        bytes = ((bytes+width-1)/width+1)*width;
        if bytes>512 { return 0; }
        i += 1;
    }
    i = 0;
    while i<f.blocks.len() {
        let b = f.blocks[i];
        if b.kind==7 && (b.op==19 || b.op==20 || b.op==21 || (b.op==8 && views[b.slot])) { return 0; }
        i += 1;
    }
    return (bytes+7)/8;
}

pub class Slots {
    pub words: Array<usize>;
    pub targets: Array<usize>;
    pub shared: bool;
    pub new() {
        let words: Array<usize> = [];
        let targets: Array<usize> = [];
        self.words = words;
        self.targets = targets;
        self.shared = false;
    }

    pub fn select(var self, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>, views: Array<bool>,
                  explain: bool, var out: String) {
        var links = crate.calls.Edges.new();
        var remaining: Array<usize> = [];
        var ready: Array<usize> = [];
        var i: usize = 0;
        while i<graphs.len() {
            self.words.push(0);
            self.targets.push(0);
            var n: usize = 0;
            if effects[i] {
                var j: usize = 0;
                while j<graphs[i].blocks.len() {
                    let b = graphs[i].blocks[j];
                    if b.kind==7 && b.op==8 && !views[b.slot] && effects[b.slot] {
                        links.add(b.slot);
                        n += 1;
                    }
                    j += 1;
                }
                if n==0 { ready.push(i); }
            }
            links.finish();
            remaining.push(n);
            i += 1;
        }
        let callers = links.reverse();
        i = 0;
        while i<ready.len() {
            let child = ready[i]+0;
            i += 1;
            let size = own(graphs[child],views);
            let total = size+self.words[child];
            if views[child] || size==0 || total>64 { continue; }
            self.targets[child] = total;
            var j = callers.starts[child]+0;
            while j<callers.starts[child+1] {
                let owner = callers.targets[j];
                if total>self.words[owner] { self.words[owner] = total; }
                self.shared = true;
                let left = remaining[owner]-1;
                remaining[owner] = left;
                if left==0 { ready.push(owner); }
                j += 1;
            }
        }
        if !self.shared || !explain { return; }
        i = 0;
        while i<graphs.len() {
            if self.words[i]>0 {
                let name = functions[i].name;
                let size = self.words[i]*8;
                out.append_string(fmt2("PURO ~: shared child slot <= ~ bytes, targets {",name,number(size)));
                var seen = false;
                var j: usize = 0;
                while j<graphs.len() {
                    var k = links.starts[i]+0;
                    while k<links.starts[i+1] && links.targets[k]!=j { k += 1; }
                    if self.targets[j]!=0 && k<links.starts[i+1] {
                        if seen { out.append(", "); }
                        out.append_string(number(j));
                        seen = true;
                    }
                    j += 1;
                }
                out.append("}\n");
            }
            i += 1;
        }
    }
}
