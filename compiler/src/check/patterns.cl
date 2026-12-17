// Build the test and projection paths first. A guard and its arm consume the
// same projections but bind distinct locals, with readonly access in guards.
use core.string.String;
use core.option.Option;
use crate.source.Span;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.loader.site;
use crate.expressions.{copy_node,copy_name};
use crate.diagnostic.Diagnostic;
use crate.hir.{Node,copy_place,literal,integer,fail,storage};
use crate.nominals.Registry;
use crate.signatures.generic_count;

fn yes(span: Span): Node {
    var result = Node.new(10,span);
    result.ty = String.new("bool");
    result.bits = 1;
    return result;
}

fn binary(op: str, a: Node, b: Node, span: Span): Node {
    var result = Node.new(14,span);
    result.ty = String.new("bool");
    result.name = String.new(op);
    result.children.push(a);
    result.children.push(b);
    return result;
}

pub class Coverage {
    pub complete: bool;
    cases: Array<bool>;
    new(key: String, table: Registry, items: Array<ModuleDecl>) {
        var cases: Array<bool> = [];
        var count: usize = if key.equals(String.new("bool")) {2} else {0};
        let id = table.find(key);
        let enumeration = id<table.instances.len() && items[table.instances[id].declaration].node_tag==10;
        if enumeration { count = table.instances[id].fields.len(); }
        self.complete = enumeration && count==0;
        while cases.len()<count { cases.push(false); }
        self.cases = cases;
    }

    pub fn record(var self, pattern: SyntaxNode, index: usize, total: bool) {
        if total { self.complete = true; return; }
        if pattern.kind==51 && pattern.children[0].kind==23 {
            self.cases[pattern.children[0].flags as usize] = true;
        } else if index>0 && index<=self.cases.len() { self.cases[index-1] = true; }
        if self.cases.len()==0 { return; }
        var i: usize = 0;
        while i<self.cases.len() {
            if !self.cases[i] { return; }
            i += 1;
        }
        self.complete = true;
    }
}

pub class Plan {
    pub names: Array<SyntaxNode>;
    pub places: Array<Node>;
    pub total: bool;
    pub variant: usize;
    new() {
        let names: Array<SyntaxNode> = [];
        let places: Array<Node> = [];
        self.names = names;
        self.places = places;
        self.total = true;
        self.variant = 0;
    }

    fn product(var self, pattern: SyntaxNode, value: Node, items: Array<ModuleDecl>, table: Registry, var errors: Array<Diagnostic>): Node {
        let array = pattern.kind==41;
        let shape = table.shape(value.ty);
        if shape==table.products.len() || array!=table.products[shape].array {
            return fail(pattern.span,"E0342","pattern shape does not match value type",errors);
        }
        let count = pattern.children.len();
        let length = table.products[shape].length;
        var rest: usize = 0;
        while rest<count && pattern.children[rest].kind!=42 { rest += 1; }
        if (rest==count && count!=length) || (rest<count && count-1>length) {
            return fail(pattern.span,"E0342","wrong number of pattern elements",errors);
        }
        var result = yes(pattern.span);
        var i: usize = 0;
        while i<count && errors.len()==0 {
            if i!=rest {
                let index = if i>rest {length-(count-i)} else {i};
                let field: usize = if array {0} else {index};
                var part = Node.new(if array {26} else {25},pattern.span);
                part.ty = copy_name(table.products[shape].fields[field].name);
                part.children.push(copy_place(value));
                if array {
                    var offset = Node.new(10,pattern.span);
                    offset.ty = String.new("usize");
                    offset.bits = index as u128;
                    part.children.push(offset);
                } else { part.slot = index; }
                let condition = self.test(pattern.children[i],part,items,table,false,errors);
                result = binary("&&",result,condition,pattern.span);
            }
            i += 1;
        }
        return result;
    }

