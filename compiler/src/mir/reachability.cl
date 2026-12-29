// Keep only facts true on every incoming path. Calls, projected writes and
// cleanup can invalidate even facts for locals other than the destination.
use core.string.String;
use crate.flow.{Block,Builder};
use crate.hir.Node;
use crate.nominals.Registry;
use crate.modules.ModuleDecl;

// Facts use zero for unknown, one for booleans, two for integer bits and
// three for a variant index. Operands of equality have already been typed.
class State {
    pub live: bool;
    ids: Array<usize>;
    kinds: Array<u8>;
    bits: Array<u128>;
    new(live: bool) {
        self.live = live;
        let ids: Array<usize> = [];
        let kinds: Array<u8> = [];
        let bits: Array<u128> = [];
        self.ids = ids;
        self.kinds = kinds;
        self.bits = bits;
    }

    fn lookup(self, slot: usize): (u8,u128) {
        var i: usize = 0;
        while i<self.ids.len() {
            if self.ids[i]==slot { return (self.kinds[i],self.bits[i]); }
            i += 1;
        }
        return (0,0);
    }

    fn put(var self, slot: usize, kind: u8, bits: u128) {
        if kind==0 { return; }
        self.ids.push(slot);
        self.kinds.push(kind);
        self.bits.push(bits);
    }

    fn forget(var self, slot: usize) {
        var i: usize = 0;
        while i<self.ids.len() {
            if self.ids[i]==slot {
                let last = self.ids.len()-1;
                let id = self.ids[last];
                let kind = self.kinds[last];
                let bits = self.bits[last];
                self.ids[i] = id;
                self.kinds[i] = kind;
                self.bits[i] = bits;
                self.ids.pop();
                self.kinds.pop();
                self.bits.pop();
                return;
            }
            i += 1;
        }
    }

    fn read(self, arg: Node): (u8,u128) {
        if arg.kind==1 || (arg.kind==2 && arg.children.len()==0) { return self.lookup(arg.slot); }
        if arg.kind==3 {
            if arg.ty.equals(String.new("bool")) { return (1,arg.bits); }
            if crate.hir.integer(arg.ty)<12 { return (2,arg.bits); }
        }
        return (0,0);
    }

    pub fn path(self, block: Block): u8 {
        if block.kind!=4 { return 0; }
        let value = self.read(block.target);
        if value.0!=1 { return 0; }
        return if value.1!=0 {1} else {2};
    }

    fn result(self, block: Block): (u8,u128) {
        let op = block.op;
        if op==1 || op==2 || op==3 { return self.read(block.args[0]); }
        if op==10 { return (3,block.slot as u128); }
        if op==11 {
            let value = self.read(block.args[0]);
            if value.0==3 { return (2,value.1); }
        } else if op==5 && block.name.equals(String.new("!")) {
            let value = self.read(block.args[0]);
            if value.0==1 { return (1,1-value.1); }
        } else if op==6 && (block.name.equals(String.new("==")) || block.name.equals(String.new("!="))) {
            let a = self.read(block.args[0]);
            let b = self.read(block.args[1]);
            if a.0==b.0 && (a.0==1 || a.0==2) {
                let same = (a.1==b.1)==block.name.equals(String.new("=="));
                if same { return (1,1); }
                return (1,0);
            }
        }
        return (0,0);
    }

    pub fn advance(self, block: Block, properties: Array<u8>, success: bool): State {
        var next = State.new(true);
        var cleanup = false;
        var i: usize = 0;
        if block.kind==5 {
            while i<block.ends.len() {
                if (properties[block.ends[i]] & 3)==1 { cleanup = true; break; }
                i += 1;
            }
        }
        let op = block.op;
        let invalidate = block.kind==7 && (op==8 || op==20 || op==21 || (op==6 && block.name.equals(String.new("raw_write"))) ||
            (op==5 && (block.name.equals(String.new("raw_initialize")) || block.name.equals(String.new("raw_take")) ||
            block.name.equals(String.new("raw_drop")) || block.name.equals(String.new("storage_drop")) ||
            block.name.equals(String.new("storage_drop_range")))));
        if !invalidate {
            i = 0;
            while i<self.ids.len() {
                if !cleanup || (self.kinds[i]==3 && (properties[self.ids[i]] & 8)==0) {
                    next.put(self.ids[i],self.kinds[i],self.bits[i]);
                }
                i += 1;
            }
        }
        if block.kind==5 {
            i = 0;
            while i<block.ends.len() {
                next.forget(block.ends[i]);
                i += 1;
            }
        }
        if block.kind!=7 || !success { return next; }
        let id = block.target.slot;
        if block.target.children.len()!=0 || (properties[id] & 2)!=0 { return State.new(true); }
        if op==3 { next.forget(block.args[0].slot); }
        if op==1 || op==9 || op==10 || op==15 || op==19 || (op==5 &&
            (block.name.equals(String.new("raw_initialize")) || block.name.equals(String.new("storage_initialize")) ||
             block.name.equals(String.new("storage_replace")) || block.name.equals(String.new("storage_detach")) ||
             block.name.equals(String.new("task_join")) || block.name.equals(String.new("task_cancel")))) {
            i = 0;
            while i<block.args.len() {
                if block.args[i].kind==1 && (properties[block.args[i].slot] & 6)==4 { next.forget(block.args[i].slot); }
                i += 1;
            }
        }
        next.forget(id);
        let value = self.result(block);
        next.put(id,value.0,value.1);
        return next;
    }

