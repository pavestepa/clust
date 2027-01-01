// Provisional control flow. Every operation and bounds check has a success
// successor and an unwind successor. The final verifier must independently
// validate these indices and the contracts before native emission.
use core.string.String;
use crate.hir.{Node,copy_place};
use crate.source.Span;
use crate.loader.site;
use crate.expressions.copy_name;
use crate.nominals.Registry;
use crate.diagnostic.append_scalar;

pub class Block {
    // Unreachable, resume, return, jump, branch, end storage, check, evaluate.
    pub kind: u8;
    pub span: Span;
    pub next: usize;
    pub other: usize;
    pub ends: Array<usize>;
    pub target: Node;
    pub args: Array<Node>;
    pub op: u8;
    pub slot: usize;
    pub name: String;
    new(span: Span) {
        self.kind = 0;
        self.span = site(span);
        self.next = 0;
        self.other = 0;
        let ends: Array<usize> = [];
        self.ends = ends;
        let args: Array<Node> = [];
        self.target = Node.new(0,span);
        self.args = args;
        self.op = 0;
        self.slot = 0;
        self.name = String.new("");
    }
}

// Iterate over an ordered call contract without allocating a list on
// each dataflow visit. Malformed target lists must fail structural checks.
pub class Callees {
    pub more: bool;
    cursor: usize;
    new(block: Block) {
        self.more = block.op==8 || block.op==19 || (block.op==20 && block.name.len()!=0);
        self.cursor = 0;
    }

    pub fn next(var self, block: Block): usize {
        self.more = false;
        if block.op!=20 { return block.slot; }
        let start = self.cursor;
        var id: usize = 0;
        while self.cursor<block.name.len() {
            let c = block.name.at(self.cursor);
            self.cursor += 1;
            if c==44 && self.cursor>start+1 {
                self.more = true;
                return id;
            }
            if c<48 || c>57 || id>(18446744073709551615-((c-48) as usize))/10 { return 18446744073709551615; }
            id = id*10+((c-48) as usize);
        }
        return if self.cursor==start {18446744073709551615} else {id};
    }
}

// Operands are local IDs, addresses with ordered projections or constants.
// The span belongs to the instruction and is kept on the operand for staging.
fn operand(kind: u8, id: usize, span: Span): Node {
    var value = Node.new(kind,span);
    value.slot = id;
    return value;
}

fn unit(span: Span): Node {
    var value = Node.new(3,span);
    value.ty = String.new("()");
    return value;
}

fn address(id: usize, view: bool, span: Span): Node {
    var value = operand(2,id,span);
    if view { value.children.push(operand(1,0,span)); }
    return value;
}

fn constant(value: Node): Node {
    var result = copy_place(value);
    result.kind = 3;
    return result;
}

class LoopState {
    pub test: usize;
    pub end: usize;
    pub depth: usize;
    pub first: usize;
    new(test: usize, end: usize, depth: usize, first: usize) {
        self.test = test;
        self.end = end;
        self.depth = depth;
        self.first = first;
    }
}

class Lifetime {
    pub slots: Array<usize>;
    new() {
        let slots: Array<usize> = [];
        self.slots = slots;
    }
}

pub class Builder {
    pub entry: usize;
    pub result_access: u8;
    pub result: String;
    pub layout: usize;
    pub blocks: Array<Block>;
    pub locals: Array<Node>;
    pub parents: Array<usize>;
    pub construction: Array<bool>;
    pub owners: Array<usize>;
    pub fields: Array<usize>;
    pub parameters: Array<usize>;
    current: usize;
    first: usize;
    scope: usize;
    scopes: Array<Lifetime>;
    loops: Array<LoopState>;
    new() {
        let blocks: Array<Block> = [];
        let locals: Array<Node> = [];
        let parents: Array<usize> = [0];
        let construction: Array<bool> = [false];
        let owners: Array<usize> = [];
        let fields: Array<usize> = [];
        let parameters: Array<usize> = [];
        let scopes: Array<Lifetime> = [];
        let loops: Array<LoopState> = [];
        self.entry = 0;
        self.result_access = 0;
        self.result = String.new("");
        self.layout = 0;
        self.blocks = blocks;
        self.locals = locals;
        self.parents = parents;
        self.construction = construction;
        self.owners = owners;
        self.fields = fields;
        self.parameters = parameters;
        self.current = 0;
        self.scope = 0;
        self.first = 0;
        self.scopes = scopes;
        self.loops = loops;
    }

