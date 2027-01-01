// An index over structurally validated MIR. Each operation retains its source
// PC, so operands, ordered successors, projections and unwind sites remain
// available without cloning the underlying program. A summary is never a
// license to delete effects or to skip checking the original function.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.Node;
use crate.puro_demand.Demand;
use crate.ir_text.{number,decimal};
use crate.ir_format.{fmt1,fmt2,fmt3,fmt4};
use crate.diagnostic.append_number;

extern "C" fn frontend_semantic(): i32;
extern "C" fn frontend_semantic_trace(): i32;

pub fn stage(): i32 {
    unsafe* { return frontend_semantic(); }
}

fn trace(): bool {
    unsafe* { return frontend_semantic_trace()!=0; }
}

// 0 opaque, 1 value, 2 arithmetic, 3 control, 4 exit, 5 storage end,
// 6 bound, 7 loan, 8 write, 9 call, 10 external, 11 suspension,
// 12 length, 13 indexed read, 14 indexed write, 15 growth, 16 range.
fn classify(b: Block, functions: Array<Node>, effects: Array<bool>, foreign: Array<bool>): u8 {
    if b.kind==1 || b.kind==2 { return 4; }
    if b.kind==3 || b.kind==4 { return 3; }
    if b.kind==5 { return 5; }
    if b.kind==6 { return 6; }
    if b.kind!=7 { return 0; }
    if b.op==8 {
        if b.slot<effects.len() && effects[b.slot] { return 11; }
        if b.slot<foreign.len() && foreign[b.slot] { return 10; }
        let name = functions[b.slot].name;
        let method = crate.puro_graph.method(name);
        if method==3 { return 12; }
        if method==5 { return 13; }
        if method==4 { return 14; }
        if method==1 || method==2 { return 15; }
        if name.equals(String.new("$core_bytes_append_range")) { return 16; }
        return 9;
    }
    if b.target.children.len()!=0 { return 8; }
    if b.op==1 || b.op==2 || b.op==3 || b.op==7 { return 1; }
    if b.op==4 { return 7; }
    if b.op==6 && b.args.len()==2 && b.name.len()<=2 { return 2; }
    return 0;
}

pub class Region {
    pub ops: Array<u8>;
    pub heads: Array<usize>;
    pub tails: Array<usize>;
    pub exits: Array<usize>;
    pub obligations: Array<usize>;
    pub reads: usize;
    pub writes: usize;
    pub opaque: usize;
    pub controls: usize;

    new(f: Builder, functions: Array<Node>, effects: Array<bool>, foreign: Array<bool>, demand: Demand, index: usize) {
        var ops: Array<u8> = [];
        var heads: Array<usize> = [];
        var tails: Array<usize> = [];
        var exits: Array<usize> = [];
        var obligations: Array<usize> = [];
        var reads: usize = 0;
        var writes: usize = 0;
        var opaque: usize = 0;
        var controls: usize = 0;
        var colors: Array<u8> = [];
        var pc: usize = 0;
        while pc<f.blocks.len() {
            let b = f.blocks[pc];
            let op = classify(b,functions,effects,foreign);
            ops.push(op);
            colors.push(0);
            if op==4 { exits.push(pc); }
            if op==13 { reads += 1; }
            if op==8 || op==14 || op==15 || op==16 || (b.kind==7 && b.target.children.len()!=0) { writes += 1; }
            if op==0 || op==9 || op==10 || op==11 { opaque += 1; }
            if b.kind==4 { controls += 1; }
            if (index<demand.first.len() && demand.reasons[demand.first[index]+pc]!=0) || op==0 || op==7 { obligations.push(pc); }
            pc += 1;
        }
        // Iterative DFS over normal edges only. A backward block number is
        // insufficient to detect a cycle, especially at branch joins.
        var stack: Array<usize> = [];
        if f.entry<f.blocks.len() { stack.push(f.entry); }
        while stack.len()!=0 {
            let at = stack[stack.len()-1]+0;
            let block = f.blocks[at];
            let first = colors[at]==0;
            if block.kind<3 || (!first && (block.kind!=4 || colors[at]==2)) {
                colors[at] = 3;
                stack.pop();
                continue;
            }
            colors[at] = if first {1} else {2};
            let dest = if first {block.next} else {block.other};
            if colors[dest]==0 { stack.push(dest); }
            else if colors[dest]!=3 { heads.push(dest); tails.push(at); }
        }
        self.ops = ops;
        self.heads = heads;
        self.tails = tails;
        self.exits = exits;
        self.obligations = obligations;
        self.reads = reads;
        self.writes = writes;
        self.opaque = opaque;
        self.controls = controls;
    }