    pub fn join(self, next: State): State {
        var result = State.new(true);
        var i: usize = 0;
        while i<self.ids.len() {
            let value = next.lookup(self.ids[i]);
            if value.0==self.kinds[i] && value.1==self.bits[i] { result.put(self.ids[i],value.0,value.1); }
            i += 1;
        }
        return result;
    }

    pub fn count(self): usize { return self.ids.len(); }
}

// Bit zero means non-Copy, bit one a borrowed local, bit two owned storage
// and bit three a bitwise scalar or aggregate without a descriptor.
pub fn properties(name: String, types: Registry, items: Array<ModuleDecl>): u8 {
    let owner = types.find(name);
    let shape = types.shape(name);
    if owner==types.instances.len() && shape==types.products.len() {
        if crate.shared_calls.handle(name) { return 4; }
        if name.equals(String.new("str")) { return 0; }
        if name.len()>5 && name.at(0)==84 && name.at(1)==97 && name.at(2)==115 && name.at(3)==107 && name.at(4)==60 { return 5; }
        return 8;
    }
    var info: u8 = 8;
    var i: usize = 0;
    if owner<types.instances.len() {
        if !types.instances[owner].ty.copyable { return 5; }
        let kind = items[types.instances[owner].declaration].node_tag;
        if kind==14 || kind==15 { return 4; }
        while i<types.instances[owner].fields.len() {
            let part = properties(types.instances[owner].fields[i].name,types,items);
            info = (info & (part | 4)) | (part & 4);
            i += 1;
        }
    } else {
        if !types.products[shape].ty.copyable { return 5; }
        while i<types.products[shape].fields.len() {
            let part = properties(types.products[shape].fields[i].name,types,items);
            info = (info & (part | 4)) | (part & 4);
            i += 1;
        }
        if types.products[shape].array && types.products[shape].length==0 { info = info & 8; }
    }
    return info;
}

fn visit(var states: Array<State>, var work: Array<usize>, id: usize, target: usize, success: bool,
         block: Block, flags: Array<u8>) {
    let next = states[id].advance(block,flags,success);
    if !states[target].live {
        states[target] = next;
        work.push(target);
    } else {
        let joined = states[target].join(next);
        if joined.count()!=states[target].count() {
            states[target] = joined;
            work.push(target);
        }
    }
}

pub fn prune(var body: Builder, types: Registry, items: Array<ModuleDecl>) {
    var states: Array<State> = [];
    var flags: Array<u8> = [];
    var i: usize = 0;
    while i<body.locals.len() {
        let info = properties(body.locals[i].ty,types,items);
        flags.push(if (body.locals[i].flags & 3)!=0 {info | 2} else {info});
        i += 1;
    }
    while states.len()<body.blocks.len() { let entry = states.len()==0; states.push(State.new(entry)); }
    var work: Array<usize> = [0];
    i = 0;
    while i<work.len() {
        let id = work[i];
        let block = body.blocks[id];
        let path = states[id].path(block);
        if block.kind>=3 && path!=2 { visit(states,work,id,block.next,true,block,flags); }
        if (block.kind==4 || block.kind>=6) && path!=1 { visit(states,work,id,block.other,false,block,flags); }
        i += 1;
    }
    i = 0;
    while i<body.blocks.len() {
        let path = states[i].path(body.blocks[i]);
        if !states[i].live || path!=0 {
            let span = crate.loader.site(body.blocks[i].span); var replacement = Block.new(span);
            if states[i].live {
                replacement.kind = 3;
                replacement.next = if path==1 {body.blocks[i].next} else {body.blocks[i].other};
            }
            body.blocks[i] = replacement;
        }
        i += 1;
    }
}