    fn alive(self): bool { return self.current<self.blocks.len(); }

    fn create(var self, span: Span): usize {
        let id = self.blocks.len();
        self.blocks.push(Block.new(span));
        return id;
    }

    fn enter(var self, parent: usize, construction: bool): usize {
        let id = self.parents.len();
        self.parents.push(parent+1);
        self.construction.push(construction);
        return id;
    }

    fn temp(var self, ty: String, span: Span, mode: u8): usize {
        let id = self.locals.len();
        var local = Node.new(2,span);
        local.flags = 4 | mode;
        local.name = String.new("<temporary>");
        local.ty = copy_name(ty);
        self.locals.push(local);
        self.owners.push(self.scope);
        self.fields.push(0);
        return id;
    }

    fn jump(var self, target: usize) {
        if self.alive() {
            let id = self.current;
            self.blocks[id].kind = 3;
            self.blocks[id].next = target;
            self.current = 18446744073709551615;
        }
    }

    fn branch(var self, value: Node, yes: usize, no: usize) {
        if self.alive() {
            let id = self.current;
            self.blocks[id].kind = 4;
            self.blocks[id].target = value;
            self.blocks[id].next = yes;
            self.blocks[id].other = no;
            self.current = 18446744073709551615;
        }
    }

    fn step(var self, span: Span, kind: u8, op: u8, target: Node) {
        if !self.alive() { return; }
        let id = self.current;
        let next = self.create(span);
        self.blocks[id].kind = kind;
        self.blocks[id].span = site(span);
        self.blocks[id].next = next;
        self.blocks[id].other = 1;
        self.blocks[id].op = op;
        self.blocks[id].target = target;
        self.current = next;
    }

    fn store(var self, slot: usize, op: u8, value: Node, span: Span) {
        if !self.alive() { return; }
        let id = self.current;
        self.step(span,7,op,address(slot,false,span));
        var arguments: Array<Node> = [];
        arguments.push(value);
        self.blocks[id].args = arguments;
    }

    fn evaluate(var self, op: u8, value: Node, ty: String, span: Span, mode: u8): Node {
        let id = self.temp(ty,span,mode);
        self.store(id,op,value,span);
        return operand(1,id,span);
    }

    fn release(var self, slots: Array<usize>, span: Span) {
        if !self.alive() || slots.len()==0 { return; }
        let id = self.current;
        let next = self.create(span);
        self.blocks[id].kind = 5;
        self.blocks[id].next = next;
        self.blocks[id].ends = slots;
        self.current = next;
    }

    fn end_scope(var self, start: usize, span: Span) {
        if !self.alive() { return; }
        var slots: Array<usize> = [];
        var i = self.scopes.len();
        while i>start {
            i -= 1;
            var j: usize = 0;
            while j<self.scopes[i].slots.len() {
                slots.push(self.scopes[i].slots[j]);
                j += 1;
            }
        }
        self.release(slots,span);
    }

    fn temporaries(var self, start: usize, keep: usize, span: Span) {
        if !self.alive() { return; }
        var slots: Array<usize> = [];
        var i = start;
        while i<self.locals.len() {
            if i!=keep { slots.push(i); }
            i += 1;
        }
        self.release(slots,span);
    }

    fn finish(var self, result: Node) {
        if !self.alive() { return; }
        let id = self.current;
        self.blocks[id].kind = 2;
        self.blocks[id].target = result;
        self.current = 18446744073709551615;
    }

    pub fn temporary(self, slot: usize): bool { return slot>=self.first; }

