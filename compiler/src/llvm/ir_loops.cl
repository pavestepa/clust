use crate.ir_format.{fmt2,fmt3,fmt4};
// Wrapping loops retain the original checks. Hint selection follows at most
// 64 normal edges and declines ambiguous writes and nested branches.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.{Node,integer};
use crate.ir_body.Body;
use crate.ir_text.{id,number,starts};
use crate.ir_module.Module;
use crate.ir_types.width;
use crate.nominals.Registry;

pub class Sum {
    pub block: usize;
    pub base: usize;
    pub term: usize;
    pub shift: usize;
    new(pc: usize, base: usize, term: usize, shift: usize) {
        self.block = pc;
        self.base = base;
        self.term = term;
        self.shift = shift;
    }
}

// 0 unknown, 1 local, 2 constant, 3 remainder, 4 indexed element.
class Fact {
    pub kind: u8;
    pub index: usize;
    pub amount: usize;
    new(kind: u8, index: usize, amount: usize) {
        self.kind = kind;
        self.index = index;
        self.amount = amount;
    }
}

fn lookup(values: Array<Fact>, arg: Node): Fact {
    if arg.kind==1 || arg.kind==2 {
        let v = values[arg.slot];
        return Fact.new(v.kind,v.index,v.amount);
    }
    if arg.kind==3 && integer(arg.ty)<12 && arg.bits<=18446744073709551615 {
        return Fact.new(2,0,arg.bits as usize);
    }
    return Fact.new(0,0,0);
}

fn period(f: Builder, types: Registry, header: usize, latch: usize): usize {
    var values: Array<Fact> = [];
    while values.len()<f.locals.len() {
        let index = values.len();
        values.push(Fact.new(1,index,0));
    }
    var cursor = header;
    var test = false;
    var sum = f.locals.len();
    var index = f.locals.len();
    var counter = f.locals.len();
    var length: usize = 0;
    var step: usize = 0;
    var cost: usize = 0;
    var budget: usize = 64;
    while budget>0 {
        budget -= 1;
        if cursor==latch {
            if !test || sum==index || index!=counter || step==0 || length==0 { return 0; }
            var a = length;
            var b = step;
            while b!=0 {
                let r = a%b;
                a = b;
                b = r;
            }
            let count = length/a;
            return if count>=2 && count<=16 && cost*count<=256 {count} else {0};
        }
        let block = f.blocks[cursor];
        cursor = block.next;
        if block.kind==5 || block.kind==6 { continue; }
        if block.kind==4 && !test { test = true; continue; }
        if block.kind!=7 || block.target.children.len()!=0 || block.args.len()==0 { return 0; }
        cost += 1;
        let dst = block.target.slot;
        let op = block.op;
        let arg = block.args[0];
        let first = lookup(values,arg);
        var value = Fact.new(0,0,0);
        if op==1 || ((op==2 || op==3) && arg.children.len()==0) {
            value = Fact.new(first.kind,first.index,first.amount);
        } else if op==2 && arg.children.len()==1 && arg.children[0].kind==4 {
            let rem = values[arg.children[0].slot];
            let shape = types.shape(f.locals[arg.slot].ty);
            if rem.kind!=3 || rem.amount==0 || shape>=types.products.len() ||
                !types.products[shape].array || rem.amount>types.products[shape].length { return 0; }
            value = Fact.new(4,rem.index,rem.amount);
        } else if op==7 && integer(block.name)<12 {
            if first.kind==4 { value = Fact.new(4,first.index,first.amount); }
        } else if op==6 {
            let name = block.name;
            let second = lookup(values,block.args[1]);
            if name.equals(String.new("%")) && first.kind==1 && second.kind==2 {
                value = Fact.new(3,first.index,second.amount);
            } else if test && name.equals(String.new("+")) && integer(f.locals[dst].ty)<12 && first.kind==1 && first.index==dst {
                if second.kind==2 && counter==f.locals.len() {
                    counter = dst;
                    step = second.amount;
                } else if second.kind==4 && sum==f.locals.len() {
                    sum = dst;
                    index = second.index;
                    length = second.amount;
                } else { return 0; }
            } else if test || (!name.equals(String.new("<")) && !name.equals(String.new("<=")) && !name.equals(String.new("!="))) { return 0; }
        } else { return 0; }
        values[dst] = value;
    }
    return 0;
}