    pub fn explain(self, var out: String, fn_node: Node, f: Builder, suspends: bool, detailed: bool) {
        out.append_string(fmt4("SEM S0 ~ result=~ cycles=~ branches=~",fn_node.name,f.result,number(self.heads.len()),number(self.controls)));
        out.append_string(fmt4(" reads=~ writes=~ opaque=~ obligations=~",number(self.reads),number(self.writes),number(self.opaque),number(self.obligations.len())));
        out.append_string(fmt1(" exits=~",number(self.exits.len())));
        if suspends { out.append(" suspension"); }
        out.append("\n");
        var i: usize = 0;
        while i<self.heads.len() {
            out.append_string(fmt2("  cycle b~ -> b~\n",number(self.tails[i]),number(self.heads[i])));
            i += 1;
        }
        if !detailed { return; }
        i = 0;
        while i<self.ops.len() {
            let b = f.blocks[i];
            out.append_string(fmt3("  b~ k~ op~ ",number(i),number(b.kind as usize),number(b.op as usize)));
            if b.kind==7 {
                out.append_string(fmt2("l~:~ ",number(b.target.slot),f.locals[b.target.slot].ty));
                if b.op==8 { out.append_string(fmt1("call ~",number(b.slot))); }
                else { out.append_string(b.name); }
            } else if b.kind==4 || b.kind==2 { operand(out,b.target); }
            var j: usize = 0;
            while j<b.args.len() { operand(out,b.args[j]); j += 1; }
            j = 0;
            while j<b.ends.len() { out.append_string(fmt1(" end~",number(b.ends[j]))); j += 1; }
            if b.kind>=3 { out.append_string(fmt1(" -> ~",number(b.next))); }
            if b.kind==4 || b.kind>=6 { out.append_string(fmt1(",~",number(b.other))); }
            out.append("\n");
            i += 1;
        }
    }
}

fn operand(var out: String, a: Node) {
    if a.kind==3 {
        out.append_string(fmt2(" #~:~",decimal(a.bits),a.ty));
        return;
    }
    if a.kind==2 { out.append(" &"); } else { out.append(" "); }
    append_number(out,a.slot);
    var i: usize = 0;
    while i<a.children.len() {
        out.append_string(fmt2(".~[~]",number(a.children[i].kind as usize),number(a.children[i].slot)));
        i += 1;
    }
}

pub fn analyze(var logical: Array<u8>, var out: String, explain: bool, functions: Array<Node>, graphs: Array<Builder>,
               effects: Array<bool>, foreign: Array<bool>, demand: Demand) {
    let detailed = explain && trace();
    var i: usize = 0;
    while i<graphs.len() {
        let f = graphs[i];
        var proposal: u8 = 0;
        if f.blocks.len()<=2048 && f.locals.len()<=2048 {
            let region = Region.new(f,functions,effects,foreign,demand,i);
            if region.heads.len()==3 && region.controls==3 && region.reads==3 &&
               region.writes==2 && !effects[i] { proposal = 1; }
            if region.heads.len()==1 && region.controls==2 && region.reads==0 &&
               region.writes==0 && !effects[i] { proposal = 2; }
            if proposal==0 && region.reads>0 && region.writes>0 && !effects[i] {
                proposal = 3;
            }
            if explain {
                if detailed { out.append_string(fmt1("SEM function ~\n",number(i))); }
                region.explain(out,functions[i],f,effects[i],detailed);
            }
        } else if explain { out.append_string(fmt1("SEM S0 ~ skipped=budget\n",functions[i].name)); }
        logical.push(proposal);
        i += 1;
    }
}