    pub fn lower(var self, f: Node, types: Registry) {
        self.result = copy_name(f.ty);
        self.layout = f.layout;
        var i: usize = 0;
        while i+1<f.children.len() {
            if f.children[i].slot!=0 { self.parameters.push(i); }
            self.locals.push(copy_place(f.children[i]));
            self.owners.push(0);
            self.fields.push(0);
            i += 1;
        }
        self.first = i;
        let entry = self.create(f.span);
        let unwind = self.create(f.span);
        self.current = entry;
        self.block(f.children[i],types);
        self.finish(unit(f.span));
        let resume = self.create(f.span);
        self.blocks[resume].kind = 1;
        self.blocks[unwind].kind = 5;
        self.blocks[unwind].next = resume;
        var all: Array<usize> = [];
        i = 0;
        while i<self.locals.len() {
            all.push(i);
            i += 1;
        }
        self.blocks[unwind].ends = all;
    }

    fn block(var self, body: Node, types: Registry): Node {
        return self.block_mode(body,types,0);
    }

    fn block_mode(var self, body: Node, types: Registry, mode: u8): Node {
        let parent = self.scope;
        let named = body.children.len()!=0 && body.children[0].kind==37;
        let scope = self.enter(parent,named);
        self.scope = scope;
        var active = Lifetime.new();
        var i: usize = 0;
        while i<body.children.len() && body.children[i].kind==37 {
            self.fields[body.children[i].slot] = i+1;
            i += 1;
        }
        while i<body.children.len() && body.children[i].kind==4 {
            let slot = body.children[i].slot;
            self.owners[slot] = scope;
            active.slots.push(slot);
            i += 1;
        }
        self.scopes.push(active);
        var result = unit(body.span);
        while i<body.children.len() && self.alive() {
            let first = self.locals.len();
            let inner = self.enter(scope,false);
            self.scope = inner;
            if mode!=0 && i+1==body.children.len() && body.children[i].kind==6 {
                result = self.borrowed(body.children[i].children[0],types,mode);
            } else { result = self.statement(body.children[i],body.span,types); }
            self.scope = scope;
            let preserve = i+1==body.children.len() && !body.ty.equals(String.new("()")) && result.kind==1;
            if preserve { self.owners[result.slot] = parent; }
            let keep = if preserve {result.slot} else {self.locals.len()};
            self.temporaries(first,keep,body.span);
            i += 1;
        }
        let depth = self.scopes.len()-1;
        self.end_scope(depth,body.span);
        self.scopes.pop();
        self.scope = parent;
        if body.ty.equals(String.new("()")) { return unit(body.span); }
        return result;
    }

    fn statement(var self, source: Node, span: Span, types: Registry): Node {
        if source.kind==5 {
            let value = self.expr(source.children[0],types);
            self.store(source.slot,1,value,source.children[0].span);
        } else if source.kind==6 {
            return self.expr(source.children[0],types);
        } else if source.kind==7 {
            let access = self.result_access+0;
            let result = if source.children.len()==0 {unit(span)}
                else if access!=0 {self.borrowed(source.children[0],types,access)}
                else {self.raw(source.children[0],types)};
            if result.kind==1 { self.owners[result.slot] = 0; }
            let keep = if result.kind==1 {result.slot} else {self.locals.len()};
            let first = self.first;
            self.temporaries(first,keep,span);
            self.end_scope(0,span);
            if self.result_access!=0 && result.kind==1 { self.finish(address(result.slot,true,source.span)); }
            else { self.finish(result); }
        } else {
            assert(source.kind==8 || source.kind==9);
            let top = self.loops.len()-1;
            let first = self.loops[top].first;
            let depth = self.loops[top].depth;
            let target = if source.kind==8 {self.loops[top].end} else {self.loops[top].test};
            let count = self.locals.len();
            self.temporaries(first,count,span);
            self.end_scope(depth,span);
            self.jump(target);
        }
        return unit(span);
    }

    fn borrowed(var self, source: Node, types: Registry, mode: u8): Node {
        if source.kind==16 { return self.block_mode(source.children[0],types,mode); }
        if source.kind==19 { return self.conditional(source,types,mode); }
        if source.kind==35 { return self.arms(source,types,mode); }
        let path = self.place(source,types);
        return self.evaluate(4,path,source.ty,source.span,mode);
    }

