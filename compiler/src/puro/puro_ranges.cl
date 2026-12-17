use crate.ir_format.{fmt2,fmt3,fmt4};
// Range facts describe one arbitrary successful trip of a closed loop.
// They never remove an overflow check. An opaque use kills the fact.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.{Node,integer,copy_place};
use crate.ir_text.number;
use crate.provenance.contains;

pub class Cycle {
    pub preheader: usize;
    pub path: Array<usize>;
    pub exit: usize;
    new(preheader: usize, path: Array<usize>, exit: usize) {
        self.preheader = preheader;
        self.path = path;
        self.exit = exit;
    }

    pub fn closed(self, f: Builder): bool {
        var inside: Array<bool> = [];
        var seen: Array<bool> = [];
        while inside.len()<f.blocks.len() { inside.push(false); seen.push(false); }
        var outside: Array<usize> = [];
        outside.push(self.exit);
        var i: usize = 0;
        while i<self.path.len() {
            let at = self.path[i];
            inside[at] = true;
            if f.blocks[at].kind>=6 { outside.push(f.blocks[at].other); }
            i += 1;
        }
        if inside[f.entry] || inside[self.exit] || inside[self.preheader] { return false; }
        i = 0;
        while i<f.blocks.len() {
            let b = f.blocks[i];
            if !inside[i] && i!=self.preheader {
                if b.kind>=3 && inside[b.next] { return false; }
                if (b.kind==4 || b.kind>=6) && inside[b.other] { return false; }
            }
            i += 1;
        }
        i = 0;
        while i<outside.len() {
            let at = outside[i]+0;
            i += 1;
            if inside[at] { return false; }
            if seen[at] { continue; }
            seen[at] = true;
            let b = f.blocks[at];
            if b.kind>=3 { outside.push(b.next); }
            if b.kind==4 || b.kind>=6 { outside.push(b.other); }
        }
        return true;
    }

    pub fn peel(self, var f: Builder) {
        let start = f.blocks.len();
        var i: usize = 0;
        while i<self.path.len() {
            let old = f.blocks[self.path[i]];
            var b = Block.new(old.span);
            b.kind = old.kind;
            b.op = old.op;
            b.name = crate.expressions.copy_name(old.name);
            b.slot = old.slot;
            b.target = copy_place(old.target);
            b.next = if old.kind==3 {old.next} else {start+i+1};
            b.other = old.other;
            b.ends = old.ends.copy();
            var j: usize = 0;
            while j<old.args.len() { b.args.push(copy_place(old.args[j])); j += 1; }
            f.blocks.push(b);
            i += 1;
        }
        f.blocks[self.preheader].next = start;
    }
}

pub fn cycles(f: Builder): Array<Cycle> {
    var result: Array<Cycle> = [];
    let n = f.blocks.len();
    if n>2048 || f.locals.len()>2048 { return result; }
    var a: Array<usize> = [];
    var b: Array<usize> = [];
    while a.len()<n { a.push(n); b.push(n); }
    var i: usize = 0;
    while i<n {
        if f.blocks[i].kind==3 {
            let k = f.blocks[i].next;
            if a[k]==n { a[k] = i; }
            else if b[k]==n { b[k] = i; }
            else { b[k] = n+1; }
        }
        i += 1;
    }
    var left: usize = 16;
    i = 0;
    while i<n && left>0 {
        let head = i+0;
        i += 1;
        if b[head]>=n { continue; }
        left -= 1;
        var path: Array<usize> = [];
        var pc = head;
        var exit = n;
        while path.len()<96 {
            path.push(pc);
            let block = f.blocks[pc];
            if block.kind==4 && exit==n { exit = block.other; }
            else if block.kind==3 && block.next==head && (pc==a[head] || pc==b[head]) && exit<n {
                let pre = if pc==a[head] {b[head]} else {a[head]};
                result.push(Cycle.new(pre,path,exit));
                break;
            } else if block.kind<5 { break; }
            pc = block.next;
        }
    }
    return result;
}

fn unsigned(ty: String): bool {
    let code = integer(ty);
    return code>=6 && code<12;
}

