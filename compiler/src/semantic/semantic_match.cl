// A bounded, fail-closed walk of the physical CFG. Capture typed slots by
// definition and match every subsequent use. Never key a proof on a local
// number, source name, span or hash. Callers must inspect both branch arms.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.puro_graph.{method,direct};

pub fn value(a: Node, slot: usize): bool {
    return a.kind==1 && a.slot==slot && a.children.len()==0;
}

pub fn plain(a: Node, slot: usize): bool {
    return a.kind==2 && a.slot==slot && a.children.len()==0;
}

pub fn input(f: Builder): bool {
    if f.parameters.len()==0 || f.blocks.len()>512 || f.locals.len()>384 { return false; }
    let p = f.locals[f.parameters[0]];
    return (p.flags & 3)==1 && p.ty.equals(String.new("$core_vec<u8>"));
}

pub class Walk {
    pub pc: usize;
    pub last: usize;
    pub dst: usize;
    pub closed: bool;
    defined: Array<bool>;
    fuel: usize;
    new(f: Builder) {
        self.pc = f.entry;
        self.last = f.entry;
        self.dst = 0;
        self.closed = false;
        self.fuel = f.blocks.len();
        var defined: Array<bool> = [];
        while defined.len()<f.locals.len() { defined.push(false); }
        var i: usize = 0;
        while i<f.parameters.len() { defined[f.parameters[i]] = true; i += 1; }
        self.defined = defined;
    }

    pub fn next(var self, f: Builder, kind: u8): bool {
        while self.fuel!=0 {
            self.fuel -= 1;
            let block = f.blocks[self.pc];
            self.last = self.pc;
            self.pc = block.next;
            if block.kind==5 {
                var j: usize = 0;
                while self.closed && j<block.ends.len() {
                    let local = f.locals[block.ends[j]];
                    if (local.flags & 3)==0 && crate.hir.integer(local.ty)>=12 &&
                       !local.ty.equals(String.new("()")) && !local.ty.equals(String.new("bool")) &&
                       !local.ty.equals(String.new("str")) { return false; }
                    j += 1;
                }
                continue;
            }
            if block.kind==6 && block.target.children.len()==0 { continue; }
            return block.kind==kind;
        }
        return false;
    }

    pub fn take(var self, f: Builder, op: u8, arity: usize): bool {
        if !self.next(f,7) { return false; }
        let b = f.blocks[self.last];
        if b.op!=op || b.args.len()!=arity || b.target.children.len()!=0 || self.defined[b.target.slot] { return false; }
        self.dst = b.target.slot;
        self.defined[b.target.slot] = true;
        return true;
    }

    pub fn literal(var self, f: Builder, ty: str, bits: usize): bool {
        if !self.take(f,1,1) { return false; }
        let arg = f.blocks[self.last].args[0];
        return arg.kind==3 && arg.ty.equals(String.new(ty)) && arg.bits==bits as u128;
    }

    pub fn read(var self, f: Builder, slot: usize): bool {
        return self.take(f,2,1) && plain(f.blocks[self.last].args[0],slot);
    }

    pub fn copy(var self, f: Builder, slot: usize): bool {
        return self.take(f,1,1) && value(f.blocks[self.last].args[0],slot);
    }

    pub fn bind(var self, f: Builder): bool {
        let v = self.dst+0;
        if !self.copy(f,v) { return false; }
        let t = self.dst+0;
        if !self.read(f,t) { return false; }
        let r = self.dst+0;
        return self.copy(f,r);
    }

    pub fn seed(var self, f: Builder, ty: str): bool {
        return self.literal(f,ty,0) && self.bind(f);
    }

    pub fn loan(var self, f: Builder, slot: usize): bool {
        if !self.take(f,4,1) { return false; }
        let arg = f.blocks[self.last].args[0];
        if (f.locals[slot].flags & 3)==0 { return plain(arg,slot); }
        return direct(arg,slot);
    }

    pub fn cast_to(var self, f: Builder, ty: str): bool {
        let a = self.dst+0;
        if !self.take(f,7,1) { return false; }
        let b = f.blocks[self.last];
        return b.name.equals(String.new(ty)) && value(b.args[0],a);
    }

    pub fn binary(var self, f: Builder, op: str, x: usize, y: usize): bool {
        if !self.take(f,6,2) { return false; }
        let b = f.blocks[self.last];
        return b.name.equals(String.new(op)) && value(b.args[0],x) && value(b.args[1],y);
    }