    fn conditional(var self, source: Node, types: Registry, mode: u8): Node {
        let condition = self.expr(source.children[0],types);
        let yes = self.create(source.children[1].span);
        let no = self.create(source.span);
        let end = self.create(source.span);
        let result = self.temp(source.ty,source.span,mode);
        self.branch(condition,yes,no);
        self.current = yes;
        let a = self.block_mode(source.children[1],types,mode);
        let left = self.alive();
        self.store(result,1,a,source.span);
        self.jump(end);
        self.current = no;
        let b = if source.children.len()==3 {self.block_mode(source.children[2],types,mode)} else {unit(source.span)};
        let right = self.alive();
        self.store(result,1,b,source.span);
        self.jump(end);
        if left || right { self.current = end; }
        return operand(1,result,source.span);
    }

    fn short_circuit(var self, source: Node, types: Registry): Node {
        let condition = self.expr(source.children[0],types);
        let right = self.create(source.children[1].span);
        let literal = self.create(source.span);
        let end = self.create(source.span);
        let result = self.temp(source.ty,source.span,0);
        let either = source.name.equals(String.new("||"));
        if either { self.branch(condition,literal,right); }
        else { self.branch(condition,right,literal); }
        self.current = right;
        let value = self.expr(source.children[1],types);
        self.store(result,1,value,source.children[1].span);
        self.jump(end);
        self.current = literal;
        var other = unit(source.span);
        other.ty = String.new("bool");
        if either { other.bits = 1; }
        self.store(result,1,other,source.span);
        self.jump(end);
        self.current = end;
        return operand(1,result,source.span);
    }

    fn loop_body(var self, source: Node, types: Registry): Node {
        let first = self.locals.len();
        let test = self.create(source.children[0].span);
        let run = self.create(source.children[1].span);
        let end = self.create(source.span);
        self.jump(test);
        self.current = test;
        let condition = self.expr(source.children[0],types);
        let keep = if condition.kind==1 {condition.slot} else {self.locals.len()};
        self.temporaries(first,keep,source.span);
        self.branch(condition,run,end);
        let depth = self.scopes.len();
        self.loops.push(LoopState.new(test,end,depth,first));
        self.current = run;
        self.block(source.children[1],types);
        self.jump(test);
        self.loops.pop();
        self.current = end;
        return unit(source.span);
    }

    fn arms(var self, source: Node, types: Registry, mode: u8): Node {
        let end = self.create(source.span);
        let result = self.temp(source.ty,source.span,mode);
        var reaches = false;
        var i: usize = 0;
        while i<source.children.len() {
            let arm = source.children[i];
            let last = arm.children.len()-1;
            let condition = self.expr(arm.children[0],types);
            let body = self.create(arm.children[last].span);
            let next = self.create(source.span);
            self.branch(condition,body,next);
            self.current = body;
            var j: usize = 1;
            while j<=arm.slot {
                self.statement(arm.children[j],source.span,types);
                j += 1;
            }
            if arm.flags!=0 {
                let guard = self.expr(arm.children[j],types);
                let accepted = self.create(arm.children[j].span);
                self.branch(guard,accepted,next);
                self.current = accepted;
                j += 1;
            }
            while j<last {
                self.statement(arm.children[j],source.span,types);
                j += 1;
            }
            let value = self.block_mode(arm.children[last],types,mode);
            if self.alive() { reaches = true; }
            self.store(result,1,value,source.span);
            self.jump(end);
            self.current = next;
            i += 1;
        }
        self.current = if reaches {end} else {18446744073709551615};
        return operand(1,result,source.span);
    }