pub fn maximum(ty: String): u128 {
    let max: u128 = 340282366920938463463374607431768211455;
    if !unsigned(ty) { return max; }
    let bits = crate.integer.width(integer(ty));
    return max >> ((128-bits) as u128);
}

pub fn exposed(f: Builder): Array<bool> {
    var result: Array<bool> = [];
    var i: usize = 0;
    while i<f.locals.len() { result.push((f.locals[i].flags & 3)!=0); i += 1; }
    i = 0;
    while i<f.blocks.len() {
        let b = f.blocks[i];
        i += 1;
        if b.kind!=7 || b.op==2 || b.op==3 || b.op==6 || b.op==11 || b.op==13 || b.op==18 { continue; }
        var j: usize = 0;
        while j<b.args.len() {
            if b.args[j].kind==2 { result[b.args[j].slot] = true; }
            j += 1;
        }
    }
    return result;
}

// Unknown, bounded, literal, header value, less than, advanced.
[Copy] pub struct Bound {
    pub form: u8;
    pub slot: usize;
    pub high: u128;
    pub amount: u128;
    pub literal: bool;
    new(form: u8, slot: usize, high: u128, amount: u128, literal: bool) {
        self.form = form;
        self.slot = slot;
        self.high = high;
        self.amount = amount;
        self.literal = literal;
    }
}

fn duplicate(v: Bound): Bound { return Bound.new(v.form,v.slot,v.high,v.amount,v.literal); }

fn unknown(): Bound { return Bound.new(0,0,0,0,false); }

class Product {
    pub id: usize;
    pub fields: Array<Bound>;
    new(id: usize, fields: Array<Bound>) { self.id = id; self.fields = fields; }
}

pub class Trace {
    pub values: Array<Bound>;
    pub exposed: Array<bool>;
    pub safe: Array<usize>;
    pub counter: usize;
    pub limit: u128;
    pub literal: bool;
    pub pushed: Array<Bound>;
    products: Array<Product>;
    new(f: Builder) {
        let blocked = exposed(f);
        var values: Array<Bound> = [];
        let safe: Array<usize> = [];
        let products: Array<Product> = [];
        let pushed: Array<Bound> = [];
        var i: usize = 0;
        while i<f.locals.len() {
            let key = f.locals[i].ty;
            if !blocked[i] && unsigned(key) { values.push(Bound.new(3,i,maximum(key),0,false)); }
            else { values.push(unknown()); }
            i += 1;
        }
        self.values = values;
        self.exposed = blocked;
        self.safe = safe;
        self.products = products;
        self.pushed = pushed;
        self.counter = f.locals.len();
        self.limit = 0;
        self.literal = false;
    }

    fn read(self, a: Node): Bound {
        if a.kind==1 {
            let value = self.values[a.slot];
            return Bound.new(value.form,value.slot,value.high,value.amount,value.literal);
        }
        if a.kind==3 && unsigned(a.ty) { return Bound.new(2,0,a.bits,0,true); }
        return unknown();
    }

    fn binary(var self, pc: usize, op: String, x: Bound, y: Bound, mask: u128): Bound {
        if x.form==0 || y.form==0 { return unknown(); }
        if op.equals(String.new("<")) {
            if x.form!=3 { return unknown(); }
            return Bound.new(4,x.slot,1,y.high,y.form==2);
        }
        var high = mask;
        let plus = op.equals(String.new("+"));
        if op.equals(String.new("&")) { high = if x.high<y.high {x.high} else {y.high}; }
        else if op.equals(String.new("%")) {
            if y.high==0 { return unknown(); }
            high = y.high-1;
        } else if op.equals(String.new("/")) {
            if y.form!=2 || y.high==0 { return unknown(); }
            high = x.high/y.high;
        } else if plus || op.equals(String.new("*")) {
            if (plus && y.high<=mask && x.high<=mask-y.high) ||
               (!plus && (y.high==0 || x.high<=mask/y.high)) {
                self.safe.push(pc);
                high = if plus {x.high+y.high} else {x.high*y.high};
            }
        }
        if plus && x.form==3 && y.form==2 && y.high>0 { return Bound.new(5,x.slot,high,y.high,false); }
        return Bound.new(1,0,high,0,false);
    }