fn binary(block: Block, name: str): bool { return block.op==6 && block.name.equals(String.new(name)); }

fn dot(b: Body, f: Builder, header: usize, latch: usize): bool {
    if b.reads.len()==0 { return false; }
    var elements: Array<bool> = [];
    var sources: Array<usize> = [];
    while elements.len()<f.locals.len() {
        elements.push(false);
        sources.push(f.locals.len());
    }
    var cursor = header;
    var test = false;
    var product = f.locals.len();
    var sum = false;
    var budget: usize = 64;
    while budget>0 {
        budget -= 1;
        if cursor==latch { return sum; }
        let pc = cursor+0;
        let block = f.blocks[pc];
        cursor = block.next;
        if block.kind==5 || block.kind==6 { continue; }
        if block.kind==4 && !test { test = true; continue; }
        if block.kind!=7 { return false; }
        let dst = block.target.slot;
        let op = block.op;
        if op==8 && test && b.reads[pc]<f.locals.len() && block.args.len()==2 && width(f.locals[dst].ty)==64 {
            elements[dst] = true;
        } else if op==2 {
            let p = block.args[0];
            if p.children.len()==0 { sources[dst] = p.slot; }
            else if p.children.len()==1 && p.children[0].kind==1 && elements[p.slot] { elements[dst] = true; }
            else { return false; }
        } else if op==6 && block.args[0].kind==1 && block.args[1].kind==1 {
            let x = block.args[0].slot;
            let y = block.args[1].slot;
            if binary(block,"*") && elements[x] && elements[y] { product = dst; }
            else if binary(block,"+") && y==product && sources[x]==dst { sum = true; }
            else if !binary(block,"<") && !binary(block,"+") { return false; }
        } else if op!=4 && op!=1 && op!=8 && !binary(block,"<") && !binary(block,"+") { return false; }
    }
    return false;
}

// NEON has no packed 64-bit multiplication. Replace x + y*(2^k + 1)
// only along a straight-line chain with unique predecessors.
fn plain(f: Builder, i: usize): bool {
    return (f.locals[i].flags & 3)==0 && width(f.locals[i].ty)==64;
}

fn scaled(f: Builder, pc: usize, incoming: Array<usize>): Sum {
    let absent = f.blocks.len();
    let start = f.blocks[pc];
    let k = start.args[0];
    if start.target.children.len()!=0 || k.bits<3 || k.bits>18446744073709551615 { return Sum.new(absent,0,0,0); }
    var factor = (k.bits as usize)-1;
    var shift: usize = 0;
    while (factor & 1)==0 { factor /= 2; shift += 1; }
    if factor!=1 { return Sum.new(absent,0,0,0); }
    let mul = f.blocks[start.next];
    if start.next==f.entry || incoming[start.next]!=1 || mul.kind!=7 || !binary(mul,"*") || mul.target.children.len()!=0 ||
       mul.args[0].kind!=1 || mul.args[1].kind!=1 || mul.args[1].slot!=start.target.slot { return Sum.new(absent,0,0,0); }
    let add = f.blocks[mul.next];
    if mul.next==f.entry || incoming[mul.next]!=1 || add.kind!=7 || !binary(add,"+") || add.target.children.len()!=0 ||
       add.args[0].kind!=1 || add.args[1].kind!=1 || add.args[1].slot!=mul.target.slot { return Sum.new(absent,0,0,0); }
    let x = add.args[0].slot;
    let y = mul.args[0].slot;
    if y==mul.target.slot || !plain(f,start.target.slot) || !plain(f,mul.target.slot) ||
        !plain(f,x) || !plain(f,y) || !plain(f,add.target.slot) { return Sum.new(absent,0,0,0); }
    return Sum.new(mul.next,x,y,shift);
}

