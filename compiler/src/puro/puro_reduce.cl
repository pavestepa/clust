// Forward an indexed producer into a wrapping sum only when replaying
// both graphs yields the same interned term for all parameter values.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.hir.{Node,copy_place};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.puro_demand.Demand;
use crate.source.Span;

fn zero(span: Span): Node {
    var value = Node.new(3,span);
    value.ty = String.new("u64");
    return value;
}

fn operand(kind: u8, slot: usize, span: Span): Node {
    var value = Node.new(kind,span);
    value.slot = slot;
    return value;
}

fn jump(b: Block): Block {
    var next = Block.new(b.span);
    next.kind = 3;
    next.next = b.next;
    return next;
}

fn array(key: String, types: Registry): bool {
    let shape = types.shape(key);
    if shape>=types.products.len() { return false; }
    let product = types.products[shape];
    return product.array && product.length>=1 && product.length<=128 && product.fields[0].name.equals(String.new("u64"));
}

fn supported(f: Builder, types: Registry): bool {
    if !f.result.equals(String.new("u64")) || f.locals.len()>256 || f.blocks.len()>512 { return false; }
    var i: usize = 0;
    while i<f.parameters.len() {
        if !f.locals[f.parameters[i]].ty.equals(String.new("u64")) { return false; }
        i += 1;
    }
    i = 0;
    while i<f.locals.len() {
        let local = f.locals[i];
        let key = local.ty;
        if (local.flags & 3)!=0 || (!key.equals(String.new("u64")) && !key.equals(String.new("usize")) &&
           !key.equals(String.new("bool")) && !array(key,types)) { return false; }
        i += 1;
    }
    return true;
}

pub fn apply(var f: Builder, span: Span, types: Registry): str {
    let sum = f.locals.len();
    let n = f.blocks.len();
    var failure = n;
    var pc: usize = 0;
    while pc<n {
        let i = pc+0;
        pc += 1;
        let kind = f.blocks[i].kind+0;
        let site = crate.loader.site(f.blocks[i].span);
        if kind==2 {
            f.blocks[i].target = operand(1,sum,site);
            continue;
        }
        if kind<6 { continue; }
        let dst = f.blocks[i].target.slot+0;
        let op = f.blocks[i].op+0;
        if array(f.locals[dst].ty,types) {
            if kind==6 || f.blocks[i].target.children.len()==0 {
                if kind==7 && op!=1 && op!=2 && op!=9 { return "unsupported array producer"; }
                let replacement = jump(f.blocks[i]);
                f.blocks[i] = replacement;
            } else {
                if op!=1 { return "unsupported store"; }
                if f.blocks[i].target.children.len()!=1 || f.blocks[i].target.children[0].kind!=4 { return "unsupported projection"; }
                var args: Array<Node> = [];
                args.push(operand(1,sum,site));
                args.push(copy_place(f.blocks[i].args[0]));
                f.blocks[i].target = operand(2,sum,site);
                f.blocks[i].args = args;
                f.blocks[i].op = 6;
                f.blocks[i].name = String.new("+");
                failure = f.blocks[i].other;
            }
        } else if kind==7 && op==2 && array(f.locals[f.blocks[i].args[0].slot].ty,types) {
            var args: Array<Node> = [];
            args.push(zero(site));
            f.blocks[i].args = args;
            f.blocks[i].op = 1;
        }
    }
    if failure==n { return "missing producer"; }
    var i: usize = 0;
    while i<sum {
        if array(f.locals[i].ty,types) {
            pc = 0;
            while pc<n {
                if crate.validation.uses(f.blocks[pc],i) { return "array escapes"; }
                pc += 1;
            }
        }
        i += 1;
    }
    var local = Node.new(2,span);
    local.flags = 4;
    local.ty = String.new("u64");
    local.name = String.new("<PURO sum>");
    f.locals.push(local);
    f.fields.push(0);
    f.owners.push(0);
    var initial = Block.new(span);
    initial.kind = 7;
    initial.op = 1;
    initial.target = operand(2,sum,span);
    initial.args.push(zero(span));
    initial.next = f.entry;
    initial.other = failure;
    f.blocks.push(initial);
    f.entry = n;
    return "";
}

pub fn propose(f: Builder, function: Node, d: Demand, index: usize, fixed: bool, types: Registry, items: Array<ModuleDecl>): str {
    if fixed || !supported(f,types) { return "unsupported signature, storage or size"; }
    var stores = f.locals.len();
    var reads = f.locals.len();
    var pc: usize = 0;
    while pc<f.blocks.len() {
        let code = d.reasons[d.first[index]+pc];
        if code==4 || code==6 || code==7 { return "observable or unknown operation"; }
        pc += 1;
    }
    pc = 0;
    while pc<f.blocks.len() {
        let b = f.blocks[pc];
        pc += 1;
        if b.kind!=7 { continue; }
        if b.target.children.len()!=0 && array(f.locals[b.target.slot].ty,types) {
            if stores!=f.locals.len() { return "requires one indexed producer and one consumer"; }
            stores = b.target.slot;
        }
        if b.op==2 && b.args[0].children.len()!=0 && array(f.locals[b.args[0].slot].ty,types) {
            if reads!=f.locals.len() { return "requires one indexed producer and one consumer"; }
            reads = b.args[0].slot;
        }
    }
    if stores==f.locals.len() || stores!=reads || d.kind[d.base[index]+stores]!=2 {
        return "requires one indexed producer and one consumer";
    }
    var next = Builder.new();
    next.lower(function,types);
    crate.reachability.prune(next,types,items);
    let error = apply(next,function.span,types);
    if error!="" { return error; }
    if !crate.puro_proof.equivalent(f,next,8192) { return "could not prove equivalent execution"; }
    return "fused wrapping sum";
}