    fn forget(var self, slot: usize) {
        self.values[slot] = unknown();
        var i: usize = 0;
        while i<self.products.len() {
            if self.products[i].id==slot { self.products[i].id = self.values.len(); }
            i += 1;
        }
    }

    pub fn run(var self, f: Builder, cycle: Cycle, push: usize, count_only: bool): bool {
        var i: usize = 0;
        while i<cycle.path.len() {
            let pc = cycle.path[i];
            let b = f.blocks[pc];
            i += 1;
            if b.kind==6 || b.kind==3 { continue; }
            if b.kind==5 {
                var j: usize = 0;
                while j<b.ends.len() { self.forget(b.ends[j]); j += 1; }
                continue;
            }
            if b.kind==4 {
                let test = self.read(b.target);
                if test.form!=4 { return false; }
                self.counter = test.slot;
                self.limit = test.amount;
                self.literal = test.literal;
                var j: usize = 0;
                while j<self.values.len() {
                    let x = self.values[j];
                    if x.form==3 && x.slot==test.slot && x.high>=test.amount {
                        self.values[j].high = if test.amount==0 {0 as u128} else {test.amount-1};
                    }
                    j += 1;
                }
                continue;
            }
            if b.kind!=7 || b.target.children.len()!=0 { return false; }
            let dest = b.target.slot;
            let ty = f.locals[dest].ty;
            let mask = maximum(ty);
            var value = unknown();
            var tuple: Array<Bound> = [];
            let op = b.op;
            if op==1 { value = self.read(b.args[0]); }
            else if (op==2 || op==3) && b.args[0].children.len()==0 { value = duplicate(self.values[b.args[0].slot]); }
            else if op==2 && b.args[0].children.len()==1 && b.args[0].children[0].kind==2 {
                let field = b.args[0].children[0].slot;
                var j: usize = 0;
                while j<self.products.len() {
                    if self.products[j].id==b.args[0].slot && field<self.products[j].fields.len() {
                        value = duplicate(self.products[j].fields[field]);
                    }
                    j += 1;
                }
            } else if op==7 && unsigned(ty) {
                let x = self.read(b.args[0]);
                value = Bound.new(1,0,if x.form!=0 && x.high<mask {x.high} else {mask},0,false);
            } else if op==6 {
                let name = b.name;
                if name.len()==1 {
                    let c = name.at(0);
                    if c!=43 && c!=45 && c!=42 && c!=38 && c!=124 && c!=94 && c!=47 && c!=37 && c!=60 { return false; }
                } else if !name.equals(String.new("<<")) && !name.equals(String.new(">>")) { return false; }
                let x = self.read(b.args[0]);
                let y = self.read(b.args[1]);
                value = self.binary(pc,name,x,y,mask);
            } else if op==9 {
                var j: usize = 0;
                while j<b.args.len() { tuple.push(self.read(b.args[j])); j += 1; }
            } else if op==8 && pc==push && self.counter<self.values.len() && b.args.len()==2 && b.args[1].kind==1 {
                let id = b.args[1].slot;
                var j: usize = 0;
                while j<self.products.len() {
                    if self.products[j].id==id { self.pushed = self.products[j].fields.copy(); }
                    j += 1;
                }
                if self.pushed.len()==0 {
                    let v = self.values[id];
                    self.pushed.push(Bound.new(v.form,v.slot,v.high,v.amount,v.literal));
                }
            } else if !(count_only && pc!=push && (op==14 || op==15 || op==8 || op==2)) && op!=4 &&
                      !(op==5 && (b.name.equals(String.new("!")) || b.name.equals(String.new("~")) || b.name.equals(String.new("-")))) {
                return false;
            }
            self.forget(dest);
            if !self.exposed[dest] {
                if tuple.len()!=0 { self.products.push(Product.new(dest,tuple)); }
                if ty.equals(String.new("bool")) { self.values[dest] = value; }
                else if unsigned(ty) {
                    if value.form==0 { value = Bound.new(1,0,mask,0,false); }
                    self.values[dest] = value;
                }
            }
        }
        let k = self.counter+0;
        return k<self.values.len() && self.values[k].form==5 && self.values[k].slot==k;
    }
}