fn vector_loop(f: Builder, functions: Array<Node>, header: usize, latch: usize, incoming: Array<usize>): Sum {
    var cursor = header;
    var test = false;
    var reads: usize = 0;
    var writes: usize = 0;
    var sum = Sum.new(f.blocks.len(),0,0,0);
    var budget: usize = 64;
    while budget>0 {
        budget -= 1;
        if cursor==latch {
            if test && reads==2 && writes==1 { return sum; }
            break;
        }
        let pc = cursor+0;
        let block = f.blocks[pc];
        cursor = block.next;
        if block.kind==5 || block.kind==6 { continue; }
        if block.kind==4 && !test { test = true; continue; }
        if block.kind!=7 { break; }
        let op = block.op;
        if op==8 && starts(functions[block.slot].name,"$core_vec.at$") && (f.locals[block.target.slot].flags & 3)!=0 {
            reads += 1;
        } else if op==8 && starts(functions[block.slot].name,"$core_vec.set$") { writes += 1; }
        else if op==1 && test && block.args[0].kind==3 && integer(block.args[0].ty)<12 {
            let candidate = scaled(f,pc,incoming);
            if candidate.block<f.blocks.len() { sum = candidate; }
        } else if op!=1 && op!=4 && op!=2 && !binary(block,"<") && !binary(block,"+") && !binary(block,"*") { break; }
    }
    return Sum.new(f.blocks.len(),0,0,0);
}

fn vector_hint(var m: Module, lanes: usize, count: usize) {
    let n = m.tag+0;
    m.metadata.append_string(fmt4("!~ = distinct !{!~, !~, !~}\n",number(n),number(n),number(n+1),number(n+2)));
    m.metadata.append_string(fmt2("!~ = !{!\"llvm.loop.vectorize.width\", i32 ~}\n",number(n+1),number(lanes)));
    m.metadata.append_string(fmt2("!~ = !{!\"llvm.loop.interleave.count\", i32 ~}\n",number(n+2),number(count)));
    m.tag += 3;
}

pub fn analyze(var b: Body, var m: Module, f: Builder, functions: Array<Node>, types: Registry) {
    var incoming: Array<usize> = [];
    var i: usize = 0;
    while i<f.blocks.len() { incoming.push(0); b.tags.push(0); i += 1; }
    i = 0;
    while i<f.blocks.len() {
        let block = f.blocks[i];
        if block.kind>=3 { let n = incoming[block.next]+1; incoming[block.next] = n; }
        if block.kind==4 || block.kind>=6 { let n = incoming[block.other]+1; incoming[block.other] = n; }
        i += 1;
    }
    i = 0;
    while i<f.blocks.len() {
        let block = f.blocks[i];
        let header = block.next;
        if block.kind==3 && header<i {
            let n = m.tag+0;
            let count = period(f,types,header,i);
            if count!=0 {
                m.metadata.append_string(fmt3("!~ = distinct !{!~, !~}\n",number(n),number(n),number(n+1)));
                m.metadata.append_string(fmt2("!~ = !{!\"llvm.loop.unroll.count\", i32 ~}\n",number(n+1),number(count)));
                m.tag += 2;
            } else if m.arm64 {
                if dot(b,f,header,i) { vector_hint(m,1,8); }
                else {
                    let sum = vector_loop(f,functions,header,i,incoming);
                    if sum.block<f.blocks.len() { b.sums.push(sum); vector_hint(m,2,2); }
                }
            }
            if m.tag!=n { b.tags[i] = n+1; }
        }
        i += 1;
    }
}

pub fn sum_at(b: Body, pc: usize): usize {
    var i: usize = 0;
    while i<b.sums.len() && b.sums[i].block!=pc { i += 1; }
    return i;
}

pub fn emit(var b: Body, index: usize): String {
    let left = id("%l",b.sums[index].base);
    let right = id("%l",b.sums[index].term);
    let shift = number(b.sums[index].shift);
    let ty = String.new("i64");
    let x = b.load(ty,left);
    let y = b.load(ty,right);
    let doubled = b.binary("shl",ty,y,shift);
    let partial = b.binary("add",ty,x,y);
    return b.binary("add",ty,partial,doubled);
}