    fn place(var self, source: Node, types: Registry): Node {
        let k = source.kind;
        if k==11 || k==12 { return address(source.slot,k==12,source.span); }
        if k==25 || k==32 {
            var base = self.place(source.children[0],types);
            base.children.push(operand(if k==25 {2} else {3},source.slot,source.span));
            return base;
        }
        if k==26 {
            var base = self.place(source.children[0],types);
            if source.children[1].kind==10 {
                base.children.push(operand(5,source.children[1].bits as usize,source.span));
            } else {
                let value = self.expr(source.children[1],types);
                let slot = self.temp(source.children[1].ty,source.children[1].span,0);
                self.store(slot,1,value,source.children[1].span);
                var projection = operand(4,slot,source.span);
                let shape = types.shape(source.children[0].ty);
                if shape<types.products.len() { projection.parameter = types.products[shape].length; }
                base.children.push(projection);
            }
            self.step(source.span,6,0,copy_place(base));
            return base;
        }
        if (k==15 || k==38) && source.flags!=0 {
            let value = self.raw(source,types);
            return address(value.slot,true,source.span);
        }
        if k==13 && (source.name.equals(String.new("storage_view")) || source.name.equals(String.new("storage_view_mut"))) {
            let value = self.raw(source,types);
            return address(value.slot,true,source.span);
        }
        if k==31 {
            let storage = self.place(source.children[0],types);
            let value = self.evaluate(18,storage,source.ty,source.span,1);
            return address(value.slot,true,source.span);
        }
        let value = self.expr(source,types);
        let id = self.temp(source.ty,source.span,0);
        self.store(id,1,value,source.span);
        return address(id,false,source.span);
    }

    fn assignment(var self, source: Node, types: Registry): Node {
        let left = source.children[0];
        var target = self.place(left,types);
        if target.children.len()>0 && target.children[0].kind==1 {
            let saved = self.evaluate(12,target,left.ty,left.span,2);
            // The reservation points to the exact physical field, including
            // any variant payloads that contain a stored local reference.
            self.locals[saved.slot].layout = left.layout;
            target = address(saved.slot,true,left.span);
        }
        self.step(left.span,6,0,copy_place(target));
        let compound = !source.name.equals(String.new("="));
        var old = unit(source.span);
        if compound { old = self.evaluate(2,copy_place(target),left.ty,left.span,0); }
        let value = self.expr(source.children[1],types);
        // An empty variant carries no fields to infer its storage from.
        // Its temporary must still use the destination's refined enum layout.
        if self.alive() && !compound && value.kind==1 && target.children.len()==0 &&
           source.children[1].kind==28 && source.children[1].children.len()==0 {
            let layout = self.locals[target.slot].layout;
            self.locals[value.slot].layout = layout;
        }
        if self.alive() {
            let id = self.current;
            self.step(source.span,7,if compound {6} else {1},target);
            var arguments: Array<Node> = [];
            if compound {
                var name = String.new("");
                var i: usize = 0;
                while i+1<source.name.len() {
                    append_scalar(name,source.name.at(i) as u32);
                    i += 1;
                }
                self.blocks[id].name = name;
                arguments.push(old);
            }
            arguments.push(value);
            self.blocks[id].args = arguments;
        }
        return unit(source.span);
    }

    fn copyable(self, source: Node, types: Registry): bool {
        if types.task_index(source.ty)<types.tasks.len() { return false; }
        let id = types.find(source.ty);
        if id<types.instances.len() { return types.instances[id].ty.copyable; }
        let shape = types.shape(source.ty);
        if shape<types.products.len() { return types.products[shape].ty.copyable; }
        return true;
    }

    fn aggregate(var self, source: Node, types: Registry, var args: Array<Node>) {
        let parent = self.scope;
        let construction = self.enter(parent,true);
        var i: usize = 0;
        while i<source.children.len() {
            let child = source.children[i];
            if child.kind==10 { args.push(constant(child)); }
            else if child.kind==11 && self.copyable(child,types) && (self.locals[child.slot].flags & 4)==0 {
                args.push(operand(1,child.slot,child.span));
            } else {
                let inner = self.enter(construction,false);
                self.scope = inner;
                let value = self.expr(child,types);
                self.scope = parent;
                if value.kind==1 { self.owners[value.slot] = construction; }
                args.push(value);
            }
            i += 1;
        }
    }