fn incoming(var prev: Array<usize>, pc: usize, target: usize) {
    if prev[target]==prev.len() { prev[target] = pc; }
    else { let many = prev.len()+1; prev[target] = many; }
}

// Exact cardinality additionally needs an unaliased zero seed, a literal
// upper bound and one increment per successful iteration.
pub fn cardinality(f: Builder, def: usize, push: usize): usize {
    let list = cycles(f);
    var i: usize = 0;
    while i<list.len() && !contains(list[i].path,push) { i += 1; }
    if i==list.len() || contains(list[i].path,def) || !list[i].closed(f) { return 0; }
    let cycle = list[i];
    var trace = Trace.new(f);
    if !trace.run(f,cycle,push,true) || !trace.literal || trace.pushed.len()==0 ||
       trace.limit==0 || trace.limit>18446744073709551615 || trace.values[trace.counter].amount!=1 { return 0; }
    let n = f.blocks.len();
    var prev: Array<usize> = [];
    while prev.len()<n { prev.push(n); }
    i = 0;
    while i<n {
        let b = f.blocks[i];
        if b.kind>=3 { incoming(prev,i,b.next); }
        if b.kind==4 || b.kind>=6 { incoming(prev,i,b.other); }
        i += 1;
    }
    var pc = cycle.preheader+0;
    var slot = trace.counter+0;
    i = 0;
    while i<96 && pc!=f.entry && prev[pc]<n && !trace.exposed[slot] {
        let at = prev[pc];
        let b = f.blocks[at];
        if b.kind==7 && b.next==pc {
            if b.target.slot==slot {
                if b.target.children.len()!=0 || b.args.len()==0 { return 0; }
                let arg = b.args[0];
                if b.op==1 && arg.kind==3 && integer(arg.ty)<12 && arg.bits==0 { return trace.limit as usize; }
                if (b.op==1 && arg.kind==1) || (b.op==2 && arg.children.len()==0) { slot = arg.slot; }
                else { return 0; }
            }
        } else if b.kind!=3 && (b.kind!=5 || contains(b.ends,slot)) { return 0; }
        pc = at;
        i += 1;
    }
    return 0;
}

fn cost(f: Builder, cycle: Cycle, trace: Trace): usize {
    if !trace.literal || trace.limit<64 { return 0; }
    var work: usize = 0;
    var expensive = false;
    var i: usize = 0;
    while i<cycle.path.len() {
        let at = cycle.path[i];
        let b = f.blocks[at];
        i += 1;
        if b.kind!=7 { continue; }
        if b.op==5 || b.op==9 { return 0; }
        if b.op!=6 { continue; }
        if crate.ir_types.width(f.locals[b.target.slot].ty)>64 { return 0; }
        let c = b.name.at(0);
        if c==37 || c==47 { expensive = true; work += 5; }
        else if c==42 { expensive = true; work += 2; }
        else { work += 1; }
        if (c==43 || c==45 || c==42) && !contains(trace.safe,at) { work += 2; }
    }
    return if expensive {work} else {0};
}

pub class Plan {
    pub id: usize;
    pub cycle: Cycle;
    pub peel: bool;
    pub unroll: usize;
    new(id: usize, cycle: Cycle, peel: bool, unroll: usize) {
        self.id = id;
        self.cycle = cycle;
        self.peel = peel;
        self.unroll = unroll;
    }
}