    fn enumeration(var self, pattern: SyntaxNode, value: Node, items: Array<ModuleDecl>, table: Registry, top: bool,
                   var errors: Array<Diagnostic>): Node {
        let id = table.find(value.ty);
        if id==table.instances.len() || pattern.names.len()<2 { return fail(pattern.span,"E0342","unknown enum pattern",errors); }
        let owner = table.instances[id].declaration;
        if items[owner].node_tag!=10 || !items[owner].name.equals(pattern.names[0]) { return fail(pattern.span,"E0342","unknown enum pattern",errors); }
        let first = generic_count(items[owner].nodes);
        var pos = first;
        while pos<items[owner].nodes.len() && !items[owner].nodes[pos].names[0].equals(pattern.names[1]) { pos += 1; }
        if pos==items[owner].nodes.len() { return fail(pattern.span,"E0360","unknown enum variant",errors); }
        let index = pos-first;
        let count = items[owner].nodes[pos].children.len();
        if pattern.kind!=items[owner].nodes[pos].kind+40 || (pattern.kind!=48 && count!=pattern.children.len()) {
            return fail(pattern.span,"E0342","variant pattern shape mismatch",errors);
        }
        var order: Array<usize> = [];
        var i: usize = 0;
        while i<count {
            order.push(if pattern.kind==48 {pattern.children.len()} else {i});
            i += 1;
        }
        if pattern.kind==48 {
            i = 0;
            while i<pattern.children.len() {
                var j: usize = 0;
                while j<count && !items[owner].nodes[pos].names[j+1].equals(pattern.names[i+2]) { j += 1; }
                if j==count { return fail(pattern.span,"E0342","unknown variant field",errors); }
                if order[j]!=pattern.children.len() { return fail(pattern.span,"E0342","duplicate variant pattern field",errors); }
                order[j] = i;
                i += 1;
            }
            if pattern.flags==0 && pattern.children.len()!=count { return fail(pattern.span,"E0342","missing variant pattern fields",errors); }
        }
        let payload = table.field_type(id,value.layout,index);
        let shape = table.shape(payload);
        var result = yes(pattern.span);
        i = 0;
        while i<count && errors.len()==0 {
            var data = Node.new(32,pattern.span);
            data.ty = copy_name(payload);
            data.slot = index;
            data.children.push(copy_place(value));
            var part = Node.new(25,pattern.span);
            part.ty = copy_name(table.products[shape].fields[i].name);
            part.slot = i;
            part.children.push(data);
            let condition = if order[i]==pattern.children.len() {yes(pattern.span)}
                else {self.test(pattern.children[order[i]],crate.modes.load(part,table),items,table,false,errors)};
            result = binary("&&",result,condition,pattern.span);
            i += 1;
        }
        var tag = Node.new(33,pattern.span);
        tag.ty = String.new("u32");
        tag.children.push(copy_place(value));
        var target = Node.new(10,pattern.span);
        target.ty = String.new("u32");
        target.bits = index as u128;
        let equal = binary("==",tag,target,pattern.span);
        if top && self.total { self.variant = index+1; }
        if table.instances[id].fields.len()!=1 { self.total = false; }
        return binary("&&",equal,result,pattern.span);
    }

    pub fn test(var self, pattern: SyntaxNode, value: Node, items: Array<ModuleDecl>, table: Registry, top: bool,
                var errors: Array<Diagnostic>): Node {
        if pattern.kind==28 {
            self.names.push(copy_node(pattern));
            self.places.push(copy_place(value));
            return yes(pattern.span);
        }
        if pattern.kind==29 { return yes(pattern.span); }
        if pattern.kind==51 {
            self.total = false;
            if integer(value.ty)>=12 && !value.ty.equals(String.new("bool")) && !value.ty.equals(String.new("char")) {
                return fail(pattern.span,"E0342","literal pattern requires bool, char or integer",errors);
            }
            var source = copy_node(pattern.children[0]);
            if pattern.flags==1 {
                var negative = crate.captures.named(12,String.new("-"),pattern.span);
                negative.children.push(source);
                source = negative;
            }
            let target = literal(source,value.ty,table.constants,errors);
            return binary("==",copy_place(value),target,pattern.span);
        }
        if pattern.kind==40 || pattern.kind==41 { return self.product(pattern,value,items,table,errors); }
        if pattern.kind>=46 && pattern.kind<=48 { return self.enumeration(pattern,value,items,table,top,errors); }
        return fail(pattern.span,"E0900","this pattern requires nominal types or ownership checking",errors);
    }
}

pub fn readonly(value: Node): bool {
    let k = value.kind;
    if k==5 || k==7 || k==8 || k==9 || k==17 || k==20 || k==21 || k==27 || k==28 || k==35 || (k==18 && value.flags!=1) { return false; }
    var i: usize = 0;
    while i<value.children.len() {
        if !readonly(value.children[i]) { return false; }
        i += 1;
    }
    return true;
}

pub fn arm_storage(var body: Node, first: usize, end: usize) {
    var reverse: Array<Node> = [];
    while body.children.len()>0 {
        match body.children.pop() {
            Option.Some(node)=>{ if node.kind!=4 { reverse.push(node); } },
            Option.None=>{ assert(false); },
        };
    }
    storage(body,first,end);
    while reverse.len()>0 {
        match reverse.pop() {
            Option.Some(node)=>{ body.children.push(node); },
            Option.None=>{ assert(false); },
        };
    }
}

fn reference_binding(pattern: SyntaxNode): bool {
    if pattern.kind==28 { return (pattern.flags & 2)!=0; }
    var i: usize = 0;
    while i<pattern.children.len() {
        if reference_binding(pattern.children[i]) { return true; }
        i += 1;
    }
    return false;
}

pub fn has_reference(expr: SyntaxNode): bool {
    var i: usize = 1;
    while i<expr.children.len() {
        if reference_binding(expr.children[i].children[0]) { return true; }
        i += 1;
    }
    return false;
}

pub fn refutable(pattern: SyntaxNode): bool {
    if pattern.kind==51 || pattern.kind==48 { return true; }
    var i: usize = 0;
    while i<pattern.children.len() {
        if refutable(pattern.children[i]) { return true; }
        i += 1;
    }
    return false;
}