    fn expr(var self, source: Node, types: Registry): Node {
        let value = self.raw(source,types);
        if value.kind==1 && value.slot>=self.first && source.layout!=0 {
            self.locals[value.slot].layout = source.layout;
        }
        if value.kind==1 && (self.locals[value.slot].flags & 3)!=0 && self.copyable(source,types) {
            let place = address(value.slot,true,source.span);
            return self.evaluate(2,place,source.ty,source.span,0);
        }
        return value;
    }

    fn raw(var self, source: Node, types: Registry): Node {
        if !self.alive() { return unit(source.span); }
        let k = source.kind;
        if k==10 { return self.evaluate(1,constant(source),source.ty,source.span,0); }
        if k==11 || k==12 || k==25 || k==26 || k==32 || k==31 {
            let place = self.place(source,types);
            let op: u8 = if self.copyable(source,types) {2} else {3};
            return self.evaluate(op,place,source.ty,source.span,0);
        }
        if k==16 { return self.block(source.children[0],types); }
        if k==17 {
            let place = self.place(source.children[0],types);
            self.store(source.slot,4,place,source.span);
            return unit(source.span);
        }
        if k==18 {
            let place = self.place(source.children[0],types);
            let borrowed = self.evaluate(4,place,source.ty,source.span,source.flags);
            self.locals[borrowed.slot].layout = source.children[0].layout;
            return address(borrowed.slot,true,source.span);
        }
        if k==19 { return self.conditional(source,types,0); }
        if k==20 { return self.loop_body(source,types); }
        if k==21 { return self.assignment(source,types); }
        if k==35 { return self.arms(source,types,0); }
        if k==14 && (source.name.equals(String.new("&&")) || source.name.equals(String.new("||"))) {
            return self.short_circuit(source,types);
        }
        if k==29 || k==30 || k==33 || (k==13 && source.name.equals(String.new("explicit_copy"))) {
            let place = self.place(source.children[0],types);
            let op: u8 = if k==29 {3} else if k==30 {17} else if k==33 {11} else {2};
            return self.evaluate(op,place,source.ty,source.span,0);
        }
        var args: Array<Node> = [];
        var op: u8 = 0;
        var mode: u8 = 0;
        var slot: usize = 0;
        var name = String.new("");
        if k==14 && source.name.equals(String.new("task_spawn")) {
            op = 19;
            slot = source.children[0].bits as usize;
            var i: usize = 0;
            while i<source.children[1].children.len() {
                args.push(self.expr(source.children[1].children[i],types));
                i += 1;
            }
        } else if k==23 || k==24 || k==28 {
            self.aggregate(source,types,args);
            // The checker expands a structural class clone into field values.
            // Use the ordinary allocation and completion operations for weak
            // identity, field liveness and cleanup. Never rerun user new().
            let owner = types.find(source.ty);
            if k==23 && owner<types.instances.len() && types.instances[owner].handle {
                let object = self.temp(source.ty,source.span,0);
                if self.alive() {
                    let allocation = self.current;
                    self.step(source.span,7,14,address(object,false,source.span));
                    self.blocks[allocation].name = copy_name(source.ty);
                }
                var i: usize = 0;
                while i<args.len() && self.alive() {
                    var dest = address(object,false,source.span);
                    dest.children.push(operand(2,i,source.span));
                    let pc = self.current;
                    self.step(source.span,7,1,dest);
                    var field: Array<Node> = [];
                    field.push(copy_place(args[i]));
                    self.blocks[pc].args = field;
                    i += 1;
                }
                // A direct return bypasses expr's temporary layout adjustment.
                let completed = self.evaluate(15,operand(1,object,source.span),source.ty,source.span,0);
                self.locals[completed.slot].layout = source.layout;
                return completed;
            }
            op = if k==28 {10} else {9};
            slot = source.slot;
        } else if k==34 {
            op = 13;
            var i: usize = 0;
            while i<2 {
                let child = source.children[i];
                let place = self.place(child,types);
                let local = self.evaluate(4,place,child.ty,child.span,1);
                self.locals[local.slot].layout = child.layout;
                args.push(address(local.slot,true,child.span));
                i += 1;
            }
        } else if k==13 && (source.name.equals(String.new("task_ready")) || source.name.equals(String.new("raw_addr")) || source.name.equals(String.new("raw_addr_mut"))) {
            op = 5;
            name = copy_name(source.name);
            args.push(self.place(source.children[0],types));
        } else if k==13 && (source.name.equals(String.new("storage_view")) || source.name.equals(String.new("storage_view_mut"))) {
            op = 16;
            mode = if source.name.equals(String.new("storage_view")) {1} else {2};
            slot = mode as usize;
            args.push(self.place(source.children[0].children[0],types));
            args.push(self.expr(source.children[0].children[1],types));
        } else {
            assert(k==13 || k==14 || k==15 || k==22 || k==27 || k==38 || k==39);
            var i: usize = 0;
            while i<source.children.len() {
                args.push(self.expr(source.children[i],types));
                i += 1;
            }
            if k==13 || k==14 {
                op = if k==13 {5} else {6};
                name = copy_name(source.name);
                if name.equals(String.new("raw_field")) { slot = source.slot; }
            } else if k==22 {
                op = 7;
                name = copy_name(source.ty);
            } else if k==39 {
                op = 21;
                name = copy_name(source.name);
                slot = source.slot;
            } else if k==38 {
                op = 20;
                mode = source.flags;
                name = copy_name(source.name);
                slot = source.slot;
            } else if k==15 {
                op = 8;
                mode = source.flags;
                slot = source.slot;
            } else {
                let object = self.temp(source.ty,source.span,0);
                self.locals[object].layout = source.layout;
                if self.alive() {
                    let allocation = self.current;
                    self.step(source.span,7,14,address(object,false,source.span));
                    self.blocks[allocation].name = copy_name(source.ty);
                }
                let initialized = self.temp(String.new("()"),source.span,0);
                if self.alive() {
                    let init = self.current;
                    self.step(source.span,7,8,address(initialized,false,source.span));
                    self.blocks[init].slot = source.slot;
                    var supplied: Array<Node> = [];
                    supplied.push(address(object,false,source.span));
                    crate.hir.drain(args,supplied);
                    self.blocks[init].args = supplied;
                }
                // A direct return bypasses expr's temporary layout adjustment.
                let completed = self.evaluate(15,operand(1,object,source.span),source.ty,source.span,0);
                self.locals[completed.slot].layout = source.layout;
                return completed;
            }
        }
        let result = self.temp(source.ty,source.span,mode);
        self.locals[result].layout = source.layout;
        if self.alive() {
            let id = self.current;
            self.step(source.span,7,op,address(result,false,source.span));
            self.blocks[id].name = name;
            self.blocks[id].slot = slot;
            self.blocks[id].args = args;
        }
        return operand(1,result,source.span);
    }
}