    pub fn update(var self, f: Builder, target: usize, x: usize, y: usize): bool {
        if !self.next(f,7) { return false; }
        let b = f.blocks[self.last];
        return b.op==6 && b.args.len()==2 && plain(b.target,target) && b.name.equals(String.new("+")) &&
               value(b.args[0],x) && value(b.args[1],y);
    }

    pub fn increment(var self, f: Builder, target: usize, ty: str): bool {
        if !self.read(f,target) { return false; }
        let a = self.dst+0;
        if !self.literal(f,ty,1) { return false; }
        let one = self.dst+0;
        return self.update(f,target,a,one);
    }

    pub fn branch(var self, f: Builder): bool {
        return self.next(f,4) && value(f.blocks[self.last].target,self.dst);
    }

    pub fn test(var self, f: Builder, slot: usize, limit: usize): bool {
        if !self.read(f,slot) { return false; }
        let a = self.dst+0;
        if !self.read(f,limit) { return false; }
        let b = self.dst+0;
        return self.binary(f,"<",a,b) && self.branch(f);
    }

    pub fn back(var self, f: Builder, head: usize): bool {
        return self.next(f,3) && self.pc==head;
    }

    pub fn length(var self, f: Builder, functions: Array<Node>, root: usize): bool {
        if !self.loan(f,root) { return false; }
        let loan = self.dst+0;
        if !self.take(f,8,1) { return false; }
        let b = f.blocks[self.last];
        return method(functions[b.slot].name)==3 && direct(b.args[0],loan);
    }

    pub fn byte(var self, f: Builder, functions: Array<Node>, views: Array<bool>, loan: usize): bool {
        let index = self.dst+0;
        if !self.take(f,8,2) { return false; }
        let b = f.blocks[self.last];
        let result = self.dst+0;
        return method(functions[b.slot].name)==5 && views[b.slot] && direct(b.args[0],loan) &&
               value(b.args[1],index) && self.take(f,2,1) && direct(f.blocks[self.last].args[0],result);
    }

    pub fn fresh(var self, f: Builder, functions: Array<Node>): bool {
        if !self.take(f,14,0) || !f.locals[self.dst].ty.equals(String.new("$core_vec<u8>")) { return false; }
        let receiver = self.dst+0;
        if !self.take(f,8,1) { return false; }
        let init = f.blocks[self.last];
        if !crate.ir_text.starts(functions[init.slot].name,"$core_vec.$init$") || !plain(init.args[0],receiver) ||
           !self.take(f,15,1) || !value(f.blocks[self.last].args[0],receiver) { return false; }
        var i: usize = 0;
        while i<4 {
            let source = self.dst+0;
            if !self.copy(f,source) { return false; }
            if i<3 {
                let owner = self.dst+0;
                if !self.take(f,3,1) || !plain(f.blocks[self.last].args[0],owner) { return false; }
            }
            i += 1;
        }
        return true;
    }

    // Scalar setup remains before the fragment and executes normally.
    // It may supply values to the consumer, but cannot create a loan.
    pub fn setup(var self, f: Builder, fold: bool): bool {
        if crate.semantic.stage()<28 { return true; }
        var budget: usize = 64;
        while self.pc<f.blocks.len() && budget!=0 && self.fuel!=0 {
            let b = f.blocks[self.pc];
            if b.kind==7 {
                if fold && b.op==4 { return true; }
                if !fold && b.op==1 && b.args.len()==1 && b.args[0].kind==3 &&
                   b.args[0].bits==0 && b.args[0].ty.equals(String.new("usize")) { return true; }
                if b.target.children.len()!=0 || self.defined[b.target.slot] ||
                   (b.op!=1 && b.op!=2 && b.op!=6 && b.op!=7) { return false; }
                let local = f.locals[b.target.slot];
                if (local.flags & 3)!=0 || (crate.hir.integer(local.ty)>=12 &&
                   !local.ty.equals(String.new("bool"))) { return false; }
                var j: usize = 0;
                while j<b.args.len() {
                    let a = b.args[j];
                    if a.kind!=3 && (a.children.len()!=0 || !self.defined[a.slot] ||
                       (f.locals[a.slot].flags & 3)!=0) { return false; }
                    j += 1;
                }
                self.defined[b.target.slot] = true;
            } else if b.kind!=5 && (b.kind!=6 || b.target.children.len()!=0) { return false; }
            self.pc = b.next;
            self.fuel -= 1;
            budget -= 1;
        }
        return false;
    }

    pub fn finish(var self, f: Builder): bool {
        self.closed = false;
        return self.next(f,2) && value(f.blocks[self.last].target,self.dst);
    }
}