pub fn select(var m: crate.ir_module.Module, functions: Array<Node>, graphs: Array<Builder>, effects: Array<bool>, foreign: Array<bool>,
              types: crate.nominals.Registry, items: Array<crate.modules.ModuleDecl>) {
    var peel_budget: usize = 256;
    var hint_budget: usize = 512;
    var i: usize = 0;
    while i<graphs.len() {
        let index = i+0;
        i += 1;
        let f = graphs[index];
        if crate.puro_regions.storage(m.regions,index) || effects[index] || foreign[index] || m.bytes[index]!=0 || f.blocks.len()>2048 { continue; }
        var j: usize = 0;
        while j<m.regions.len() && !(m.regions[j].id==index && m.regions[j].kind==5) { j += 1; }
        if j==m.regions.len() { select_loop(m,functions,index,f,peel_budget,hint_budget); }
        else {
            var transformed = Builder.new();
            transformed.lower(functions[index],types);
            crate.reachability.prune(transformed,types,items);
            crate.puro_regions.rewrite(m,index,transformed);
            select_loop(m,functions,index,transformed,peel_budget,hint_budget);
        }
    }
}

fn select_loop(var m: crate.ir_module.Module, functions: Array<Node>, index: usize, f: Builder,
               var peel_budget: usize, var hint_budget: usize) {
    var k: usize = 0;
    while k<f.blocks.len() {
        let b = f.blocks[k];
        if b.kind==7 && (b.op==7 || (b.op==6 && (b.name.equals(String.new("&")) || b.name.equals(String.new("%")) ||
           b.name.equals(String.new("/")) || b.name.equals(String.new("*"))))) { break; }
        k += 1;
    }
    if k==f.blocks.len() { return; }
    let list = cycles(f);
    var j: usize = 0;
    while j<list.len() {
        let c = list[j];
        j += 1;
        if !c.closed(f) { continue; }
        var first = Trace.new(f);
        if !first.run(f,c,f.blocks.len(),false) || first.limit<4 { continue; }
        var later = Trace.new(f);
        k = 0;
        while k<first.values.len() {
            let x = first.values[k];
            if x.form!=0 && later.values[k].form!=0 && x.high<later.values[k].high { later.values[k].high = x.high; }
            k += 1;
        }
        if !later.run(f,c,f.blocks.len(),false) { continue; }
        k = 0;
        while k<later.safe.len() && contains(first.safe,later.safe[k]) { k += 1; }
        let peel = c.path.len()<=peel_budget && k<later.safe.len();
        let work = if m.arm64 {cost(f,c,later)} else {0};
        var count: usize = if work<=8 {8} else {4};
        let price = work*count;
        let name = functions[index].name;
        let latch = c.path[c.path.len()-1];
        if price==0 || price>64 || price>hint_budget { count = 0; }
        else {
            hint_budget -= price;
            if m.explain {
                m.explanation.append_string(fmt4("PURO ~: checked loop unroll hint x~ at block ~, cost=~\n",name,number(count),number(latch),number(price)));
            }
        }
        if peel {
            peel_budget -= c.path.len();
            if m.explain {
                m.explanation.append_string(fmt2("PURO ~: peeled narrowing loop entry, cost=~\n",name,number(c.path.len())));
            }
        }
        if peel || count!=0 {
            let cycle = Cycle.new(c.preheader,c.path.copy(),c.exit);
            m.loops.push(Plan.new(index,cycle,peel,count));
            break;
        }
    }
}

pub fn hint(var m: crate.ir_module.Module, var b: crate.ir_body.Body, f: Builder, index: usize) {
    var i: usize = 0;
    while i<m.loops.len() {
        if m.loops[i].id==index && m.loops[i].unroll!=0 {
            let plan = m.loops[i];
            let at = plan.cycle.path[plan.cycle.path.len()-1];
            if at>=f.blocks.len() || f.blocks[at].kind!=3 || f.blocks[at].next!=plan.cycle.path[0] { return; }
            let n = m.tag+0;
            while b.tags.len()<f.blocks.len() { b.tags.push(0); }
            b.tags[at] = n+1;
            m.metadata.append_string(fmt3("!~ = distinct !{!~, !~}\n",number(n),number(n),number(n+1)));
            m.metadata.append_string(fmt2("!~ = !{!\"llvm.loop.unroll.count\", i32 ~}\n",number(n+1),number(plan.unroll)));
            m.tag += 2;
            return;
        }
        i += 1;
    }
}