// A spawn is a local suspension effect. Ordinary calls also transmit effects
// from their targets. Keep duplicates and block order in the graph.
pub fn dependencies(body: Builder, direct: bool, var edges: crate.calls.Edges): bool {
    var effect = direct;
    var i: usize = 0;
    while i<body.blocks.len() {
        let block = body.blocks[i];
        if block.kind==7 {
            if block.op==8 { edges.add(block.slot); }
            if waits(block) { effect = true; }
            if block.op==20 {
                var targets = Callees.new(block);
                while targets.more { edges.add(targets.next(block)); }
            }
        }
        i += 1;
    }
    edges.finish();
    return effect;
}


pub fn waits(block: Block): bool {
    if block.op==19 || (block.op==20 && block.slot!=0) { return true; }
    if block.op==5 && (block.name.equals(String.new("task_yield")) || block.name.equals(String.new("task_sleep")) ||
                block.name.equals(String.new("task_join")) || block.name.equals(String.new("task_cancel")) ||
                block.name.equals(String.new("tcp_accept"))) { return true; }
    if block.op==6 && (block.name.equals(String.new("file_read_block")) || block.name.equals(String.new("file_write_block")) ||
                block.name.equals(String.new("socket_read_block")) || block.name.equals(String.new("socket_write_block")) ||
                block.name.equals(String.new("tcp_listen")) || block.name.equals(String.new("tcp_connect"))) { return true; }
    return false;
}
