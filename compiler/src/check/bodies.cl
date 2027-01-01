// Provisional body checking. The signature table is shared read-only across
// the initial queue. Each declaration owns its scope stack and local IDs.
use core.string.String;
use core.option.Option;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.source.Span;
use crate.loader.site;
use crate.diagnostic.{Diagnostic,DiagnosticNote};
use crate.expressions.copy_name;
use crate.hir.{Node,drain,storage,use_local,initialize,integer,integer_name,same,fail,unknown,literal};
use crate.entries.{Entry,Sources};
use crate.specialize.{Queue,Arguments,duplicate};

// A forwarded owner can move to an independent child. Prefer that
// convention if another task operation or an early exit comes first.
// Return 0 for ordinary work, 1 for the candidate wait and 2 for a handoff.
// MIR must still prove the actual wait on every path.
fn task_boundary(node: SyntaxNode, handle: String): usize {
    if node.kind==19 {
        let callee = node.children[0];
        if callee.kind==11 && callee.names[0].equals(String.new("spawn")) { return 2; }
        if callee.kind==18 && (callee.names[0].equals(String.new("join")) || callee.names[0].equals(String.new("cancel"))) {
            let value = callee.children[0];
            if value.kind==11 && value.names[0].equals(handle) { return 1; }
            return 2;
        }
    }
    var i: usize = 0;
    while i<node.children.len() {
        let result = task_boundary(node.children[i],handle);
        if result!=0 { return result; }
        i += 1;
    }
    if node.kind==33 || node.kind==34 || node.kind==35 { return 2; }
    return 0;
}

fn forwarded_wait(source: SyntaxNode, index: usize): bool {
    if index+1>=source.children.len() { return false; }
    let binding = source.children[index];
    let init = binding.children[binding.children.len()-1];
    if binding.children[0].kind!=28 || init.kind!=19 || init.children[0].kind!=11 ||
       !init.children[0].names[0].equals(String.new("spawn")) { return false; }
    var i = index+1;
    while i<source.children.len() {
        let result = task_boundary(source.children[i],binding.children[0].names[0]);
        if result!=0 { return result==1; }
        i += 1;
    }
    return false;
}

fn task_place(value: Node): bool {
    if value.kind==11 || value.kind==12 { return true; }
    return (value.kind==25 || value.kind==31) && task_place(value.children[0]);
}

fn bind_effect(var node: Node, args: Array<Node>) {
    if node.kind==11 || node.kind==12 {
        let actual = args[node.slot-1].children[0];
        node.slot = actual.slot;
        node.kind = actual.kind;
        node.layout = actual.layout;
    }
    var i: usize = 0;
    while i<node.children.len() {
        bind_effect(node.children[i],args);
        i += 1;
    }
}

fn add_effects(var block: Node, effects: Array<Node>, section: usize, args: Array<Node>) {
    if effects.len()==0 { return; }
    // Storage declarations must precede every executable statement.
    var before: Array<Node> = [];
    var first: usize = 0;
    while first<block.children.len() && block.children[first].kind==4 {
        before.push(crate.hir.copy_place(block.children[first]));
        first += 1;
    }
    var i: usize = 0;
    while i<effects.len() {
        let part = effects[i].slot;
        if part==0 || part==section || part==section+1 || part==5 {
            var item = crate.hir.copy_place(effects[i]);
            item.slot = 0;
            bind_effect(item,args);
            if part<=section { before.push(item); }
            else { block.children.push(item); }
        }
        i += 1;
    }
    while first<block.children.len() {
        before.push(crate.hir.copy_place(block.children[first]));
        first += 1;
    }
    block.children = before;
}

fn field_root(value: Node): usize {
    if value.kind==11 { return value.slot; }
    if value.kind==25 { return field_root(value.children[0]); }
    return 18446744073709551615;
}

// A forwarded name can keep its source live even when the source name
// never appears again. This only selects an entry. MIR proves the origin.
fn forwarded_root(value: Node): usize {
    if value.kind==18 || (value.kind==15 && value.flags!=0 && value.children.len()==1) {
        return forwarded_root(value.children[0]);
    }
    return crate.hir.root(value);
}

// A guard must not reach back into either object while arguments
// would be reserved. Scalar arguments can still have ordered effects.
fn independent(value: Node): bool {
    if !crate.io_calls.scalar(value.ty) { return false; }
    if value.kind==10 || value.kind==11 || value.kind==12 { return true; }
    if value.kind!=13 && value.kind!=14 && value.kind!=18 && value.kind!=15 { return false; }
    var i: usize = 0;
    while i<value.children.len() {
        if !independent(value.children[i]) { return false; }
        i += 1;
    }
    return true;
}

// Only distribute choices whose arms are existing names. Any extra
// statement, cleanup or layout conversion stays in the original branch.
fn named_choice(expr: Node, types: crate.nominals.Registry): bool {
    if expr.kind!=19 || expr.children.len()!=3 { return false; }
    let id = types.find(expr.ty);
    if id>=types.instances.len() || !types.instances[id].handle || types.instances[id].ty.copyable ||
       expr.ty.at(0)==36 { return false; }
    var arm: usize = 1;
    while arm<=2 {
        let block = expr.children[arm];
        if block.flags!=0 || block.children.len()!=1 || block.children[0].kind!=6 { return false; }
        let value = block.children[0].children[0];
        if (value.kind!=11 && value.kind!=12) || value.layout!=expr.layout || !value.ty.equals(expr.ty) { return false; }
        arm += 1;
    }
    return true;
}

fn lookup(entries: Array<Entry>, name: String): usize {
    var i: usize = 0;
    while i < entries.len() && !entries[i].name.equals(name) { i += 1; }
    return i;
}

fn unit(source: Span, kind: u8): Node {
    var result = Node.new(kind,source);
    result.ty = String.new("()");
    return result;
}

// Only revisit receiver syntax when an indexed place needs write access.
// The read probe is discarded. The selected place evaluates the index once.
fn indexed(expr: SyntaxNode): bool {
    if expr.kind==18 || expr.kind==15 { return indexed(expr.children[0]); }
    return expr.kind==24;
}

fn numeric(name: String): bool {
    return integer(name)<12 || name.equals(String.new("f32")) || name.equals(String.new("f64"));
}

fn compare(op: String): bool {
    return op.equals(String.new("==")) || op.equals(String.new("!=")) || op.equals(String.new("<")) ||
           op.equals(String.new(">")) || op.equals(String.new("<=")) || op.equals(String.new(">="));
}

// Rust sorts callable source keys lexically by the declaration span
// before comparing the body and signature. Concrete declarations
// have distinct spans. Keep ties in the original encounter order.
fn ordered(sources: Sources, items: Array<ModuleDecl>, entries: Array<Entry>, table: Queue): Array<usize> {
    var ids = sources.ids.copy();
    if ids.len()<2 { return ids; }
    var keys: Array<String> = [];
    var i: usize = 0;
    while i<ids.len() {
        let id = table.resolve_identity(ids[i]);
        let decl = if id<table.first {entries[id].declaration}
            else {table.signatures[ids[i]-table.first].declaration};
        let span = items[decl].nodes[0].span;
        var key = String.new("");
        crate.diagnostic.append_number(key,span.source);
        key.append(")");
        crate.diagnostic.append_number(key,span.start);
        key.append(",");
        crate.diagnostic.append_number(key,span.end);
        keys.push(key);
        i += 1;
    }
    // Sort indices so moving one entry never copies a key.
    var order: Array<usize> = [];
    i = 0;
    while i<ids.len() {
        var j = i;
        order.push(i);
        while j>0 && crate.loader.before(keys[i],keys[order[j-1]]) {
            let old = order[j-1];
            order[j] = old;
            j -= 1;
        }
        order[j] = i;
        i += 1;
    }
    i = 0;
    while i<ids.len() { ids[i] = sources.ids[order[i]]; i += 1; }
    return ids;
}

// A field rooted in (*p) denotes storage, even through parentheses.
fn raw_projection(expr: SyntaxNode): bool {
    if expr.kind==15 || expr.kind==18 { return raw_projection(expr.children[0]); }
    return expr.kind==12 && expr.names[0].equals(String.new("*"));
}

class Checker {
    pub locals: Array<Node>;
    targets: Array<Sources>;
    call_results: Array<Sources>;
    pub outputs: Sources;
    pub uses: crate.hir.Uses;
    pub future: crate.future.Reads;
    pub requests: Array<usize>;
    pub hints: Array<Node>;
    constructed: Array<Node>;
    alias_roots: Array<usize>;
    // Original binding for each compiler-generated field alias.
    installations: Array<usize>;
    retained_inputs: Array<Node>;
    // Each conditional owner lives in the scope of its binding.
    lifted: Array<usize>;
    pub lexical: String;
    bound: Array<usize>;
    promotions: Array<usize>;
    pub promoted: Array<usize>;
    readonly: Array<bool>;
    unsafe_depth: usize;
    deferred: Span;
    waits_for_input: bool;
    loops: usize;
    pub result: String;
    pub result_layout: usize;
    new(result: String) {
        let locals: Array<Node> = [];
        let bound: Array<usize> = [];
        let readonly: Array<bool> = [];
        self.locals = locals;
        let targets: Array<Sources> = [];
        self.targets = targets;
        let call_results: Array<Sources> = [];
        self.call_results = call_results;
        self.outputs = Sources.new();
        self.uses = crate.hir.Uses.new();
        self.future = crate.future.Reads.new();
        let requests: Array<usize> = [];
        self.requests = requests;
        let hints: Array<Node> = [];
        let constructed: Array<Node> = [];
        self.hints = hints;
        self.constructed = constructed;
        let alias_roots: Array<usize> = [];
        self.alias_roots = alias_roots;
        let installations: Array<usize> = [];
        self.installations = installations;
        let lifted: Array<usize> = [];
        self.lifted = lifted;
        let inputs: Array<Node> = [];
        self.retained_inputs = inputs;
        self.lexical = String.new("");
        self.bound = bound;
        let promotions: Array<usize> = [];
        let promoted: Array<usize> = [];
        self.promotions = promotions;
        self.promoted = promoted;
        self.readonly = readonly;
        self.unsafe_depth = 0;
        self.deferred = Span.new(18446744073709551615,0,0);
        self.waits_for_input = false;
        self.loops = 0;
        self.result = copy_name(result);
        self.result_layout = 0;
    }

    fn local(var self, name: String, ty: String, flags: u8, span: Span, parameter: usize, bind: bool, readonly: bool): usize {
        let id = self.locals.len();
        var local = Node.new(2,span);
        local.name = copy_name(name);
        local.ty = copy_name(ty);
        local.flags = flags;
        local.slot = parameter;
        self.locals.push(local);
        self.targets.push(Sources.new());
        self.readonly.push(readonly);
        self.alias_roots.push(id);
        self.installations.push(id);
        self.lifted.push(id);
        if bind { self.bound.push(id); }
        return id;
    }

    fn field_needed(self, local: usize, span: Span): bool {
        if local>=self.locals.len() { return false; }
        if self.future.needed(span) && (self.loops==0 || self.uses.later(self.locals[local].name,span)) { return true; }
        return self.observed(local,span);
    }

    fn observed(self, local: usize, span: Span): bool {
        var i: usize = 0;
        while i<self.bound.len() {
            let id = self.bound[i];
            if id!=local && self.alias_roots[id]==local && self.uses.later(self.locals[id].name,span) { return true; }
            i += 1;
        }
        return false;
    }

    fn find(self, name: String): usize {
        var i = self.bound.len();
        while i>0 {
            i -= 1;
            let id = self.bound[i];
            if self.locals[id].name.equals(name) { return id; }
        }
        return self.locals.len();
    }

    fn pattern(var self, pattern: SyntaxNode, value: Node, mode: u8, change: bool, readonly: bool, scope: usize,
               span: Span, types: crate.nominals.Registry, var output: Array<Node>, var errors: Array<Diagnostic>) {
        if errors.len()!=0 || pattern.kind==29 { return; }
        if pattern.kind==28 {
            var j = scope;
            while j < self.bound.len() {
                if self.locals[self.bound[j]].name.equals(pattern.names[0]) {
                    errors.push(Diagnostic.new("E0301",String.new("duplicate binding in pattern"),site(pattern.span)));
                    return;
                }
                j += 1;
            }
            let flags: u8 = if change || (pattern.flags & 1)!=0 {mode | 4} else {mode};
            let id = self.local(pattern.names[0],value.ty,flags,pattern.span,0,true,readonly);
            self.locals[id].layout = value.layout;
            if types.callable_index(value.ty)<types.callables.len() {
                var sources = self.sources(value);
                var h: usize = 0;
                while h<self.hints.len() {
                    let rule = self.hints[h];
                    if rule.kind==4 && rule.span.source==pattern.span.source &&
                       rule.span.start==pattern.span.start && rule.span.end==pattern.span.end {
                        sources.add(rule.slot);
                    }
                    h += 1;
                }
                self.targets[id] = sources;
            }
            if mode==0 && types.copies_storage(value.ty) {
                var taken = Node.new(29,value.span);
                taken.ty = copy_name(value.ty);
                taken.children.push(value);
                output.push(initialize(id,taken,span));
            } else if mode==0 { output.push(initialize(id,value,span)); }
            else {
                var bind = unit(pattern.span,17);
                bind.slot = id;
                bind.children.push(value);
                var statement = Node.new(6,span);
                statement.children.push(bind);
                output.push(statement);
            }
            return;
        }
        let array = pattern.kind==41;
        let shape = types.shape(value.ty);
        if !array && pattern.kind==40 && pattern.children.len()==0 && value.ty.equals(String.new("()")) { return; }
        if (!array && pattern.kind!=40) || shape==types.products.len() || types.products[shape].array!=array {
            errors.push(Diagnostic.new("E0342",String.new("pattern shape does not match value type"),site(pattern.span)));
            return;
        }
        let length = types.products[shape].length;
        let count = pattern.children.len();
        var rest: usize = 0;
        while rest<count && pattern.children[rest].kind!=42 { rest += 1; }
        if (rest==count && length!=count) || (rest<count && count-1>length) {
            errors.push(Diagnostic.new("E0342",String.new("wrong number of pattern elements"),site(pattern.span)));
            return;
        }
        var i: usize = 0;
        while i<count && errors.len()==0 {
            if i!=rest {
                let index = if i>rest {length-(count-i)} else {i};
                var part = Node.new(if array {26} else {25},pattern.span);
                let field: usize = if array {0} else {index};
                part.ty = copy_name(types.products[shape].fields[field].name);
                part.children.push(crate.hir.copy_place(value));
                if array {
                    var offset = Node.new(10,pattern.span);
                    offset.ty = String.new("usize");
                    offset.bits = index as u128;
                    part.children.push(offset);
                } else { part.slot = index; }
                self.pattern(pattern.children[i],part,mode,change,readonly,scope,span,types,output,errors);
            }
            i += 1;
        }
    }

    // The local body can discover that one element of a mutable product
    // stores a view. Rebuild the product from declaration indices because
    // speculative type IDs do not survive a local retry.
    fn parameter_type(self, key: String, index: usize, span: Span, var types: crate.nominals.Registry,
                      var errors: Array<Diagnostic>): String {
        var result = copy_name(key);
        var h: usize = 0;
        while h<self.hints.len() {
            let rule = self.hints[h];
            if rule.kind==2 && rule.parameter==index {
                let id = types.shape(result);
                let array = types.products[id].array;
                let count = types.products[id].length;
                var fields: Array<crate.value_types.ValueType> = [];
                var j: usize = 0;
                while j<types.products[id].fields.len() {
                    let field = types.products[id].fields[j].duplicate();
                    if j==rule.slot && types.referent(field.name)==types.descriptors.len() {
                        var local = Node.new(11,span);
                        local.ty = copy_name(field.name);
                        let descriptor = crate.modes.store(local,types);
                        fields.push(types.canonical(descriptor.ty,span,errors));
                    } else { fields.push(field); }
                    j += 1;
                }
                let physical = if array {types.array(fields[0],count,span,errors)} else {types.tuple(fields,span,errors)};
                result = copy_name(physical.name);
            }
            h += 1;
        }
        return result;
    }

    pub fn parameters(var self, f: SyntaxNode, entry: Entry, span: Span, var types: crate.nominals.Registry,
                      var prelude: Array<Node>, var errors: Array<Diagnostic>) {
        var i: usize = 0;
        while i+1 < entry.types.len() && errors.len()==0 {
            let mode = entry.modes[i];
            let change = (f.children[i].flags & 1)!=0;
            let physical = self.parameter_type(entry.types[i].name,i+1,f.children[i].span,types,errors);
            if errors.len()!=0 { return; }
            let root = self.local(String.new("<parameter>"),physical,mode,f.children[i].span,i+1,false,false);
            if i<entry.layouts.len() { self.locals[root].layout = entry.layouts[i]; }
            var h: usize = 0;
            while h<self.hints.len() {
                if self.hints[h].kind==3 && self.hints[h].parameter==i+1 {
                    let layout = types.combine(self.locals[root].layout,self.hints[h].layout);
                    self.locals[root].layout = layout;
                }
                h += 1;
            }
            if i<entry.targets.len() { self.targets[root] = entry.targets[i].duplicate(); }
            let value = use_local(self.locals,root,f.children[i].span);
            self.pattern(f.children[i].children[0],value,mode,change,!change,0,span,types,prelude,errors);
            if self.locals.len()==root+2 { self.locals[root+1].parameter = i+1; }
            i += 1;
        }
    }

    fn known(self, expr: SyntaxNode, items: Array<ModuleDecl>, entries: Array<Entry>, types: crate.nominals.Registry): String {
        if expr.kind==11 {
            let id = self.find(expr.names[0]);
            if id < self.locals.len() { return copy_name(self.locals[id].ty); }
            let value = types.constants.find(expr.names[0]);
            if value.error==0 && value.ty==12 { return String.new("bool"); }
            if value.error==0 { return integer_name(value.ty); }
            let receiver = self.find(String.new("this"));
            if receiver<self.locals.len() {
                let owner = types.find(self.locals[receiver].ty);
                if owner<types.instances.len() {
                    let decl = types.instances[owner].declaration;
                    var j = crate.signatures.generic_count(items[decl].nodes);
                    var field: usize = 0;
                    while j<items[decl].nodes.len() {
                        if items[decl].nodes[j].kind==54 {
                            if items[decl].nodes[j].names[0].equals(expr.names[0]) { return copy_name(types.instances[owner].fields[field].name); }
                            field += 1;
                        }
                        j += 1;
                    }
                }
            }
        } else if expr.kind==12 || expr.kind==15 {
            let child = self.known(expr.children[0],items,entries,types);
            if expr.kind==12 {
                if expr.names[0].equals(String.new("*")) && crate.io_calls.pointer(child) { return crate.io_calls.element(child); }
                if expr.names[0].equals(String.new("&")) || expr.names[0].equals(String.new("&var")) { return String.new(""); }
            }
            return child;
        }
        else if expr.kind==18 || expr.kind==24 {
            let base = self.known(expr.children[0],items,entries,types);
            let shape = types.shape(base);
            if shape<types.products.len() {
                let field: usize = if expr.kind==24 {0} else {crate.hir.field_number(expr.names[0])};
                if field<types.products[shape].fields.len() { return copy_name(types.products[shape].fields[field].name); }
            }
            let id = types.find(base);
            if id<types.instances.len() {
                let owner = types.instances[id].declaration;
                if expr.kind==24 {
                    if items[owner].name.equals(String.new("$core_vec")) && types.instances[id].arguments.len()==1 {
                        return crate.poly_types.name_of(types.instances[id].arguments[0]);
                    }
                } else {
                    var i = crate.signatures.generic_count(items[owner].nodes);
                    var field: usize = 0;
                    while i<items[owner].nodes.len() {
                        if items[owner].nodes[i].kind==54 {
                            if items[owner].nodes[i].names[0].equals(expr.names[0]) { return copy_name(types.instances[id].fields[field].name); }
                            field += 1;
                        }
                        i += 1;
                    }
                }
            }
        }
        else if expr.kind==56 { return crate.poly_types.name_of(expr.children[0]); }
        else if expr.kind==21 { return String.new("str"); }
        else if expr.kind==19 && expr.children[0].kind==11 {
            let id = lookup(entries,expr.children[0].names[0]);
            if id < entries.len() && !entries[id].template { return copy_name(entries[id].types[entries[id].types.len()-1].name); }
        } else if expr.kind==19 && expr.children[0].kind==18 {
            let base = self.known(expr.children[0].children[0],items,entries,types);
            let owner = types.find(base);
            if owner<types.instances.len() {
                let decl = types.instances[owner].declaration;
                let name = crate.environment.qualified(items[decl].name,expr.children[0].names[0]);
                let id = lookup(entries,name);
                if id<entries.len() && !entries[id].template { return copy_name(entries[id].types[entries[id].types.len()-1].name); }
            }
        } else if expr.kind==25 && expr.children[1].kind==1 { return copy_name(expr.children[1].names[0]); }
        return String.new("");
    }

    fn equality_operand(var self, value: Node, span: Span, var block: Node): Node {
        if value.kind==11 || value.kind==12 { return value; }
        let id = self.local(String.new("<equality operand>"),value.ty,0,span,0,false,false);
        block.children.push(initialize(id,value,span));
        return use_local(self.locals,id,span);
    }

    fn binary(var self, expr: SyntaxNode, hint: String, items: Array<ModuleDecl>, entries: Array<Entry>,
              var table: Queue, var errors: Array<Diagnostic>): Node {
        var result = Node.new(14,expr.span);
        result.name = copy_name(expr.names[0]);
        let comparison = compare(result.name);
        let logical = result.name.equals(String.new("&&")) || result.name.equals(String.new("||"));
        let shift = result.name.equals(String.new("<<")) || result.name.equals(String.new(">>"));
        let bitwise = result.name.equals(String.new("&")) || result.name.equals(String.new("|")) || result.name.equals(String.new("^"));
        var expected = if logical { String.new("bool") } else if comparison { String.new("") } else { copy_name(hint) };
        let offset = result.name.equals(String.new("+")) || result.name.equals(String.new("-"));
        if !shift && expected.len()==0 {
            expected = self.known(expr.children[1],items,entries,table.types);
            // An offset describes a count, never the type of the pointer.
            if offset && self.unsafe_depth!=0 && expected.equals(String.new("usize")) && expr.children[0].kind!=10 {
                expected = String.new("");
            }
        }
        let left = self.expression(expr.children[0],expected,true,items,entries,table,errors);
        if errors.len()!=0 { return result; }
        if crate.io_calls.pointer(left.ty) || crate.io_calls.callback(left.ty) {
            if self.unsafe_depth==0 { return fail(expr.span,"E0500","pointer operations require unsafe* { ... }",errors); }
            if offset && crate.io_calls.pointer(left.ty) && table.types.memory_type(crate.io_calls.element(left.ty),items) {
                result.ty = copy_name(left.ty);
                result.name = if result.name.equals(String.new("+")) {String.new("raw_add")} else {String.new("raw_sub")};
                result.children.push(left);
                result.children.push(self.expression(expr.children[1],String.new("usize"),true,items,entries,table,errors));
                return result;
            }
            if result.name.equals(String.new("==")) || result.name.equals(String.new("!=")) {
                result.ty = String.new("bool");
                let right = self.expression(expr.children[1],left.ty,true,items,entries,table,errors);
                result.children.push(left);
                result.children.push(right);
                return result;
            }
            return fail(expr.span,"E0503","expected a scalar pointer offset or pointer equality",errors);
        }
        let other = if shift { String.new("") } else { copy_name(left.ty) };
        let right = self.expression(expr.children[1],other,true,items,entries,table,errors);
        if errors.len()!=0 { return result; }
        let identity = result.name.equals(String.new("==")) || result.name.equals(String.new("!="));
        if left.ty.equals(String.new("str")) && identity {
            var block = Node.new(3,expr.span);
            block.ty = String.new("bool");
            let lhs = self.equality_operand(left,expr.span,block);
            let rhs = self.equality_operand(right,expr.span,block);
            var value = Node.new(14,lhs.span);
            value.name = String.new("str_equal");
            value.ty = String.new("bool");
            value.children.push(lhs);
            value.children.push(rhs);
            if result.name.equals(String.new("!=")) {
                var negate = Node.new(13,expr.span);
                negate.ty = String.new("bool");
                negate.name = String.new("!");
                negate.children.push(value);
                value = negate;
            }
            if block.children.len()==0 { return value; }
            var statement = Node.new(6,expr.span);
            statement.children.push(value);
            block.children.push(statement);
            result.kind = 16;
            result.name = String.new("");
            result.ty = String.new("bool");
            result.children.push(block);
            return result;
        }
        if left.ty.equals(String.new("str")) && result.name.equals(String.new("+")) {
            if left.kind==10 && right.kind==10 {
                result.kind = 10;
                result.name = copy_name(left.name);
                result.name.append_string(right.name);
                result.ty = String.new("str");
                return result;
            }
            if (left.kind==10 && left.name.len()==0) || (right.kind==10 && right.name.len()==0) {
                var value = if left.kind==10 { crate.hir.copy_place(right) } else { crate.hir.copy_place(left) };
                value.span = site(expr.span);
                return value;
            }
            result.name = String.new("str_join");
            result.ty = String.new("str");
            result.children.push(left);
            result.children.push(right);
            return result;
        }
        if identity {
            let id = table.types.find(left.ty);
            if id < table.types.instances.len() {
                let kind = items[table.types.instances[id].declaration].node_tag;
                if kind==14 || kind==15 {
                    var value = Node.new(34,expr.span);
                    value.ty = String.new("bool");
                    value.children.push(left);
                    value.children.push(right);
                    if result.name.equals(String.new("==")) { return value; }
                    result.kind = 13;
                    result.ty = String.new("bool");
                    result.name = String.new("!");
                    result.children.push(value);
                    return result;
                }
            }
        }
        let valid = if logical { left.ty.equals(String.new("bool")) }
            else if shift || bitwise { integer(left.ty)<12 && integer(right.ty)<12 }
            else if comparison { numeric(left.ty) || left.ty.equals(String.new("bool")) || left.ty.equals(String.new("char")) }
            else { numeric(left.ty) };
        if !valid { return fail(expr.span,"E0311","binary operator is not available for these types",errors); }
        result.ty = if comparison || logical { String.new("bool") } else { copy_name(left.ty) };
        result.children.push(left);
        result.children.push(right);
        return result;
    }

    // The resolver supplies private intrinsic names only inside the bundled
    // library. Raw operations also require an explicit protected block.
    fn primitive(var self, expr: SyntaxNode, name: String, ty: SyntaxNode, items: Array<ModuleDecl>,
                 entries: Array<Entry>, var table: Queue, var errors: Array<Diagnostic>): Node {
        if name.equals(String.new("$intrinsic.bounds_index")) {
            if expr.children.len()!=3 { return fail(expr.span,"E0313","index check requires index and length",errors); }
            var bound = Node.new(14,expr.span);
            bound.name = String.new("checked_index");
            bound.ty = String.new("usize");
            bound.children.push(self.expression(expr.children[0],bound.ty,true,items,entries,table,errors));
            bound.children.push(self.expression(expr.children[1],bound.ty,true,items,entries,table,errors));
            return bound;
        }
        let element = table.types.resolve(items,ty,0,errors);
        if errors.len()!=0 { return Node.new(0,expr.span); }
        let size = name.equals(String.new("$intrinsic.layout_size"));
        if size || name.equals(String.new("$intrinsic.layout_align")) {
            if expr.children.len()!=1 { return fail(expr.span,"E0313","layout query takes no values",errors); }
            var result = Node.new(10,expr.span);
            result.ty = String.new("usize");
            result.bits = if size {element.size as u128} else {element.align as u128};
            return result;
        }
        if self.unsafe_depth==0 { return fail(expr.span,"E0500","raw operation requires an explicit unsafe block (unsafe* { ... })",errors); }
        let view = name.equals(String.new("$intrinsic.heap_view")) || name.equals(String.new("$intrinsic.heap_view_mut"));
        let allocate = name.equals(String.new("$intrinsic.heap_allocate"));
        let initialize = name.equals(String.new("$intrinsic.heap_initialize"));
        let replace = name.equals(String.new("$intrinsic.heap_replace"));
        let take = name.equals(String.new("$intrinsic.heap_take"));
        let move_slots = name.equals(String.new("$intrinsic.heap_move_slots"));
        let range = name.equals(String.new("$intrinsic.heap_drop_range")) || name.equals(String.new("$intrinsic.heap_check_range"));
        let pair = name.equals(String.new("$intrinsic.heap_release")) || name.equals(String.new("$intrinsic.heap_adopt")) ||
                   name.equals(String.new("$intrinsic.heap_drop"));
        if !view && !allocate && !initialize && !replace && !take && !move_slots && !range && !pair {
            return unknown(expr.span,"unknown function '",name,errors);
        }
        let count: usize = if allocate {1} else if move_slots {7} else if range {4} else if initialize || replace {3} else {2};
        if expr.children.len()!=count+1 { return fail(expr.span,"E0313","intrinsic arity mismatch",errors); }
        let pointer = crate.poly_types.prefixed("*true",element.name);
        var result = unit(expr.span,13);
        result.name = String.new("storage_");
        var j: usize = 16;
        while j<name.len() {
            crate.diagnostic.append_scalar(result.name,name.at(j) as u32);
            j += 1;
        }
        if view || replace || take { result.ty = copy_name(element.name); }
        if allocate {
            result.ty = copy_name(pointer);
            result.children.push(self.expression(expr.children[0],String.new("usize"),true,items,entries,table,errors));
            return result;
        }
        var tuple = Node.new(23,expr.span);
        tuple.ty = String.new("(");
        var i: usize = 0;
        while i<count && errors.len()==0 {
            let expected = if view && i==0 { String.new("") } else if i==0 || (move_slots && i==3) { copy_name(pointer) }
                else if (initialize || replace) && i==2 { copy_name(element.name) } else { String.new("usize") };
            let value = self.expression(expr.children[i],expected,true,items,entries,table,errors);
            if i>0 { tuple.ty.append(","); }
            tuple.ty.append_string(value.ty);
            tuple.children.push(value);
            i += 1;
        }
        tuple.ty.append(")");
        result.children.push(tuple);
        return result;
    }

    fn cell(var self, expr: SyntaxNode, name: String, hint: String, items: Array<ModuleDecl>, entries: Array<Entry>,
            var table: Queue, var errors: Array<Diagnostic>): Node {
        if name.equals(String.new("$shared_pure")) {
            if expr.children.len()!=2 { return fail(expr.span,"E0318","invalid shared call",errors); }
            let value = self.expression(expr.children[1],hint,true,items,entries,table,errors);
            if errors.len()!=0 { return value; }
            if value.kind!=15 { return fail(expr.span,"E0318","shared requires a direct pure function",errors); }
            if !table.auditing {
                table.callbacks.push(value.slot);
                table.sites.push(site(expr.span));
            }
            return value;
        }
        let key = crate.shared_calls.key(name);
        let arity: usize = if key.len()!=0 || name.equals(String.new("$shared_load")) {2} else {4};
        if expr.children.len()!=arity { return fail(expr.span,"E0318","invalid shared call",errors); }
        var result = Node.new(13,expr.span);
        if key.len()!=0 {
            let ty = crate.shared_calls.payload(key,expr.span,table.types,errors);
            if errors.len()!=0 { return result; }
            result.name = String.new("shared_new");
            result.ty = copy_name(key);
            result.children.push(self.expression(expr.children[1],ty,true,items,entries,table,errors));
            return result;
        }
        let cell = self.expression(expr.children[1],String.new(""),true,items,entries,table,errors);
        if errors.len()!=0 { return result; }
        let ty = crate.shared_calls.payload(cell.ty,expr.span,table.types,errors);
        if errors.len()!=0 { return result; }
        result.children.push(cell);
        if name.equals(String.new("$shared_load")) {
            result.ty = copy_name(ty);
            result.name = String.new("shared_load");
        } else {
            let pair_span = expr.span.synthetic(26); var pair = Node.new(23,pair_span);
            var fields: Array<crate.value_types.ValueType> = [];
            var i: usize = 2;
            while i<4 && errors.len()==0 {
                fields.push(table.types.canonical(ty,expr.span,errors));
                pair.children.push(self.expression(expr.children[i],ty,true,items,entries,table,errors));
                i += 1;
            }
            if errors.len()!=0 { return result; }
            let resolved = table.types.tuple(fields,expr.span,errors);
            pair.ty = copy_name(resolved.name);
            result.kind = 14;
            result.name = String.new("shared_commit");
            result.ty = String.new("bool");
            result.children.push(pair);
        }
        return result;
    }

    fn suspend(var self, expr: SyntaxNode, name: String, items: Array<ModuleDecl>, entries: Array<Entry>,
               var table: Queue, var errors: Array<Diagnostic>): Node {
        if name.equals(String.new("spawn")) {
            if expr.kind==50 || expr.children.len()!=2 || (expr.children[1].kind!=19 && expr.children[1].kind!=50) {
                return fail(expr.span,"E0313","spawn requires one deferred direct call",errors);
            }
            let old = site(self.deferred);
            self.deferred = site(expr.children[1].span);
            let call = self.expression(expr.children[1],String.new(""),true,items,entries,table,errors);
            self.deferred = old;
            if errors.len()!=0 { return call; }
            if call.kind!=15 { return fail(expr.span,"E0950","spawn requires a direct owned-value call",errors); }
            let ty = table.types.canonical(call.ty,expr.span,errors);
            var valid = ty.payload;
            var arguments = unit(expr.span,23);
            var fields: Array<crate.value_types.ValueType> = [];
            var i: usize = 0;
            while i<call.children.len() && errors.len()==0 {
                let value = call.children[i];
                let field = table.types.canonical(value.ty,value.span,errors);
                var seen: Array<usize> = [];
                if value.kind==18 {
                    let owner = table.types.find(value.ty);
                    let place = value.children[0];
                    let named = task_place(place);
                    if !named || owner>=table.types.instances.len() ||
                       !table.types.instances[owner].handle || field.copyable { valid = false; }
                }
                if !crate.shared_calls.transferable(value.ty,table.types,seen) { valid = false; }
                fields.push(field);
                arguments.children.push(crate.hir.copy_place(value));
                i += 1;
            }
            if !valid { return fail(expr.span,"E0950","spawn requires transferable values and a plain-data result",errors); }
            if fields.len()!=0 {
                let tuple = table.types.tuple(fields,expr.span,errors);
                arguments.ty = copy_name(tuple.name);
            }
            var entry = Node.new(10,expr.span);
            entry.ty = String.new("usize");
            entry.bits = call.slot as u128;
            let handle = table.types.handle(call.ty);
            var result = Node.new(14,expr.span);
            result.ty = copy_name(handle.name);
            result.name = String.new("task_spawn");
            result.children.push(entry);
            result.children.push(arguments);
            return result;
        }
        let delay = name.equals(String.new("sleep_millis"));
        let required: usize = if delay {2} else {1};
        if expr.kind==50 || expr.children.len()!=required { return fail(expr.span,"E0313","invalid task intrinsic arguments",errors); }
        var result = unit(expr.span,13);
        result.name = if delay {String.new("task_sleep")} else {String.new("task_yield")};
        if delay { result.children.push(self.expression(expr.children[1],String.new("u64"),true,items,entries,table,errors)); }
        else { result.children.push(unit(expr.span,10)); }
        return result;
    }

    fn request(var self, expr: SyntaxNode, op: String, items: Array<ModuleDecl>, entries: Array<Entry>,
               var table: Queue, var errors: Array<Diagnostic>): Node {
        if self.unsafe_depth==0 { return fail(expr.span,"E0500","raw operation requires an explicit unsafe block (unsafe* { ... })",errors); }
        let accept = op.equals(String.new("tcp_accept"));
        let listen = op.equals(String.new("tcp_listen"));
        let address = listen || op.equals(String.new("tcp_connect"));
        let file = op.equals(String.new("file_read_block")) || op.equals(String.new("file_write_block"));
        let write = op.equals(String.new("file_write_block")) || op.equals(String.new("socket_write_block"));
        let count: usize = if accept {1} else if write && file {5} else if write {4} else {2};
        if expr.kind!=19 || expr.children.len()!=count+1 {
            let message = if address || accept {"invalid TCP request arguments"}
                else if file && write {"file write requires a descriptor, offset, buffer, start and count"}
                else if write {"socket send requires a descriptor, buffer, start and count"}
                else if file {"file read requires a descriptor and offset"}
                else {"socket receive requires a descriptor and count"};
            return fail(expr.span,"E0313",message,errors);
        }
        var result = Node.new(if accept {13} else {14},expr.span);
        result.name = copy_name(op);
        result.ty = String.new("i32");
        let byte = table.types.canonical(String.new("u8"),expr.span,errors);
        let buffer = table.types.array(byte,if address {4} else {4096},expr.span,errors);
        let first = if address {copy_name(buffer.name)} else {String.new("i32")};
        result.children.push(self.expression(expr.children[1],first,true,items,entries,table,errors));
        if errors.len()!=0 || accept { return result; }
        var fields: Array<crate.value_types.ValueType> = [];
        if write {
            var tuple = Node.new(23,expr.span);
            var i: usize = 2;
            while i<=count && errors.len()==0 {
                let key = if file && i==2 {String.new("u64")} else if i==count-2 {copy_name(buffer.name)} else {String.new("usize")};
                fields.push(table.types.canonical(key,expr.span,errors));
                tuple.children.push(self.expression(expr.children[i],key,true,items,entries,table,errors));
                i += 1;
            }
            if errors.len()!=0 { return result; }
            let ty = table.types.tuple(fields,expr.span,errors);
            tuple.ty = copy_name(ty.name);
            result.children.push(tuple);
        } else {
            let second = if address {String.new("u16")} else if file {String.new("u64")} else {String.new("usize")};
            result.children.push(self.expression(expr.children[2],second,true,items,entries,table,errors));
            if errors.len()!=0 || (address && !listen) { return result; }
            fields.push(table.types.canonical(String.new("i32"),expr.span,errors));
            if listen { fields.push(table.types.canonical(String.new("u16"),expr.span,errors)); }
            else { fields.push(buffer.duplicate()); }
            let ty = table.types.tuple(fields,expr.span,errors);
            result.ty = copy_name(ty.name);
        }
        return result;
    }

    fn atomic_call(var self, expr: SyntaxNode, name: String, count: usize, items: Array<ModuleDecl>,
                   entries: Array<Entry>, var table: Queue, var errors: Array<Diagnostic>): Node {
        if self.unsafe_depth==0 { return fail(expr.span,"E0500","atomic operations require unsafe* { ... }",errors); }
        let orders: usize = if count==3 {2} else {1};
        if expr.kind!=19 || expr.children.len()!=1+count+orders {
            return fail(expr.span,"E0313","wrong number of atomic arguments",errors);
        }
        let first = crate.atomics.order(expr.children[count+1]);
        let second = if count==3 {crate.atomics.order(expr.children[count+2])} else {0};
        if !crate.atomics.valid(name,first+8*second) {
            return fail(expr.children[count+1].span,"E0508","invalid atomic memory order or order pair, expected permitted string literals",errors);
        }
        var result = unit(expr.span,39);
        result.name = copy_name(name);
        result.slot = first+8*second;
        if count==0 { return result; }
        let ptr = self.expression(expr.children[1],String.new(""),true,items,entries,table,errors);
        if errors.len()!=0 { return result; }
        if !crate.io_calls.pointer(ptr.ty) || !crate.atomics.word(crate.io_calls.element(ptr.ty)) {
            return fail(ptr.span,"E0509","atomic access requires a pointer to a 32-bit or 64-bit integer",errors);
        }
        if count>1 && !crate.io_calls.writable(ptr.ty) {
            return fail(ptr.span,"E0503","atomic update requires a writable pointer",errors);
        }
        let word = crate.io_calls.element(ptr.ty);
        if !name.equals(String.new("atomic_store")) { result.ty = copy_name(word); }
        result.children.push(ptr);
        var i: usize = 2;
        while i<=count && errors.len()==0 {
            result.children.push(self.expression(expr.children[i],word,true,items,entries,table,errors));
            i += 1;
        }
        return result;
    }

    fn builtin(var self, expr: SyntaxNode, callee: SyntaxNode, items: Array<ModuleDecl>, entries: Array<Entry>,
               var table: Queue, var errors: Array<Diagnostic>): Node {
        let name = copy_name(callee.names[0]);
        if (name.equals(String.new("spawn")) || name.equals(String.new("yield_now")) || name.equals(String.new("__yield_now")) || name.equals(String.new("sleep_millis"))) &&
           self.find(name)==self.locals.len() { return self.suspend(expr,name,items,entries,table,errors); }
        let operand_count = crate.atomics.operands(name);
        if operand_count<=3 { return self.atomic_call(expr,name,operand_count,items,entries,table,errors); }
        let op = crate.io_calls.operation(name);
        if op.len()!=0 { return self.request(expr,op,items,entries,table,errors); }
        if name.equals(String.new("same_identity")) && self.find(name)==self.locals.len() {
            if expr.kind!=19 || expr.children.len()!=3 {
                return fail(expr.span,"E0313","same_identity requires two class operands",errors);
            }
            var identity = Node.new(34,expr.span);
            identity.ty = String.new("bool");
            var i: usize = 1;
            while i<3 && errors.len()==0 {
                identity.children.push(self.expression(expr.children[i],String.new(""),true,items,entries,table,errors));
                i += 1;
            }
            if errors.len()!=0 { return identity; }
            i = 0;
            while i<2 {
                let id = table.types.find(identity.children[i].ty);
                if id==table.types.instances.len() || !table.types.instances[id].handle {
                    return fail(expr.span,"E0311","same_identity requires class operands",errors);
                }
                i += 1;
            }
            return identity;
        }
        let assertion = name.equals(String.new("assert"));
        let output = name.equals(String.new("print")) || name.equals(String.new("println"));
        let at = name.equals(String.new("str_byte_at"));
        let size = name.equals(String.new("str_byte_len"));
        let scalar = name.equals(String.new("unicode_scalar_or_replacement"));
        let write = name.equals(String.new("write_byte"));
        if !assertion && !output && !at && !size && !scalar && !write {
            if expr.kind==50 { return fail(expr.span,"E0370","function has no generic parameters",errors); }
            return unknown(callee.span,"unknown function '",name,errors);
        }
        let count: usize = if at {3} else {2};
        if expr.kind!=19 || expr.children.len()!=count {
            let message = if assertion || output { "print, println and assert take exactly one argument and no type arguments" }
                else { "invalid text primitive arguments" };
            return fail(expr.span,"E0313",message,errors);
        }
        let expected = if assertion { String.new("bool") } else if output {String.new("")}
            else if write {String.new("u8")} else if scalar {String.new("u32")} else {String.new("str")};
        let value = self.expression(expr.children[1],expected,true,items,entries,table,errors);
        if errors.len()!=0 { return Node.new(0,expr.span); }
        if output && !numeric(value.ty) && !value.ty.equals(String.new("bool")) &&
            !value.ty.equals(String.new("char")) && !value.ty.equals(String.new("str")) {
            return fail(expr.span,"E0312","output requires a string or scalar value",errors);
        }
        var result = unit(expr.span,if at {14} else {13});
        result.name = if output {crate.poly_types.prefixed("io_",name)} else {copy_name(name)};
        result.children.push(value);
        if size { result.ty = String.new("usize"); }
        if scalar { result.ty = String.new("char"); }
        if at {
            result.ty = String.new("u8");
            result.children.push(self.expression(expr.children[2],String.new("usize"),true,items,entries,table,errors));
        }
        return result;
    }

    fn text_method(var self, expr: SyntaxNode, member: SyntaxNode, items: Array<ModuleDecl>, entries: Array<Entry>,
                   var table: Queue, var errors: Array<Diagnostic>): Node {
        let name = copy_name(member.names[0]);
        let size = name.equals(String.new("len"));
        let empty = name.equals(String.new("is_empty"));
        let copy = name.equals(String.new("copy"));
        let slice = name.equals(String.new("slice"));
        let at = name.equals(String.new("at")) || name.equals(String.new("byte_at"));
        let prefix = name.equals(String.new("starts_with"));
        let suffix = name.equals(String.new("ends_with"));
        if !size && !empty && !copy && !slice && !at && !prefix && !suffix {
            return fail(member.span,"E0900","unknown string operation",errors);
        }
        let arity: usize = if size || empty || copy {0} else if slice {2} else {1};
        if expr.children.len()!=arity+1 {
            var message = crate.poly_types.prefixed("string.",name);
            message.append(" requires ");
            crate.diagnostic.append_number(message,arity);
            message.append(" arguments");
            errors.push(Diagnostic.new("E0313",message,site(expr.span)));
            return Node.new(0,expr.span);
        }
        let value = self.expression(member.children[0],String.new("str"),true,items,entries,table,errors);
        if copy { return value; }
        var result = Node.new(if size {13} else {14},expr.span);
        result.ty = if size {String.new("usize")} else if at {String.new("u8")} else if slice {String.new("str")} else {String.new("bool")};
        result.name = if size {String.new("str_byte_len")} else if at {String.new("str_byte_at")}
            else if slice {String.new("str_slice")} else if empty {String.new("str_equal")}
            else if prefix {String.new("str_prefix")} else {String.new("str_suffix")};
        result.children.push(value);
        if empty {
            let generated = expr.span.synthetic(31);
            var other = Node.new(10,generated);
            other.ty = String.new("str");
            result.children.push(other);
        } else if slice {
            let generated = expr.span.synthetic(30);
            var range = Node.new(23,generated);
            range.ty = String.new("(usize,usize)");
            range.children.push(self.expression(expr.children[1],String.new("usize"),true,items,entries,table,errors));
            range.children.push(self.expression(expr.children[2],String.new("usize"),true,items,entries,table,errors));
            result.children.push(range);
        } else if !size {
            let expected = if at {String.new("usize")} else {String.new("str")};
            result.children.push(self.expression(expr.children[1],expected,true,items,entries,table,errors));
        }
        return result;
    }

    // Evaluate in source order. The construction and storage lists retain
    // declaration order even when the initializer reverses two fields.
    fn named_value(var self, expr: SyntaxNode, hint: String, items: Array<ModuleDecl>, entries: Array<Entry>,
                   var table: Queue, var errors: Array<Diagnostic>): Node {
        var base = crate.expressions.copy_node(expr.children[0]);
        let variant = base.names.len()>1;
        let label = copy_name(base.names[base.names.len()-1]);
        if variant { base.names.pop(); }
        let owner = crate.nominals.definition(items,base.names[0]);
        var index = table.types.find(hint);
        if base.children.len()!=0 || index==table.types.instances.len() || table.types.instances[index].declaration!=owner {
            let ty = table.types.resolve(items,base,0,errors);
            if errors.len()!=0 { return Node.new(0,expr.span); }
            index = table.types.find(ty.name);
        }
        if owner==items.len() || index==table.types.instances.len() || (!variant && items[owner].node_tag!=19) {
            return fail(expr.span,"E0351","named construction requires a struct",errors);
        }
        let key = copy_name(table.types.instances[index].ty.name);
        same(hint,key,expr.span,errors);
        if errors.len()!=0 { return Node.new(0,expr.span); }
        let first = crate.signatures.generic_count(items[owner].nodes);
        var names: Array<String> = [];
        var fields: Array<String> = [];
        var value = Node.new(if variant {28} else {23},expr.span);
        value.ty = copy_name(key);
        var j = first;
        if variant {
            while j<items[owner].nodes.len() && !items[owner].nodes[j].names[0].equals(label) { j += 1; }
            if j==items[owner].nodes.len() { return fail(expr.span,"E0360","unknown enum variant",errors); }
            if items[owner].nodes[j].kind!=8 { return fail(expr.span,"E0360","variant does not have named fields",errors); }
            value.slot = j-first;
            let shape = table.types.shape(table.types.instances[index].fields[value.slot].name);
            var position: usize = 0;
            while position+1<items[owner].nodes[j].names.len() {
                names.push(copy_name(items[owner].nodes[j].names[position+1]));
                fields.push(copy_name(table.types.products[shape].fields[position].name));
                position += 1;
            }
        } else {
            while j<items[owner].nodes.len() {
                if items[owner].nodes[j].kind==54 {
                    names.push(copy_name(items[owner].nodes[j].names[0]));
                    let position = fields.len();
                    fields.push(copy_name(table.types.instances[index].fields[position].name));
                }
                j += 1;
            }
        }
        var slots: Array<usize> = [];
        while slots.len()<names.len() { slots.push(0); }
        var statements: Array<Node> = [];
        var i: usize = 0;
        while i<expr.names.len() && errors.len()==0 {
            j = 0;
            while j<names.len() && !names[j].equals(expr.names[i]) { j += 1; }
            let span = site(expr.children[i+1].span);
            if j==names.len() {
                if variant { return fail(span,"E0360","unknown variant field",errors); }
                var message = crate.poly_types.prefixed("unknown field '",expr.names[i]);
                message.append("'");
                errors.push(Diagnostic.new("E0351",message,site(span)));
                return Node.new(0,expr.span);
            }
            if !variant && (items[owner].nodes[first+j].flags & 1)!=0 && !self.lexical.equals(items[owner].name) {
                var d = Diagnostic.new("E0352",String.new("private field is accessible only inside its declaring type"),site(span));
                d.notes.push(DiagnosticNote.new(site(items[owner].nodes[first+j].span),String.new("private field is declared here")));
                errors.push(d);
                return Node.new(0,expr.span);
            }
            if slots[j]!=0 {
                if variant { return fail(span,"E0360","duplicate variant field",errors); }
                return fail(span,"E0351","field initialized more than once",errors);
            }
            let field = self.expression(expr.children[i+1],fields[j],true,items,entries,table,errors);
            if errors.len()!=0 { return Node.new(0,expr.span); }
            var name = if variant { String.new("<variant ") } else { String.new("<field ") };
            name.append_string(names[j]);
            name.append(">");
            let local = self.local(name,copy_name(field.ty),0,span,0,false,false);
            statements.push(initialize(local,field,expr.span));
            slots[j] = local+1;
            i += 1;
        }
        var block = Node.new(3,expr.span);
        block.ty = copy_name(key);
        i = 0;
        while i<slots.len() {
            if slots[i]==0 {
                if variant { return fail(expr.span,"E0360","every variant field must be initialized",errors); }
                return fail(expr.span,"E0351","every struct field must be initialized",errors);
            }
            let local = slots[i]-1;
            var field = Node.new(37,expr.span);
            field.slot = local;
            block.children.push(field);
            value.children.push(use_local(self.locals,local,self.locals[local].span));
            i += 1;
        }
        i = 0;
        while i<slots.len() {
            var marker = Node.new(4,expr.span);
            marker.slot = slots[i]-1;
            block.children.push(marker);
            i += 1;
        }
        drain(statements,block.children);
        var statement = Node.new(6,expr.span);
        statement.children.push(value);
        block.children.push(statement);
        var result = Node.new(16,expr.span);
        result.ty = copy_name(key);
        result.children.push(block);
        return result;
    }

    // Match the source value against the closed enum behind the wrapper.
    // Probe before building the wrapper so generated locals keep source order.
    fn coerce_class(var self, expr: SyntaxNode, hint: String, items: Array<ModuleDecl>, entries: Array<Entry>,
                    var table: Queue, var errors: Array<Diagnostic>): Node {
        let value = self.expression(expr,String.new(""),true,items,entries,table,errors);
        if errors.len()!=0 || crate.modes.compatible(hint,value.ty,table.types) { return value; }
        let family = table.types.find(hint);
        if family>=table.types.instances.len() || table.types.instances[family].fields.len()==0 {
            return fail(expr.span,"E0312","class value is not a subtype of the expected base class",errors);
        }
        let cases = table.types.find(table.types.instances[family].fields[0].name);
        if cases>=table.types.instances.len() {
            return fail(expr.span,"E0312","class value is not a subtype of the expected base class",errors);
        }
        let owner = table.types.instances[cases].declaration;
        var i: usize = 0;
        while i<table.types.instances[cases].fields.len() {
            let shape = table.types.shape(table.types.instances[cases].fields[i].name);
            if shape<table.types.products.len() && table.types.products[shape].fields.len()==1 &&
               crate.modes.compatible(table.types.products[shape].fields[0].name,value.ty,table.types) {
                let position = i+crate.signatures.generic_count(items[owner].nodes);
                var member = crate.captures.named(18,items[owner].nodes[position].names[0],expr.span);
                member.children.push(crate.captures.named(11,items[owner].name,expr.span));
                var argument = SyntaxNode.new(19,expr.span.synthetic(21));
                argument.children.push(member);
                argument.children.push(crate.expressions.copy_node(expr));
                var ty = crate.captures.named(1,items[table.types.instances[family].declaration].name,expr.span);
                var j: usize = 0;
                while j<table.types.instances[family].arguments.len() {
                    ty.children.push(crate.expressions.copy_node(table.types.instances[family].arguments[j]));
                    j += 1;
                }
                var wrapper = SyntaxNode.new(56,expr.span.synthetic(20));
                wrapper.children.push(ty);
                wrapper.children.push(argument);
                return self.construct(wrapper,hint,items,entries,table,errors);
            }
            i += 1;
        }
        return fail(expr.span,"E0312","class value is not a subtype of the expected base class",errors);
    }

    fn construct(var self, expr: SyntaxNode, hint: String, items: Array<ModuleDecl>, entries: Array<Entry>,
                 var table: Queue, var errors: Array<Diagnostic>): Node {
        let ty = table.types.resolve(items,expr.children[0],0,errors);
        if errors.len()!=0 { return Node.new(0,expr.span); }
        let id = table.types.find(ty.name);
        if id==table.types.instances.len() { return fail(expr.span,"E0394","new requires a class type",errors); }
        let owner = table.types.instances[id].declaration;
        if items[owner].node_tag!=14 && items[owner].node_tag!=15 { return fail(expr.span,"E0394","new requires a class type",errors); }
        same(hint,ty.name,expr.span,errors);
        if errors.len()!=0 { return Node.new(0,expr.span); }
        let target = crate.environment.qualified(items[owner].name,String.new("$init"));
        let index = lookup(entries,target);
        if index==entries.len() { return fail(expr.span,"E0394","class has no constructor",errors); }
        if !entries[index].template && entries[index].types.len()!=expr.children.len()+1 {
            return fail(expr.span,"E0313","wrong number of constructor arguments",errors);
        }
        let name = String.new("<new receiver>");
        let local = self.local(name,ty.name,4,expr.span,0,true,false);
        // Recreate storage descriptors after rollback. Only the source
        // location and the field ordinal survive a speculative pass.
        var position: usize = 0;
        while position<self.hints.len() {
            let rule = self.hints[position];
            if rule.span.source==expr.span.source && rule.span.start==expr.span.start &&
               rule.span.end==expr.span.end && rule.ty.equals(ty.name) {
                if rule.kind==3 {
                    let layout = table.types.combine(self.locals[local].layout,rule.layout);
                    self.locals[local].layout = layout;
                    position += 1;
                    continue;
                }
                var field = Node.new(11,expr.span);
                field.ty = copy_name(table.types.instances[id].fields[rule.slot].name);
                let descriptor = crate.modes.store(field,table.types);
                let next = table.types.refine(id,self.locals[local].layout,rule.slot,descriptor.ty);
                self.locals[local].layout = next;
            }
            position += 1;
        }
        let receiver = crate.captures.named(11,name,expr.span);
        let source = crate.members.dispatch(expr,target,receiver,1);
        let call = self.call(source,String.new("()"),true,items,entries,table,errors);
        self.bound.pop();
        if errors.len()!=0 { return Node.new(0,expr.span); }
        if call.kind!=15 { return fail(expr.span,"E0900","constructor argument staging requires additional lowering",errors); }
        var result = Node.new(27,expr.span);
        result.ty = copy_name(ty.name);
        result.slot = call.slot;
        result.layout = self.locals[local].layout;
        result.declaration = call.declaration;
        var i: usize = 1;
        while i < call.children.len() {
            result.children.push(crate.hir.copy_place(call.children[i]));
            i += 1;
        }
        return result;
    }

    fn variant(var self, expr: SyntaxNode, member: SyntaxNode, invocation: bool, owner: usize, hint: String,
               items: Array<ModuleDecl>, entries: Array<Entry>, var table: Queue, var errors: Array<Diagnostic>): Node {
        var base = crate.captures.named(1,items[owner].name,expr.span);
        if member.children[0].kind==49 {
            var j: usize = 0;
            while j+1<member.children[0].children.len() {
                base.children.push(crate.expressions.copy_node(member.children[0].children[j]));
                j += 1;
            }
        }
        var index = table.types.find(hint);
        if base.children.len()!=0 || index==table.types.instances.len() || table.types.instances[index].declaration!=owner {
            let resolved = table.types.resolve(items,base,0,errors);
            if errors.len()!=0 { return Node.new(0,expr.span); }
            index = table.types.find(resolved.name);
        }
        let first = crate.signatures.generic_count(items[owner].nodes);
        var pos = first;
        while pos < items[owner].nodes.len() && !items[owner].nodes[pos].names[0].equals(member.names[0]) { pos += 1; }
        if pos==items[owner].nodes.len() { return fail(expr.span,"E0360","unknown enum variant",errors); }
        if invocation {
            if items[owner].nodes[pos].kind!=7 || items[owner].nodes[pos].children.len()+1!=expr.children.len() {
                return fail(expr.span,"E0360","variant payload shape or argument count mismatch",errors);
            }
        } else if items[owner].nodes[pos].kind!=6 { return fail(expr.span,"E0360","variant requires payload construction",errors); }
        var result = Node.new(28,expr.span);
        result.slot = pos-first;
        result.ty = copy_name(table.types.instances[index].ty.name);
        same(hint,result.ty,expr.span,errors);
        let shape = table.types.shape(table.types.instances[index].fields[result.slot].name);
        var i: usize = 1;
        while invocation && i < expr.children.len() && errors.len()==0 {
            let expected = copy_name(table.types.products[shape].fields[i-1].name);
            let payload = self.expression(expr.children[i],expected,true,items,entries,table,errors);
            if errors.len()!=0 { return result; }
            result.children.push(self.stored(payload,expr.children[i].span,false,table.types,errors));
            i += 1;
        }
        if errors.len()==0 && result.children.len()!=0 {
            var changed = false;
            i = 0;
            while i<result.children.len() {
                if !result.children[i].ty.equals(table.types.products[shape].fields[i].name) { changed = true; }
                i += 1;
            }
            if changed {
                var fields: Array<crate.value_types.ValueType> = [];
                i = 0;
                while i<result.children.len() && errors.len()==0 {
                    fields.push(table.types.canonical(result.children[i].ty,result.children[i].span,errors));
                    i += 1;
                }
                if errors.len()!=0 { return result; }
                let tuple = table.types.tuple(fields,expr.span,errors);
                result.layout = table.types.refine(index,0,result.slot,tuple.name);
            }
        }
        return result;
    }

    // Snapshot one receiver. A call or an index with side effects must run
    // once, before any field is inspected. A loan never owns the result.
    fn clone_value(var self, value: Node, span: Span, user: bool, depth: usize,
                   items: Array<ModuleDecl>, entries: Array<Entry>, var table: Queue, var errors: Array<Diagnostic>): Node {
        if errors.len()!=0 { return Node.new(0,span); }
        if depth>64 { return fail(span,"E0373","recursive clone requires a custom clone method",errors); }
        let ty = table.types.canonical(value.ty,span,errors);
        let id = table.types.find(value.ty);
        let shape = table.types.shape(value.ty);
        if errors.len()!=0 { return Node.new(0,span); }
        if ty.copyable || table.auditing {
            if user && !table.auditing && id<table.types.instances.len() && ty.copyable {
                var i: usize = 0;
                while i<table.warnings.len() {
                    let prior = table.warnings[i].span;
                    if prior.source==span.source && prior.start==span.start && prior.end==span.end { break; }
                    i += 1;
                }
                if i==table.warnings.len() {
                    table.warnings.push(Diagnostic.new("W0001",String.new("redundant clone() on a [Copy] type, assignment already creates an independent value"),site(span)));
                }
            }
            var result = Node.new(13,span);
            result.ty = copy_name(value.ty);
            result.name = String.new("explicit_copy");
            result.children.push(value);
            return result;
        }
        if table.types.task_index(value.ty)<table.types.tasks.len() {
            return fail(span,"E0373","a running task has a single join handle",errors);
        }
        let name = String.new("<clone input>");
        let borrowed = crate.hir.root(value)<self.locals.len() || crate.modes.returned(value)!=0 || crate.modes.borrowed(value);
        let local = self.local(name,copy_name(value.ty),if borrowed {1} else {0},span,0,true,true);
        self.locals[local].layout = value.layout;
        var block = Node.new(3,span);
        block.ty = copy_name(value.ty);
        storage(block,local,local+1);
        if borrowed {
            var view = unit(span,17);
            view.slot = local;
            view.children.push(value);
            var statement = Node.new(6,span);
            statement.children.push(view);
            block.children.push(statement);
        } else { block.children.push(initialize(local,value,span)); }
        let base = use_local(self.locals,local,span);
        let child = self.clone_fields(base,id,shape,depth+1,items,entries,table,errors);
        self.bound.pop();
        var last = Node.new(6,span);
        last.children.push(child);
        block.children.push(last);
        var result = Node.new(16,span);
        result.ty = copy_name(block.ty);
        result.children.push(block);
        return result;
    }

    fn clone_fields(var self, base: Node, id: usize, shape: usize, depth: usize,
                    items: Array<ModuleDecl>, entries: Array<Entry>, var table: Queue, var errors: Array<Diagnostic>): Node {
        let span = site(base.span);
        var result = Node.new(23,span);
        result.ty = copy_name(base.ty);
        var count: usize = 0;
        if id<table.types.instances.len() {
            let item = table.types.instances[id].declaration;
            let name = crate.environment.qualified(items[item].name,String.new("clone"));
            if lookup(entries,name)<entries.len() {
                let receiver = crate.captures.named(11,String.new("<clone input>"),span);
                var call = SyntaxNode.new(19,site(span));
                call.children.push(crate.captures.named(11,name,span));
                call.children.push(receiver);
                return self.call(call,base.ty,false,items,entries,table,errors);
            }
            if items[item].name.equals(String.new("$core_raw_storage")) ||
               items[item].name.equals(String.new("$core_socket")) ||
               items[item].name.equals(String.new("$core_file")) {
                return fail(span,"E0373","this resource requires an explicit duplication operation",errors);
            }
            count = table.types.instances[id].fields.len();
            if items[item].node_tag==10 {
                result.kind = 35;
                var index: usize = 0;
                while index<count && errors.len()==0 {
                    var arm = Node.new(36,span);
                    var tag = Node.new(33,span);
                    tag.ty = String.new("u32");
                    tag.children.push(crate.hir.copy_place(base));
                    var number = Node.new(10,span);
                    number.ty = String.new("u32");
                    number.bits = index as u128;
                    var equal = Node.new(14,span);
                    equal.ty = String.new("bool");
                    equal.name = String.new("==");
                    equal.children.push(tag);
                    equal.children.push(number);
                    arm.children.push(equal);
                    var variant = Node.new(28,span);
                    variant.ty = copy_name(base.ty);
                    variant.slot = index;
                    let payload = table.types.field_type(id,base.layout,index);
                    let product = table.types.shape(payload);
                    var j: usize = 0;
                    while j<table.types.products[product].length && errors.len()==0 {
                        var data = Node.new(32,span);
                        data.ty = copy_name(payload);
                        data.slot = index;
                        data.children.push(crate.hir.copy_place(base));
                        var part = Node.new(25,span);
                        part.ty = copy_name(table.types.products[product].fields[j].name);
                        part.slot = j;
                        part.children.push(data);
                        let field = crate.modes.load(part,table.types);
                        variant.children.push(self.clone_value(field,span,false,depth,items,entries,table,errors));
                        j += 1;
                    }
                    var body = Node.new(3,span);
                    body.ty = copy_name(base.ty);
                    var end = Node.new(6,span);
                    end.children.push(variant);
                    body.children.push(end);
                    arm.children.push(body);
                    result.children.push(arm);
                    index += 1;
                }
                return result;
            }
        } else if shape<table.types.products.len() {
            count = table.types.products[shape].length;
            if table.types.products[shape].array { result.kind = 24; }
        } else { return fail(span,"E0373","type requires a custom clone method",errors); }
        var i: usize = 0;
        while i<count && errors.len()==0 {
            var part = Node.new(25,span);
            part.children.push(crate.hir.copy_place(base));
            part.slot = i;
            if result.kind==24 {
                part.kind = 26;
                part.slot = 0;
                var index = Node.new(10,span);
                index.ty = String.new("usize");
                index.bits = i as u128;
                part.children.push(index);
            }
            if id<table.types.instances.len() {
                part.ty = table.types.field_type(id,base.layout,i);
                part.layout = table.types.inner(base.layout,i);
            } else { part.ty = copy_name(table.types.products[shape].fields[part.slot].name); }
            let field = crate.modes.load(part,table.types);
            result.children.push(self.clone_value(field,span,false,depth,items,entries,table,errors));
            i += 1;
        }
        return result;
    }

    fn copied(var self, expr: SyntaxNode, item: Node, var table: Queue, var errors: Array<Diagnostic>): Node {
        let ty = table.types.canonical(item.ty,expr.span,errors);
        if expr.children.len()!=1 || (!ty.explicit && !table.auditing) {
            return fail(expr.span,"E0373","array.copy() requires Copy elements and no arguments",errors);
        }
        var result = Node.new(13,expr.span);
        result.ty = copy_name(item.ty);
        if ty.copyable {
            result.kind = 16;
            var block = Node.new(3,expr.span);
            block.ty = copy_name(item.ty);
            var statement = Node.new(6,expr.span);
            statement.children.push(item);
            block.children.push(statement);
            result.children.push(block);
        } else {
            result.name = String.new("explicit_copy");
            result.children.push(item);
        }
        return result;
    }

    // Check an opaque generic receiver against its declared bounds. Audit
    // nodes are discarded and never enter the concrete function queue.
    fn bounded_method(var self, expr: SyntaxNode, member: SyntaxNode, probe: Node, bounds: SyntaxNode,
                      items: Array<ModuleDecl>, entries: Array<Entry>, var table: Queue, var errors: Array<Diagnostic>): Node {
        var found: Array<SyntaxNode> = [];
        var i: usize = 0;
        while i<bounds.children.len() && errors.len()==0 {
            let bound = bounds.children[i];
            var j: usize = 0;
            while j<items.len() && bound.names.len()!=0 {
                if items[j].node_tag==13 && items[j].name.equals(bound.names[0]) {
                    let bindings = crate.signatures.parent(items[j],bound,table.types.constants,errors);
                    if errors.len()!=0 { return Node.new(0,expr.span); }
                    var method = crate.signatures.generic_count(items[j].nodes);
                    while method<items[j].nodes.len() {
                        let source = items[j].nodes[method];
                        if source.names[0].equals(member.names[0]) {
                            found.push(crate.instantiation.method(source,bindings));
                        }
                        method += 1;
                    }
                    break;
                }
                j += 1;
            }
            i += 1;
        }
        if found.len()!=1 { return fail(member.span,"E0351","unknown class or struct field",errors); }
        let signature = found[0];
        let count = expr.children.len();
        if signature.children.len()<=count || signature.children[0].kind!=27 || (signature.children[0].flags & 2)==0 ||
           signature.children[count].kind==27 {
            return fail(expr.span,"E0313","wrong number of arguments",errors);
        }
        if (signature.children[0].flags & 1)!=0 {
            let local = crate.hir.root(probe);
            if local>=self.locals.len() || (self.locals[local].flags & 4)==0 { return crate.hir.immutable(self.locals,probe,errors); }
        }
        var result = Node.new(15,expr.span);
        result.children.push(probe);
        i = 1;
        while i<count && errors.len()==0 {
            let param = signature.children[i];
            if param.kind!=27 || param.children.len()!=2 { return fail(expr.span,"E0313","wrong number of arguments",errors); }
            let expected = table.types.resolve(items,param.children[1],0,errors);
            let value = self.expression(expr.children[i],expected.name,true,items,entries,table,errors);
            if errors.len()!=0 { return result; }
            if (param.flags & 1)!=0 {
                let place = crate.hir.root(value);
                if place>=self.locals.len() || (self.locals[place].flags & 4)==0 { return crate.hir.immutable(self.locals,value,errors); }
            }
            result.children.push(value);
            i += 1;
        }
        let ty = table.types.resolve(items,signature.children[count],0,errors);
        result.ty = copy_name(ty.name);
        return result;
    }

    fn method(var self, expr: SyntaxNode, member: SyntaxNode, hint: String, items: Array<ModuleDecl>, entries: Array<Entry>,
              var table: Queue, var errors: Array<Diagnostic>): Node {
        var owner = items.len();
        if member.children[0].kind==11 && self.find(member.children[0].names[0])==self.locals.len() {
            owner = crate.nominals.definition(items,member.children[0].names[0]);
        }
        let specialized = member.children[0].kind==49;
        if specialized {
            let last = member.children[0].children.len()-1;
            if member.children[0].children[last].kind==11 {
                owner = crate.nominals.definition(items,member.children[0].children[last].names[0]);
            }
        }
        if member.names[0].equals(String.new("__copy_element")) && self.lexical.equals(String.new("$core_vec")) {
            let item = self.expression(member.children[0],hint,true,items,entries,table,errors);
            if errors.len()!=0 { return item; }
            return self.copied(expr,item,table,errors);
        }
        let instance = owner==items.len();
        let clone = member.names[0].equals(String.new("clone"));
        if instance && (clone || (member.names[0].equals(String.new("__clone_element")) && self.lexical.equals(String.new("$core_vec")))) {
            if expr.kind==50 || expr.children.len()!=1 { return fail(expr.span,"E0313","clone() takes no arguments",errors); }
            let receiver = self.expression(member.children[0],String.new(""),true,items,entries,table,errors);
            return self.clone_value(receiver,expr.span,clone,0,items,entries,table,errors);
        }
        if instance {
            let known = self.known(member.children[0],items,entries,table.types);
            if known.equals(String.new("str")) { return self.text_method(expr,member,items,entries,table,errors); }
            // Method resolution probes the receiver before the ordinary
            // call checker stages its operands. Only the latter is emitted.
            let probe = self.expression(member.children[0],String.new(""),true,items,entries,table,errors);
            if errors.len()!=0 { return probe; }
            if probe.ty.equals(String.new("str")) { return self.text_method(expr,member,items,entries,table,errors); }
            let shape = table.types.shape(probe.ty);
            if shape<table.types.products.len() && !table.types.products[shape].array &&
               crate.hir.field_number(member.names[0])<table.types.products[shape].length {
                let projected = self.project(member,items,entries,table,errors);
                if errors.len()!=0 { return projected; }
                let signature = table.types.callable_index(projected.ty);
                if signature<table.types.callables.len() { return self.indirect(expr,signature,projected,items,entries,table,errors); }
                let captured = table.types.find(projected.ty);
                if captured<table.types.instances.len() {
                    let target = crate.environment.qualified(items[table.types.instances[captured].declaration].name,String.new("call"));
                    if lookup(entries,target)<entries.len() {
                        let call = crate.members.dispatch(expr,target,member,1);
                        return self.call(call,hint,false,items,entries,table,errors);
                    }
                }
                return fail(expr.span,"E0390","called value is not a function pointer",errors);
            }
            if shape<table.types.products.len() && table.types.products[shape].array && member.names[0].equals(String.new("copy")) {
                return self.copied(expr,probe,table,errors);
            }
            let task = table.types.task_index(probe.ty);
            if task<table.types.tasks.len() {
                if expr.children.len()==1 && member.names[0].equals(String.new("is_finished")) {
                    var ready = unit(expr.span,13);
                    ready.name = String.new("task_ready");
                    ready.ty = String.new("bool");
                    ready.children.push(probe);
                    return ready;
                }
                let cancel = member.names[0].equals(String.new("cancel"));
                if expr.children.len()!=1 || (!cancel && !member.names[0].equals(String.new("join"))) {
                    return fail(expr.span,"E0313","Task supports is_finished(), join() and cancel() without arguments",errors);
                }
                if crate.modes.borrowed(probe) {
                    table.ownership_errors.push(Diagnostic.new("E0382",String.new("joining a task requires its owner"),site(expr.span)));
                }
                var operation = unit(expr.span,13);
                operation.name = if cancel {String.new("task_cancel")} else {String.new("task_join")};
                if !cancel { operation.ty = copy_name(table.types.tasks[task]); }
                operation.children.push(probe);
                return operation;
            }
            let id = table.types.find(probe.ty);
            if id < table.types.instances.len() { owner = table.types.instances[id].declaration; }
            else if table.auditing {
                var i: usize = 0;
                while i<table.constraints.len() {
                    if table.constraints[i].names[0].equals(probe.ty) {
                        let bounds = crate.expressions.copy_node(table.constraints[i]);
                        return self.bounded_method(expr,member,probe,bounds,items,entries,table,errors);
                    }
                    i += 1;
                }
            }
        }
        if !instance && items[owner].node_tag==10 { return self.variant(expr,member,true,owner,hint,items,entries,table,errors); }
        if owner==items.len() { return fail(member.span,"E0900","method requires a known receiver",errors); }
        var name = crate.environment.qualified(items[owner].name,member.names[0]);
        if items[owner].name.equals(String.new("$core_vec")) {
            if member.names[0].equals(String.new("__index_write")) {
                return fail(member.span,"E0351","use a subscript to update an array element",errors);
            }
            if member.names[0].equals(String.new("$index_write")) { name = String.new("$core_vec.__index_write"); }
        }
        if instance && self.lexical.len()!=0 {
            let private_name = crate.base_calls.helper(self.lexical,items[owner].name,member.names[0],true);
            if lookup(entries,private_name)!=entries.len() { name = copy_name(private_name); }
        }
        if lookup(entries,name)==entries.len() { return fail(member.span,"E0351","unknown class or struct field",errors); }
        let receiver = if instance {crate.expressions.copy_node(member.children[0])} else {SyntaxNode.new(0,site(member.span))};
        if specialized && !instance {
            var specialized_call = SyntaxNode.new(50,site(expr.span));
            var i: usize = 1;
            while i<expr.children.len() {
                specialized_call.children.push(crate.expressions.copy_node(expr.children[i]));
                i += 1;
            }
            var arguments = crate.expressions.copy_node(member.children[0]);
            arguments.children.pop();
            arguments.children.push(crate.captures.named(11,name,member.span));
            specialized_call.children.push(arguments);
            return self.call(specialized_call,hint,false,items,entries,table,errors);
        }
        let call = crate.members.dispatch(expr,name,receiver,1);
        return self.call(call,hint,false,items,entries,table,errors);
    }

    fn sources(self, value: Node): Sources {
        var result = Sources.new();
        if value.kind==10 && !crate.io_calls.callback(value.ty) { result.add(value.parameter); }
        if (value.kind==15 || value.kind==38) && value.parameter!=0 {
            result.include(self.call_results[value.parameter-1]);
        }
        if value.kind==16 && value.children.len()!=0 { result.include(self.sources(value.children[0])); }
        if value.kind==35 {
            var i: usize = 0;
            while i<value.children.len() {
                let arm = value.children[i];
                if arm.children.len()!=0 { result.include(self.sources(arm.children[arm.children.len()-1])); }
                i += 1;
            }
        }
        if (value.kind==11 || value.kind==12) && value.slot<self.targets.len() {
            result.include(self.targets[value.slot]);
        }
        if value.kind==19 && value.children.len()==3 {
            result.include(self.sources(value.children[1]));
            result.include(self.sources(value.children[2]));
        }
        if value.kind==3 && value.children.len()!=0 {
            let last = value.children[value.children.len()-1];
            if last.kind==6 && last.children.len()==1 { result.include(self.sources(last.children[0])); }
        }
        return result;
    }

    fn explicit_method(var self, expr: SyntaxNode, member: SyntaxNode, supplied: Array<SyntaxNode>, hint: String,
                       items: Array<ModuleDecl>, entries: Array<Entry>, var table: Queue, var errors: Array<Diagnostic>): Node {
        let base = member.children[0];
        if base.kind==11 || base.kind==49 {
            let path = if base.kind==11 {crate.expressions.copy_node(base)} else {crate.expressions.copy_node(base.children[base.children.len()-1])};
            if path.kind==11 && self.find(path.names[0])==self.locals.len() && crate.nominals.definition(items,path.names[0])<items.len() {
                let name = crate.environment.qualified(path.names[0],member.names[0]);
                var types = SyntaxNode.new(49,site(member.span));
                var i: usize = 0;
                while base.kind==49 && i+1<base.children.len() {
                    types.children.push(crate.expressions.copy_node(base.children[i]));
                    i += 1;
                }
                i = 0;
                while i<supplied.len() { types.children.push(crate.expressions.copy_node(supplied[i])); i += 1; }
                types.children.push(crate.captures.named(11,name,member.span));
                var call = SyntaxNode.new(50,site(expr.span));
                i = 0;
                while i+1<expr.children.len() { call.children.push(crate.expressions.copy_node(expr.children[i])); i += 1; }
                call.children.push(types);
                return self.call(call,hint,false,items,entries,table,errors);
            }
        }
        let receiver = self.expression(member.children[0],String.new(""),true,items,entries,table,errors);
        if errors.len()!=0 { return receiver; }
        let id = table.types.find(receiver.ty);
        if id==table.types.instances.len() { return fail(member.span,"E0900","method requires a known receiver",errors); }
        let owner = table.types.instances[id].declaration;
        let name = crate.environment.qualified(items[owner].name,member.names[0]);
        if lookup(entries,name)==entries.len() { return fail(member.span,"E0351","unknown class or struct field",errors); }
        var arguments = SyntaxNode.new(49,site(member.span));
        var i: usize = 0;
        while i<table.types.instances[id].arguments.len() {
            arguments.children.push(crate.expressions.copy_node(table.types.instances[id].arguments[i]));
            i += 1;
        }
        i = 0;
        while i<supplied.len() { arguments.children.push(crate.expressions.copy_node(supplied[i])); i += 1; }
        arguments.children.push(crate.captures.named(11,name,member.span));
        var call = SyntaxNode.new(50,site(expr.span));
        call.children.push(crate.expressions.copy_node(member.children[0]));
        i = 0;
        while i+1<expr.children.len() {
            call.children.push(crate.expressions.copy_node(expr.children[i]));
            i += 1;
        }
        call.children.push(arguments);
        return self.call(call,hint,false,items,entries,table,errors);
    }

    fn weak_call(var self, expr: SyntaxNode, name: String, supplied: Array<SyntaxNode>, hint: String,
                 items: Array<ModuleDecl>, entries: Array<Entry>, var table: Queue, var errors: Array<Diagnostic>): Node {
        let access = name.equals(String.new("$intrinsic.weak_access"));
        let identity = name.equals(String.new("$intrinsic.weak_identity"));
        let arity: usize = if access {2} else {1};
        if supplied.len()!=arity || expr.children.len()!=arity+1 {
            return fail(expr.span,"E0313","invalid weak intrinsic arguments",errors);
        }
        let target = table.types.resolve(items,supplied[0],0,errors);
        if errors.len()!=0 { return Node.new(0,expr.span); }
        let id = table.types.find(target.name);
        if !table.auditing && (id==table.types.instances.len() || !table.types.instances[id].handle || target.copyable) {
            return fail(expr.span,"E0404","weak references require a non-Copy class",errors);
        }
        var result = Node.new(if access {14} else {13},expr.span);
        if identity {
            let value = self.expression(expr.children[0],String.new(""),true,items,entries,table,errors);
            if errors.len()!=0 { return result; }
            if !table.types.subtype(target.name,value.ty) { same(target.name,value.ty,expr.span,errors); }
            if errors.len()!=0 { return result; }
            if crate.hir.root(value)>=self.locals.len() {
                return fail(expr.span,"E0404","weak creation requires a live class place",errors);
            }
            var loan = Node.new(18,expr.span);
            loan.flags = 1;
            loan.ty = copy_name(value.ty);
            loan.children.push(value);
            result.ty = String.new("(usize,usize)");
            result.name = String.new("weak_identity");
            result.children.push(loan);
        } else {
            result.children.push(self.expression(expr.children[0],String.new("(usize,usize)"),true,items,entries,table,errors));
            if errors.len()!=0 { return result; }
            if access {
                let output = table.types.resolve(items,supplied[1],0,errors);
                if errors.len()!=0 { return result; }
                if !table.auditing && !table.types.scalar_result(output.name) {
                    return fail(expr.span,"E0404","weak callback result must contain only scalar values",errors);
                }
                var key = String.new("fnfalse:false:false(false");
                key.append_string(target.name);
                key.append(")->");
                key.append_string(output.name);
                let callback = self.expression(expr.children[1],key,true,items,entries,table,errors);
                if errors.len()!=0 { return result; }
                // A function type records mutability but an ordinary parameter
                // can still consume its owner. Check each concrete callback
                // after ownership feedback, including forwarded functions.
                if table.feedback && !table.auditing {
                    let targets = self.sources(callback);
                    var i: usize = 0;
                    while i<targets.ids.len() {
                        let id = table.resolve_identity(targets.ids[i]);
                        let entry = if id<table.first {duplicate(entries[id])}
                            else if id<table.first+table.jobs.len() {duplicate(table.jobs[id-table.first].entry)}
                            else {duplicate(table.signatures[targets.ids[i]-table.first])};
                        let learned = table.demand(entry);
                        let mode = if learned<table.requirements.len() {table.requirements[learned].modes[0]} else {entry.modes[0]};
                        let contract = table.result_index(entry);
                        if mode!=1 || (contract<table.returned.len() && table.returned[contract].access!=0) {
                            return fail(expr.span,"E0404","weak callback must only borrow its target readonly",errors);
                        }
                        i += 1;
                    }
                }
                let index = table.types.find(hint);
                if hint.len()==0 { return fail(expr.span,"E0404","weak access requires an Option result context",errors); }
                if index==table.types.instances.len() || table.types.instances[index].fields.len()!=2 {
                    return fail(expr.span,"E0404","weak access result must be Option<R>",errors);
                }
                let shape = table.types.shape(table.types.instances[index].fields[1].name);
                let owner = table.types.instances[index].declaration;
                let start = crate.signatures.generic_count(items[owner].nodes);
                if items[owner].node_tag!=10 || !items[owner].nodes[start].names[0].equals(String.new("None")) ||
                   !items[owner].nodes[start+1].names[0].equals(String.new("Some")) ||
                   items[owner].nodes[start].children.len()!=0 || shape>=table.types.products.len() ||
                   table.types.products[shape].fields.len()!=1 || !table.types.products[shape].fields[0].name.equals(output.name) {
                    return fail(expr.span,"E0404","weak access result must be Option<R>",errors);
                }
                result.ty = copy_name(hint);
                result.name = String.new("weak_access");
                result.children.push(callback);
            } else {
                result.ty = String.new("bool");
                result.name = String.new("weak_alive");
            }
        }
        return result;
    }

    fn specialized_value(var self, expr: SyntaxNode, hint: String, items: Array<ModuleDecl>,
                         entries: Array<Entry>, var table: Queue, var errors: Array<Diagnostic>): Node {
        let n = expr.children.len()-1;
        let callee = expr.children[n];
        var supplied: Array<SyntaxNode> = [];
        var name = String.new("");
        if callee.kind==11 {
            name = copy_name(callee.names[0]);
            if self.find(name)<self.locals.len() {
                return fail(expr.span,"E0390","stored function values cannot be specialized",errors);
            }
        } else if callee.kind==18 {
            let base = callee.children[0];
            if base.kind==11 { name = crate.environment.qualified(base.names[0],callee.names[0]); }
            if base.kind==49 {
                let last = base.children.len()-1;
                if base.children[last].kind==11 {
                    name = crate.environment.qualified(base.children[last].names[0],callee.names[0]);
                    var i: usize = 0;
                    while i<last {
                        supplied.push(crate.expressions.copy_node(base.children[i]));
                        i += 1;
                    }
                }
            }
        }
        if name.len()==0 { return fail(expr.span,"E0900","specialized function values require a named function",errors); }
        let index = lookup(entries,name);
        if index==entries.len() { return fail(expr.span,"E0310","unknown function",errors); }
        var i: usize = 0;
        while i<n {
            supplied.push(crate.expressions.copy_node(expr.children[i]));
            i += 1;
        }
        return self.function_value(expr.span,index,supplied,hint,items,entries,table,errors);
    }

    fn function_value(var self, span: Span, index: usize, supplied: Array<SyntaxNode>, hint: String,
                      items: Array<ModuleDecl>, entries: Array<Entry>, var table: Queue, var errors: Array<Diagnostic>): Node {
        let source = items[entries[index].declaration];
        crate.members.access(source,self.lexical,span,errors);
        if errors.len()!=0 { return Node.new(0,span); }
        let template = source.nodes[0];
        let count = crate.signatures.generic_count(template.children);
        if crate.io_calls.callback(hint) {
            let entry = entries[index];
            if (template.flags & 17)!=16 || entry.template || supplied.len()!=0 {
                return fail(span,"E0507","a C callback requires a synchronous extern C declaration",errors);
            }
            let expected = table.types.callables[table.types.callable_index(hint)];
            if expected.fields.len()!=entry.types.len() {
                return fail(span,"E0507","C callback signature mismatch",errors);
            }
            var part: usize = 0;
            while part<entry.types.len() {
                if !entry.types[part].name.equals(expected.fields[part].name) {
                    return fail(span,"E0507","C callback signature mismatch",errors);
                }
                part += 1;
            }
            var address = Node.new(10,span);
            address.ty = copy_name(hint);
            address.name = crate.adapters.symbol_name(source.name);
            address.bits = entry.id as u128;
            return address;
        }
        var declaration = duplicate(entries[index]);
        if declaration.template {
            var inferred = Arguments.new();
            inferred.prepare(template,supplied,span,items,table.types,errors);
            let signature = table.types.callable_index(hint);
            if signature==table.types.callables.len() {
                return fail(span,"E0390","generic function value requires a concrete function type",errors);
            }
            if signature<table.types.callables.len() {
                let n = table.types.callables[signature].fields.len();
                var arity: usize = 0;
                while arity+count<template.children.len() && template.children[arity+count].kind==27 {
                    let mutable = (template.children[arity+count].flags & 1)!=0;
                    if arity+1>=n || mutable!=((table.types.callables[signature].syntax.children[arity].flags & 8)!=0) {
                        return fail(span,"E0390","function pointer parameter modes or count do not match",errors);
                    }
                    arity += 1;
                }
                if arity+1!=n { return fail(span,"E0390","function pointer parameter modes or count do not match",errors); }
                var i: usize = 0;
                while i<n && count+i+1<template.children.len() && errors.len()==0 {
                    let formal = template.children[count+i];
                    let ty = table.types.callables[signature].fields[i].name;
                    if formal.kind==27 { inferred.infer(template,formal.children[1],ty,table.types,span,errors); }
                    else { inferred.infer(template,formal,ty,table.types,span,errors); }
                    i += 1;
                }
            }
            if errors.len()!=0 { return Node.new(0,span); }
            let job = table.request(items,entries[index],inferred,span,errors);
            if errors.len()!=0 { return Node.new(0,span); }
            declaration = duplicate(table.jobs[job].entry);
        } else if supplied.len()!=0 { return fail(span,"E0370","function has no generic parameters",errors); }
        var signature = SyntaxNode.new(3,site(span));
        if (template.flags & 32)!=0 { signature.flags = 1; }
        if (template.flags & 1)!=0 { signature.flags = signature.flags | 2; }
        var fields: Array<crate.value_types.ValueType> = [];
        var i: usize = 0;
        while i<declaration.types.len() {
            var part = crate.captures.named(1,declaration.types[i].name,span);
            if i+1<declaration.types.len() && (template.children[count+i].flags & 1)!=0 { part.flags = 8; }
            signature.children.push(part);
            fields.push(declaration.types[i].duplicate());
            i += 1;
        }
        // A pointer may widen its effects while retaining the actual entry.
        // Parameter modes, result type and the unsafe bit still match exactly.
        let expected = table.types.callable_index(hint);
        if expected<table.types.callables.len() {
            if (signature.flags & 1)!=(table.types.callables[expected].syntax.flags & 1) {
                return fail(span,"E0500","callable safety must match the declared signature",errors);
            }
            let effects = table.types.callables[expected].syntax.flags & 6;
            if (signature.flags & 6 & effects)!=(signature.flags & 6) {
                return fail(span,"E0390","callable effects exceed the expected signature",errors);
            }
            signature.flags = (signature.flags & 1) | effects;
        }
        let resolved = table.types.register(signature,fields);
        crate.contract_text.mismatch(template,resolved.name,hint,table.types,span,errors);
        var result = Node.new(10,span);
        result.ty = copy_name(resolved.name);
        result.bits = declaration.id as u128;
        result.parameter = table.identity(declaration.id);
        return result;
    }

    fn indirect(var self, expr: SyntaxNode, signature: usize, callee: Node, items: Array<ModuleDecl>,
                entries: Array<Entry>, var table: Queue, var errors: Array<Diagnostic>): Node {
        let n = table.types.callables[signature].fields.len()-1;
        if expr.children.len()!=n+1 { return fail(expr.span,"E0313","wrong number of arguments",errors); }
        let flags = table.types.callables[signature].syntax.flags;
        if (flags & 1)!=0 && self.unsafe_depth==0 { return fail(expr.span,"E0500","unsafe function pointer call requires an explicit unsafe block (unsafe* { ... })",errors); }
        var result = Node.new(38,expr.span);
        result.ty = copy_name(table.types.callables[signature].fields[n].name);
        result.slot = if (flags & 2)!=0 {1} else {0};
        // Foreign calls have no Clust target set or hidden fault parameter.
        var targets: Array<usize> = [];
        if (flags & 16)==0 { targets = ordered(self.sources(callee),items,entries,table); }
        var outputs = Sources.new();
        var index: usize = 0;
        while index<targets.len() {
            let id = table.resolve_identity(targets[index]);
            let pending = id>=table.first+table.jobs.len();
            if pending {
                if !table.returned_identity(targets[index]) {
                    return fail(expr.span,"E0397","function pointer source is not yet instantiated",errors);
                }
                if result.declaration==0 {
                    var delayed = Sources.new();
                    delayed.ids = targets.copy();
                    table.pending_calls.push(delayed);
                    result.declaration = table.pending_calls.len();
                }
            }
            if index!=0 { result.name.append(","); }
            crate.diagnostic.append_number(result.name,id);
            if table.feedback && !table.auditing {
                let access = result.flags;
                let entry = if id<table.first {duplicate(entries[id])}
                    else if pending {duplicate(table.signatures[targets[index]-table.first])}
                    else {duplicate(table.jobs[id-table.first].entry)};
                table.apply_result(entry,result);
                let contract = table.result_index(entry);
                if contract<table.returned.len() { outputs.include(table.returned[contract].sources); }
                if access!=0 && result.flags!=0 && access!=result.flags {
                    return fail(expr.span,"E0396","incompatible function result capabilities",errors);
                }
                if result.flags==0 { result.flags = access; }
            }
            index += 1;
        }
        if outputs.ids.len()!=0 {
            self.call_results.push(outputs);
            result.parameter = self.call_results.len();
        }
        result.children.push(callee);
        var i: usize = 0;
        while i<n && errors.len()==0 {
            let field = table.types.callables[signature].fields[i].duplicate();
            let mutable = (table.types.callables[signature].syntax.children[i].flags & 8)!=0;
            let argument = self.expression(expr.children[i+1],field.name,true,items,entries,table,errors);
            if errors.len()!=0 { return result; }
            if mutable || !field.copyable {
                let root = crate.hir.root(argument);
                if root>=self.locals.len() { return fail(argument.span,"E0900","indirect argument requires a temporary owner",errors); }
                if mutable && (self.locals[root].flags & 4)==0 { return crate.hir.immutable(self.locals,argument,errors); }
                var borrow = Node.new(18,argument.span);
                borrow.flags = if mutable {2} else {1};
                borrow.ty = copy_name(argument.ty);
                borrow.children.push(argument);
                result.children.push(borrow);
            } else { result.children.push(argument); }
            i += 1;
        }
        return result;
    }

    fn call(var self, expr: SyntaxNode, hint: String, building: bool, items: Array<ModuleDecl>, entries: Array<Entry>, var table: Queue,
            var errors: Array<Diagnostic>): Node {
        let explicit = expr.kind==50;
        let n = expr.children.len()-1;
        var supplied: Array<SyntaxNode> = [];
        if explicit {
            var j: usize = 0;
            while j+1 < expr.children[n].children.len() {
                supplied.push(crate.expressions.copy_node(expr.children[n].children[j]));
                j += 1;
            }
        }
        let callee = if explicit { crate.expressions.copy_node(expr.children[n].children[supplied.len()]) }
            else { crate.expressions.copy_node(expr.children[0]) };
        if callee.kind==18 && explicit { return self.explicit_method(expr,callee,supplied,hint,items,entries,table,errors); }
        if callee.kind==18 && !explicit { return self.method(expr,callee,hint,items,entries,table,errors); }
        if callee.kind!=11 {
            let value = self.expression(callee,String.new(""),true,items,entries,table,errors);
            if errors.len()!=0 { return value; }
            let signature = table.types.callable_index(value.ty);
            if signature<table.types.callables.len() {
                return self.indirect(expr,signature,value,items,entries,table,errors);
            }
            return fail(expr.span,"E0900","indirect call requires a resolved callable",errors);
        }
        let local = self.find(callee.names[0]);
        if !explicit && local<self.locals.len() {
            let signature = table.types.callable_index(self.locals[local].ty);
            if signature<table.types.callables.len() {
                let pointer = use_local(self.locals,local,callee.span);
                return self.indirect(expr,signature,pointer,items,entries,table,errors);
            }
            let instance = table.types.find(self.locals[local].ty);
            if instance<table.types.instances.len() {
                let owner = table.types.instances[instance].declaration;
                let invoke = crate.environment.qualified(items[owner].name,String.new("call"));
                if lookup(entries,invoke)<entries.len() {
                    let source = crate.members.dispatch(expr,invoke,callee,1);
                    return self.call(source,hint,false,items,entries,table,errors);
                }
            }
            return fail(expr.span,"E0390","called value is not a function pointer",errors);
        }
        let id = lookup(entries,callee.names[0]);
        if id==entries.len() && explicit && (callee.names[0].equals(String.new("size_of")) ||
           callee.names[0].equals(String.new("align_of")) || callee.names[0].equals(String.new("offset_of"))) {
            if supplied.len()!=1 { return fail(expr.span,"E0313","layout query requires one type",errors); }
            let ty = table.types.resolve(items,supplied[0],0,errors);
            if errors.len()!=0 { return Node.new(0,expr.span); }
            same(hint,String.new("usize"),expr.span,errors);
            return crate.io_calls.layout_query(expr,callee.names[0],ty,table.types,items,errors);
        }
        if id==entries.len() && explicit && (callee.names[0].equals(String.new("$intrinsic.weak_identity")) ||
           callee.names[0].equals(String.new("$intrinsic.weak_access")) || callee.names[0].equals(String.new("$intrinsic.weak_alive"))) {
            return self.weak_call(expr,callee.names[0],supplied,hint,items,entries,table,errors);
        }
        if id==entries.len() && explicit && supplied.len()==1 && callee.names[0].len()>11 && callee.names[0].at(0)==36 {
            return self.primitive(expr,callee.names[0],supplied[0],items,entries,table,errors);
        }
        if id==entries.len() && crate.shared_calls.handle(callee.names[0]) {
            return self.cell(expr,callee.names[0],hint,items,entries,table,errors);
        }
        if id==entries.len() && !explicit {
            let receiver = self.find(String.new("this"));
            if receiver<self.locals.len() {
                let owner = table.types.find(self.locals[receiver].ty);
                if owner<table.types.instances.len() {
                    let target = crate.environment.qualified(items[table.types.instances[owner].declaration].name,callee.names[0]);
                    if lookup(entries,target)<entries.len() {
                        let implicit = crate.captures.named(11,String.new("this"),expr.span);
                        let call = crate.members.dispatch(expr,target,implicit,1);
                        return self.call(call,hint,false,items,entries,table,errors);
                    }
                }
            }
        }
        if id==entries.len() { return self.builtin(expr,callee,items,entries,table,errors); }
        if !building {
            crate.members.access(items[entries[id].declaration],self.lexical,expr.span,errors);
            if errors.len()!=0 { return Node.new(0,expr.span); }
        }
        let offset: usize = if explicit {0} else {1};
        var result = Node.new(15,expr.span);
        var target = duplicate(entries[id]);
        var arguments: Array<Node> = [];
        var i: usize = 0;
        if target.template {
            let template = crate.expressions.copy_node(items[target.declaration].nodes[0]);
            let count = crate.signatures.generic_count(template.children);
            var end = count;
            while end < template.children.len() && template.children[end].kind==27 { end += 1; }
            if end-count!=n { return fail(expr.span,"E0313","wrong number of arguments",errors); }
            var inferred = Arguments.new();
            inferred.prepare(template,supplied,expr.span,items,table.types,errors);
            inferred.infer(template,template.children[end],hint,table.types,expr.span,errors);
            while i < n && errors.len()==0 {
                let known = self.known(expr.children[i+offset],items,entries,table.types);
                let hint = inferred.hint(template,template.children[count+i].children[1]);
                if !crate.poly_types.polymorphic(hint) || table.types.find(hint)==table.types.instances.len() {
                    inferred.infer(template,template.children[count+i].children[1],known,table.types,expr.span,errors);
                }
                i += 1;
            }
            i = 0;
            while i < n && errors.len()==0 {
                let expected = inferred.hint(template,template.children[count+i].children[1]);
                if expected.len()>0 && expr.children[i+offset].kind==18 && table.types.find(expected)==table.types.instances.len() {
                    let parameter = template.children[count+i].children[1];
                    if parameter.kind==1 && parameter.children.len()!=0 && crate.nominals.definition(items,parameter.names[0])<items.len() {
                        let ty = inferred.substitute(template,parameter);
                        let concrete = table.types.resolve(items,ty,0,errors);
                        if errors.len()!=0 { return result; }
                    }
                }
                let poly = crate.poly_types.polymorphic(expected) && table.types.find(expected)<table.types.instances.len();
                let wanted = if poly {String.new("")} else {copy_name(expected)};
                let value = self.expression(expr.children[i+offset],wanted,true,items,entries,table,errors);
                if !poly { inferred.infer(template,template.children[count+i].children[1],value.ty,table.types,expr.span,errors); }
                arguments.push(value);
                i += 1;
            }
            if errors.len()!=0 { return result; }
            let job = table.request(items,entries[id],inferred,expr.span,errors);
            if errors.len()!=0 { return result; }
            target = duplicate(table.jobs[job].entry);
        } else {
            if supplied.len()!=0 { return fail(expr.span,"E0370","function has no generic parameters",errors); }
            if target.types.len()!=n+1 { return fail(expr.span,"E0313","wrong number of arguments",errors); }
            while i < n && errors.len()==0 {
                let key = target.types[i].name;
                let wanted = if crate.poly_types.polymorphic(key) {String.new("")} else {copy_name(key)};
                arguments.push(self.expression(expr.children[i+offset],wanted,true,items,entries,table,errors));
                i += 1;
            }
        }
        if errors.len()!=0 { return result; }
        let deferred = self.deferred.source==expr.span.source && self.deferred.start==expr.span.start && self.deferred.end==expr.span.end;
        if (items[target.declaration].nodes[0].flags & 32)!=0 {
            if self.unsafe_depth==0 { return fail(expr.span,"E0500","calling an unsafe function requires an explicit unsafe block (unsafe* { ... })",errors); }
            if deferred { return fail(expr.span,"E0950","spawn cannot defer an unsafe call",errors); }
        }
        if deferred {
            // Keep the ordinary entry for linked owners. The suspension
            // verifier checks the entire path from publication to the wait.
            var linked = false;
            i = 0;
            while i<arguments.len() {
                let arg = arguments[i];
                let pinned = ((arg.kind==25 || arg.kind==31) && task_place(arg)) ||
                    (arg.kind==12 && (self.locals[arg.slot].parameter==0 || arg.layout!=0 || self.waits_for_input ||
                     self.observed_owner(arg.slot,expr.span) || self.uses.later(self.locals[arg.slot].name,expr.span))) ||
                    (arg.kind==11 && (arg.layout!=0 || self.observed_owner(arg.slot,expr.span) ||
                     self.uses.later(self.locals[arg.slot].name,expr.span)));
                if pinned && !target.types[i].copyable {
                    let key = table.types.find(arg.ty);
                    if key<table.types.instances.len() && table.types.instances[key].handle { linked = true; }
                }
                i += 1;
            }
            let job = table.task_entry(target,linked,items);
            target = job;
        }
        if !table.auditing && n!=0 {
            var targets: Array<Sources> = [];
            var specialized = false;
            i = 0;
            while i<arguments.len() {
                var source = Sources.new();
                if table.types.callable_index(arguments[i].ty)<table.types.callables.len() {
                    let values = self.sources(arguments[i]);
                    source.ids = ordered(values,items,entries,table);
                    if source.ids.len()!=0 { specialized = true; }
                }
                targets.push(source);
                // A live class input can remain with its caller. Check a
                // distinct entry so the normal storage feedback proves the
                // result layout, including through intermediate functions.
                let local = crate.hir.root(arguments[i]);
                if !deferred && target.modes[i]==0 && !target.types[i].copyable && table.facts.field_input(target,i) &&
                   (items[target.declaration].nodes[0].flags & 32)==0 &&
                   (crate.modes.borrowed(arguments[i]) || crate.modes.returned(arguments[i])!=0 ||
                    self.field_needed(local,expr.children[i+offset].span)) {
                    let owner = table.types.find(arguments[i].ty);
                    let output = table.types.find(target.types[n].name);
                    if owner<table.types.instances.len() && table.types.instances[owner].handle &&
                       items[table.types.instances[owner].declaration].name.at(0)!=36 &&
                       (crate.construction_state.method(target.name,String.new("$init")) ||
                        (output<table.types.instances.len() && table.types.instances[output].handle)) {
                        target.modes[i] = 1;
                        specialized = true;
                    }
                }
                let physical = !arguments[i].ty.equals(target.types[i].name) && crate.modes.compatible(target.types[i].name,arguments[i].ty,table.types);
                if physical || arguments[i].layout!=0 || (target.modes[i]!=0 && crate.hir.root(arguments[i])<self.locals.len() &&
                   table.types.subtype(target.types[i].name,arguments[i].ty)) { specialized = true; }
                i += 1;
            }
            if specialized {
                let next = table.call_entry(target,targets,arguments,items,errors);
                target = next;
            }
        }
        // Both facts use the original entry key. Apply the argument
        // convention only after looking up the result contract.
        result.ty = copy_name(target.types[n].name);
        if table.feedback && !table.auditing {
            table.apply_result(target,result);
            if table.types.callable_index(result.ty)<table.types.callables.len() {
                let contract = table.result_index(target);
                if contract<table.returned.len() {
                    self.call_results.push(table.returned[contract].sources.duplicate());
                    result.parameter = self.call_results.len();
                }
            }
        }
        if table.feedback && !table.auditing && table.requirements.len()!=0 {
            let selected = table.demand(target);
            if selected<table.requirements.len() {
                i = 0;
                while i<arguments.len() {
                    // A constructor that stores a descriptor can require
                    // borrowing an input that originally consumed an owner.
                    target.modes[i] = table.requirements[selected].modes[i];
                    let demand = table.requirements[selected].layouts[i];
                    let local = crate.hir.root(arguments[i]);
                    if demand!=0 && local<self.locals.len() && arguments[i].layout!=demand &&
                       (arguments[i].kind==11 || arguments[i].kind==12) {
                        let requirement = table.types.combine(arguments[i].layout,demand);
                        if requirement!=arguments[i].layout {
                            let binding = self.locals[local];
                            var requested = Node.new(3,binding.span);
                            requested.ty = copy_name(binding.ty);
                            requested.layout = demand;
                            requested.parameter = binding.parameter;
                            var known = binding.parameter!=0 || binding.name.equals(String.new("<new receiver>"));
                            var j: usize = 0;
                            while !known && j<self.constructed.len() {
                                if self.constructed[j].slot==local {
                                    known = true;
                                    requested.span = site(self.constructed[j].span);
                                }
                                j += 1;
                            }
                            if known { self.hints.push(requested); }
                        }
                    }
                    i += 1;
                }
            }
        }
        result.slot = target.id;
        result.declaration = target.declaration;
        var prelude: Array<Node> = [];
        var block = Node.new(3,expr.span);
        var reverse: Array<Node> = [];
        while arguments.len()>0 {
            match arguments.pop() {
                Option.Some(value)=>{reverse.push(value);},
                Option.None=>{assert(false);},
            };
        }
        i = 0;
        while i < n && errors.len()==0 {
            var arg = Node.new(0,expr.span);
            match reverse.pop() {
                Option.Some(value)=>{arg = value;},
                Option.None=>{assert(false);},
            };
            if target.modes[i]==2 && indexed(expr.children[i+offset]) {
                arg = self.assignment_place(expr.children[i+offset],items,entries,table,errors);
                if errors.len()!=0 { return result; }
            }
            if crate.poly_types.polymorphic(target.types[i].name) && !target.types[i].name.equals(arg.ty) {
                arg = self.coerce_class(expr.children[i+offset],target.types[i].name,items,entries,table,errors);
            }
            if !crate.modes.compatible(target.types[i].name,arg.ty,table.types) {
                same(target.types[i].name,arg.ty,arg.span,errors);
            }
            if errors.len()!=0 { return result; }
            let mode = target.modes[i];
            if mode==0 {
                let root = crate.hir.root(arg);
                if !target.types[i].copyable && root<self.locals.len() && (self.locals[root].flags & 3)!=0 {
                    var d = Diagnostic.new("NMM_NO_OWNER_TOKEN",String.new("a consuming parameter requires an owner; a borrowed path cannot transfer ownership"),site(arg.span));
                    let index = crate.signatures.generic_count(items[target.declaration].nodes[0].children)+i;
                    d.notes.push(DiagnosticNote.new(site(items[target.declaration].nodes[0].children[index].span),String.new("this parameter consumes ownership")));
                    table.ownership_errors.push(d);
                }
                result.children.push(arg);
            }
            else {
                let root = crate.hir.root(arg);
                let place = root<self.locals.len();
                let returned = crate.modes.returned(arg);
                if mode==2 && returned!=2 && !crate.hir.mutable_result(arg) && (!place || (self.locals[root].flags & 4)==0) {
                    var d = Diagnostic.new("E0317",String.new("a `var` parameter needs a mutable argument"),site(arg.span));
                    if place && (self.locals[root].flags & 3)==1 {
                        d.notes.push(DiagnosticNote.new(site(self.locals[root].span),String.new("this binding only grants readonly access")));
                    }
                    let message = if place { "declare this binding with `var`, or promote it with `var name;` before the call" }
                        else { "this temporary would be discarded after the call; store it first, as in `var t = ...; bump(t);`" };
                    d.notes.push(DiagnosticNote.new(site(arg.span),String.new(message)));
                    errors.push(d);
                    return result;
                }
                // A writable index is already a place during inference. Keeping
                // the inner call intact lets nested indices share the same owner.
                if !place && returned==0 && !(mode==2 && crate.hir.mutable_result(arg)) {
                    let temp = self.local(String.new("<receiver temporary>"),copy_name(arg.ty),4,arg.span,0,false,false);
                    self.locals[temp].layout = arg.layout;
                    var marker = Node.new(4,expr.span);
                    marker.slot = temp;
                    block.children.push(marker);
                    let local = use_local(self.locals,temp,arg.span);
                    prelude.push(initialize(temp,arg,expr.span));
                    arg = local;
                }
                var borrow = Node.new(18,arg.span);
                borrow.flags = mode;
                borrow.ty = copy_name(arg.ty);
                borrow.children.push(arg);
                result.children.push(borrow);
            }
            i += 1;
        }
        if prelude.len()>0 {
            block.ty = copy_name(result.ty);
            drain(prelude,block.children);
            var evaluation = Node.new(6,expr.span);
            evaluation.children.push(result);
            block.children.push(evaluation);
            var nested = Node.new(16,expr.span);
            nested.ty = copy_name(block.ty);
            nested.children.push(block);
            return nested;
        }
        return result;
    }

    fn branch(var self, source: SyntaxNode, hint: String, context: bool, items: Array<ModuleDecl>, entries: Array<Entry>,
              var table: Queue, var errors: Array<Diagnostic>): Node {
        var prelude: Array<Node> = [];
        if source.kind==39 { return self.block(source.children[0],hint,context,false,prelude,items,entries,table,errors); }
        let value = self.expression(source,hint,context,items,entries,table,errors);
        var block = Node.new(3,source.span);
        if errors.len()!=0 { return block; }
        block.ty = copy_name(value.ty);
        if value.diverges() { block.flags = 1; }
        var statement = Node.new(6,source.span);
        statement.children.push(value);
        block.children.push(statement);
        return block;
    }

    fn control(var self, source: SyntaxNode, hint: String, context: bool, items: Array<ModuleDecl>, entries: Array<Entry>,
               var table: Queue, var errors: Array<Diagnostic>): Node {
        let looping = source.kind==38;
        var result = unit(source.span,if looping { 20 } else { 19 });
        let value = self.expression(source.children[0],String.new("bool"),true,items,entries,table,errors);
        if errors.len()!=0 { return result; }
        result.children.push(value);
        var prelude: Array<Node> = [];
        let expected = if looping { String.new("") } else { copy_name(hint) };
        if looping { self.loops += 1; }
        let yes = self.block(source.children[1],expected,!looping && context,false,prelude,items,entries,table,errors);
        if looping { self.loops -= 1; }
        if errors.len()!=0 { return result; }
        if context && !looping && yes.flags==0 { result.ty = copy_name(yes.ty); }
        if source.children.len()==3 {
            let other = if yes.flags==1 { copy_name(hint) } else if context { copy_name(yes.ty) } else { String.new("") };
            let no = self.branch(source.children[2],other,context,items,entries,table,errors);
            if errors.len()!=0 { return result; }
            if context && yes.flags==1 { result.ty = copy_name(no.ty); }
            result.children.push(yes);
            result.children.push(no);
        } else {
            if context && !looping && !result.ty.equals(String.new("()")) {
                return fail(source.span,"E0316","value-producing if requires else",errors);
            }
            result.children.push(yes);
        }
        return result;
    }

    fn stored(self, value: Node, span: Span, force: bool, var types: crate.nominals.Registry,
              var errors: Array<Diagnostic>): Node {
        if crate.hir.root(value)<self.locals.len() && (force || crate.modes.borrowed(value) || self.future.needed(span)) {
            let ty = types.canonical(value.ty,value.span,errors);
            if errors.len()==0 && !ty.copyable { return crate.modes.store(value,types); }
        }
        return value;
    }

    fn product(var self, expr: SyntaxNode, hint: String, items: Array<ModuleDecl>, entries: Array<Entry>,
               var table: Queue, var errors: Array<Diagnostic>): Node {
        let array = expr.kind==17;
        let shape = table.types.shape(hint);
        let known = shape < table.types.products.len() && table.types.products[shape].array==array;
        var result = Node.new(if array {24} else {23},expr.span);
        var fields: Array<crate.value_types.ValueType> = [];
        var element = if known && array { copy_name(table.types.products[shape].fields[0].name) } else { String.new("") };
        var descriptor = table.types.referent(element)<table.types.descriptors.len();
        var i: usize = 0;
        while i < expr.children.len() && errors.len()==0 {
            let expected = if array {copy_name(element)}
                else if known && i<table.types.products[shape].length {copy_name(table.types.products[shape].fields[i].name)}
                else {String.new("")};
            let value = self.expression(expr.children[i],expected,true,items,entries,table,errors);
            if errors.len()!=0 { return result; }
            if array && element.len()==0 { element = copy_name(value.ty); }
            let child = self.stored(value,expr.children[i].span,descriptor,table.types,errors);
            if array && child.kind==30 { descriptor = true; }
            if !array { fields.push(table.types.canonical(child.ty,child.span,errors)); }
            result.children.push(child);
            i += 1;
        }
        if errors.len()!=0 { return result; }
        if array {
            if element.len()==0 { return fail(expr.span,"E0314","empty array requires an element type",errors); }
            // Every slot has one physical representation. Reuse checked
            // operands so widening never evaluates an initializer twice.
            if descriptor {
                i = 0;
                while i<result.children.len() && errors.len()==0 {
                    if result.children[i].kind!=30 {
                        let value = crate.hir.copy_place(result.children[i]);
                        let stored = self.stored(value,expr.children[i].span,true,table.types,errors);
                        if stored.kind==30 { result.children[i] = stored; }
                    }
                    if result.children[i].kind==30 { element = copy_name(result.children[i].ty); }
                    i += 1;
                }
            }
            let ty = table.types.canonical(element,expr.span,errors);
            let resolved = table.types.array(ty,expr.children.len(),expr.span,errors);
            result.ty = copy_name(resolved.name);
        } else {
            let resolved = table.types.tuple(fields,expr.span,errors);
            result.ty = copy_name(resolved.name);
        }
        return result;
    }

    // A raw store evaluates the address once. It never rebinds the pointer
    // or performs the ownership cleanup of an ordinary Clust assignment.
    fn raw_place(var self, expr: SyntaxNode, mutable: bool, items: Array<ModuleDecl>, entries: Array<Entry>,
                 var table: Queue, var errors: Array<Diagnostic>): Node {
        if expr.kind==15 { return self.raw_place(expr.children[0],mutable,items,entries,table,errors); }
        if expr.kind==12 { return self.expression(expr.children[0],String.new(""),true,items,entries,table,errors); }
        let ptr = self.raw_place(expr.children[0],mutable,items,entries,table,errors);
        if errors.len()!=0 { return Node.new(0,expr.span); }
        if !crate.io_calls.pointer(ptr.ty) || !table.types.c_record(crate.io_calls.element(ptr.ty),items) {
            return fail(expr.span,"E0502","raw field projection requires a pointer to a repr(C) struct",errors);
        }
        if mutable && !crate.io_calls.writable(ptr.ty) { return fail(expr.span,"E0503","cannot write through a read-only pointer",errors); }
        var base = Node.new(11,expr.span);
        base.ty = crate.io_calls.element(ptr.ty);
        let field = crate.members.field(expr,base,self.lexical,items,table.types,errors);
        if errors.len()!=0 { return Node.new(0,expr.span); }
        var result = Node.new(13,expr.span);
        result.name = String.new("raw_field");
        result.slot = field.slot;
        result.ty = crate.poly_types.prefixed(if mutable {"*true"} else {"*false"},field.ty);
        result.children.push(ptr);
        return result;
    }

    fn dereference(var self, expr: SyntaxNode, target: SyntaxNode, write: bool, items: Array<ModuleDecl>, entries: Array<Entry>,
                   var table: Queue, var errors: Array<Diagnostic>): Node {
        if self.unsafe_depth==0 { return fail(expr.span,"E0500","dereference requires unsafe* { ... }",errors); }
        let ptr = self.raw_place(target,write,items,entries,table,errors);
        if errors.len()!=0 { return Node.new(0,expr.span); }
        if !crate.io_calls.pointer(ptr.ty) || !table.types.memory_type(crate.io_calls.element(ptr.ty),items) {
            return fail(target.span,"E0502","dereference requires a pointer to plain data",errors);
        }
        let element = crate.io_calls.element(ptr.ty);
        var result = unit(expr.span,if write {14} else {13});
        if write {
            if !crate.io_calls.writable(ptr.ty) { return fail(target.span,"E0503","cannot write through a read-only pointer",errors); }
            if !expr.names[0].equals(String.new("=")) { return fail(expr.span,"E0503","raw stores require simple assignment",errors); }
            result.name = String.new("raw_write");
            result.children.push(ptr);
            result.children.push(self.expression(expr.children[1],element,true,items,entries,table,errors));
        } else {
            result.ty = element;
            result.name = String.new("raw_read");
            result.children.push(ptr);
        }
        return result;
    }

    fn assignment_place(var self, expr: SyntaxNode, items: Array<ModuleDecl>, entries: Array<Entry>,
                        var table: Queue, var errors: Array<Diagnostic>): Node {
        if expr.kind==15 { return self.assignment_place(expr.children[0],items,entries,table,errors); }
        if expr.kind==18 {
            let base = self.assignment_place(expr.children[0],items,entries,table,errors);
            if errors.len()!=0 { return base; }
            if table.types.find(base.ty)<table.types.instances.len() {
                return crate.members.field(expr,base,self.lexical,items,table.types,errors);
            }
        }
        if expr.kind==24 {
            let key = self.known(expr.children[0],items,entries,table.types);
            let owner = table.types.find(key);
            if owner<table.types.instances.len() && items[table.types.instances[owner].declaration].name.equals(String.new("$core_vec")) {
                var member = crate.captures.named(18,String.new("$index_write"),expr.span);
                member.children.push(crate.expressions.copy_node(expr.children[0]));
                var place = self.method(expr,member,String.new(""),items,entries,table,errors);
                place.parameter = 1;
                return place;
            }
        }
        return self.expression(expr,String.new(""),true,items,entries,table,errors);
    }

    fn project(var self, expr: SyntaxNode, items: Array<ModuleDecl>, entries: Array<Entry>,
               var table: Queue, var errors: Array<Diagnostic>): Node {
        let array = expr.kind==24;
        if array {
            let base = self.known(expr.children[0],items,entries,table.types);
            let owner = table.types.find(base);
            let text = base.equals(String.new("str"));
            if text || (owner<table.types.instances.len() && items[table.types.instances[owner].declaration].name.equals(String.new("$core_vec"))) {
                let probe = self.expression(expr.children[0],String.new(""),true,items,entries,table,errors);
                if errors.len()!=0 { return probe; }
                var member = crate.captures.named(18,String.new("at"),expr.span);
                member.children.push(crate.expressions.copy_node(expr.children[0]));
                if text { return self.text_method(expr,member,items,entries,table,errors); }
                let value = self.method(expr,member,String.new(""),items,entries,table,errors);
                if errors.len()!=0 || !table.types.canonical(value.ty,expr.span,errors).copyable { return value; }
                var copied = Node.new(13,expr.span);
                copied.name = String.new("explicit_copy");
                copied.ty = copy_name(value.ty);
                copied.children.push(value);
                return copied;
            }
        }
        var result = Node.new(if array {26} else {25},expr.span);
        let value = self.expression(expr.children[0],String.new(""),true,items,entries,table,errors);
        if errors.len()!=0 { return result; }
        let id = table.types.shape(value.ty);
        if !array && id==table.types.products.len() {
            if crate.poly_types.polymorphic(value.ty) && expr.names[0].at(0)!=36 {
                let member = crate.members.accessor(expr,String.new("get"));
                var call = SyntaxNode.new(19,site(expr.span));
                call.children.push(crate.expressions.copy_node(member));
                return self.method(call,member,String.new(""),items,entries,table,errors);
            }
            if table.auditing && table.types.find(value.ty)==table.types.instances.len() {
                return fail(expr.span,"E0351","unknown class or struct field",errors);
            }
            return crate.members.field(expr,value,self.lexical,items,table.types,errors);
        }
        result.children.push(value);
        if array {
            let index = self.expression(expr.children[1],String.new("usize"),true,items,entries,table,errors);
            if errors.len()!=0 { return result; }
            if id==table.types.products.len() || !table.types.products[id].array {
                return fail(expr.span,"E0315","indexing requires a fixed array",errors);
            }
            result.children.push(index);
        } else {
            if id==table.types.products.len() || table.types.products[id].array {
                return fail(expr.span,"E0900","member access requires an aggregate",errors);
            }
            let index = crate.hir.field_number(expr.names[0]);
            if index==18446744073709551615 { return fail(expr.span,"E0315","tuple field must be an integer index",errors); }
            if index>=table.types.products[id].length { return fail(expr.span,"E0315","tuple field out of bounds",errors); }
            result.slot = index;
        }
        result.ty = copy_name(table.types.products[id].fields[result.slot].name);
        return crate.modes.load(result,table.types);
    }

    fn bind_arm(var self, plan: crate.patterns.Plan, mode: u8, guard: bool, span: Span, types: crate.nominals.Registry,
                var output: Array<Node>, var errors: Array<Diagnostic>) {
        let start = self.bound.len();
        var i: usize = 0;
        while i<plan.names.len() && errors.len()==0 {
            var name = crate.expressions.copy_node(plan.names[i]);
            if guard { name.flags = 0; }
            let value = crate.hir.copy_place(plan.places[i]);
            let access: u8 = if (name.flags & 3)==3 {2} else {mode};
            self.pattern(name,value,access,false,false,start,span,types,output,errors);
            i += 1;
        }
    }

    fn pattern_root(self, source: SyntaxNode): usize {
        if source.kind==11 { return self.find(source.names[0]); }
        if source.kind==15 || source.kind==18 || source.kind==24 { return self.pattern_root(source.children[0]); }
        return self.locals.len();
    }

    fn matching(var self, expr: SyntaxNode, hint: String, context: bool, items: Array<ModuleDecl>, entries: Array<Entry>,
                var table: Queue, var errors: Array<Diagnostic>): Node {
        let first = self.locals.len();
        let value = self.expression(expr.children[0],String.new(""),true,items,entries,table,errors);
        if errors.len()!=0 { return Node.new(0,expr.span); }
        let place_root = crate.hir.root(value);
        let root = if place_root<self.locals.len() {place_root} else {self.pattern_root(expr.children[0])};
        let borrow = crate.patterns.has_reference(expr) || (root < self.locals.len() && (self.loops>0 || (self.locals[root].flags & 3)!=0 ||
            self.uses.later(self.locals[root].name,value.span)));
        if borrow && root==self.locals.len() && value.kind!=15 {
            return fail(expr.span,"E0382","borrowed match requires an existing place",errors);
        }
        let ty = table.types.canonical(value.ty,value.span,errors);
        if errors.len()!=0 { return Node.new(0,expr.span); }
        let mode: u8 = if borrow {1} else {0};
        var payload_owner: usize = 0;
        if value.kind==12 && self.locals[value.slot].parameter!=0 && self.loops==0 &&
           !crate.patterns.has_reference(expr) && !self.uses.later(self.locals[value.slot].name,value.span) {
            payload_owner = self.locals[value.slot].parameter;
        }
        var prelude: Array<Node> = [];
        var place = Node.new(0,expr.span);
        if borrow {
            let local = self.local(String.new("<match address>"),value.ty,1,expr.span,0,false,false);
            place = crate.hir.copy_place(value);
            var bind = unit(expr.span,17);
            bind.slot = local;
            bind.children.push(value);
            var statement = Node.new(6,expr.span);
            statement.children.push(bind);
            prelude.push(statement);
        } else {
            let local = self.local(String.new("<match value>"),value.ty,0,expr.span,0,false,false);
            self.locals[local].layout = value.layout;
            place = use_local(self.locals,local,expr.span);
            prelude.push(initialize(local,value,expr.span));
        }
        var coverage = crate.patterns.Coverage.new(place.ty,table.types,items);
        var matched = Node.new(35,expr.span);
        var diverges = true;
        var expected = copy_name(hint);
        var i: usize = 1;
        while i<expr.children.len() && errors.len()==0 {
            if coverage.complete { return fail(expr.children[i].span,"E0341","unreachable match arm",errors); }
            let start = self.locals.len();
            let scope = self.bound.len();
            let pattern = crate.expressions.copy_node(expr.children[i].children[0]);
            var plan = crate.patterns.Plan.new();
            var arm = Node.new(36,pattern.span);
            arm.children.push(plan.test(pattern,place,items,table.types,true,errors));
            if errors.len()!=0 { return Node.new(0,expr.span); }
            var bindings: Array<Node> = [];
            self.bind_arm(plan,mode,false,pattern.span,table.types,bindings,errors);
            // During provisional checking a parameter is still a view. Keep
            // the owner position for direct payloads that can be transferred
            // by this match. Explicit borrows and later reads stay borrowed.
            if errors.len()==0 && payload_owner!=0 {
                var j: usize = 0;
                while j<plan.places.len() {
                    let part = plan.places[j];
                    if part.kind==25 && part.children[0].kind==32 && part.children[0].children[0].kind==12 {
                        self.locals[start+j].declaration = payload_owner;
                    }
                    j += 1;
                }
            }
            arm.bits = bindings.len() as u128;
            if expr.children[i].children.len()==3 && errors.len()==0 {
                arm.flags = 1;
                let local = self.bound.len();
                let access: u8 = if !ty.copyable {1} else {mode};
                self.bind_arm(plan,access,true,pattern.span,table.types,arm.children,errors);
                arm.slot = arm.children.len()-1;
                let guard = self.expression(expr.children[i].children[1],String.new("bool"),true,items,entries,table,errors);
                while self.bound.len()>local { self.bound.pop(); }
                if errors.len()!=0 { return Node.new(0,expr.span); }
                if !crate.patterns.readonly(guard) { return fail(guard.span,"E0343","match guard must only read",errors); }
                arm.children.push(guard);
            } else { coverage.record(pattern,plan.variant,plan.total); }
            if errors.len()!=0 { return Node.new(0,expr.span); }
            drain(bindings,arm.children);
            let last = expr.children[i].children.len()-1;
            var body = self.branch(expr.children[i].children[last],expected,context,items,entries,table,errors);
            if errors.len()!=0 { return Node.new(0,expr.span); }
            crate.patterns.arm_storage(body,start,self.locals.len());
            if body.flags==0 {
                diverges = false;
                if context && expected.len()==0 { expected = copy_name(body.ty); }
            }
            while self.bound.len()>scope { self.bound.pop(); }
            arm.children.push(body);
            matched.children.push(arm);
            i += 1;
        }
        if !coverage.complete { return fail(expr.span,"E0340","non-exhaustive match; add an unguarded fallback pattern",errors); }
        let result_type = if context && expected.len()!=0 { copy_name(expected) } else { String.new("()") };
        matched.ty = copy_name(result_type);
        var final_value = Node.new(6,expr.span);
        final_value.children.push(matched);
        var block = Node.new(3,expr.span);
        if diverges { block.flags = 1; }
        block.ty = copy_name(result_type);
        storage(block,first,self.locals.len());
        drain(prelude,block.children);
        block.children.push(final_value);
        var result = Node.new(16,expr.span);
        result.ty = result_type;
        result.children.push(block);
        return result;
    }

    pub fn expression(var self, expr: SyntaxNode, hint: String, context: bool, items: Array<ModuleDecl>, entries: Array<Entry>,
                  var table: Queue, var errors: Array<Diagnostic>): Node {
        if errors.len()!=0 { return Node.new(0,expr.span); }
        let k = expr.kind;
        if (k==11 || k==18 || k==24 || k==15) && hint.len()>11 && hint.at(0)==36 {
            let weak_id = table.types.find(hint);
            if weak_id<table.types.instances.len() && table.types.instances[weak_id].arguments.len()==1 {
                let owner = table.types.instances[weak_id].declaration;
                if items[owner].name.equals(String.new("$core_weak")) {
                    let actual = self.known(expr,items,entries,table.types);
                    let target = crate.poly_types.name_of(table.types.instances[weak_id].arguments[0]);
                    if actual.equals(target) || table.types.subtype(target,actual) {
                        var ty = crate.captures.named(1,items[owner].name,expr.span);
                        ty.children.push(crate.expressions.copy_node(table.types.instances[weak_id].arguments[0]));
                        var creation = SyntaxNode.new(56,site(expr.span));
                        creation.children.push(ty);
                        creation.children.push(crate.expressions.copy_node(expr));
                        return self.construct(creation,hint,items,entries,table,errors);
                    }
                }
            }
        }
        if k!=37 && k!=44 && k!=39 && crate.poly_types.polymorphic(hint) {
            return self.coerce_class(expr,hint,items,entries,table,errors);
        }
        if k==39 {
            var prelude: Array<Node> = [];
            let block = self.block(expr.children[0],hint,context,false,prelude,items,entries,table,errors);
            var branch = Node.new(16,expr.span);
            branch.ty = copy_name(block.ty);
            branch.children.push(block);
            return branch;
        }
        if k==49 { return self.specialized_value(expr,hint,items,entries,table,errors); }
        if k==44 { return self.matching(expr,hint,context,items,entries,table,errors); }
        if k==15 { return self.expression(expr.children[0],hint,context,items,entries,table,errors); }
        if k==10 || k==20 || k==21 || k==22 || k==23 || (k==12 && expr.names[0].equals(String.new("-")) && expr.children[0].kind==10) {
            return literal(expr,hint,table.types.constants,errors);
        }
        var result = Node.new(0,expr.span);
        if k==11 {
            let id = self.find(expr.names[0]);
            if id < self.locals.len() { result = use_local(self.locals,id,expr.span); }
            else if crate.io_calls.callback(hint) && expr.names[0].equals(String.new("null")) {
                result.kind = 13;
                result.ty = copy_name(hint);
                result.name = String.new("raw_callback_null");
                var zero = Node.new(10,expr.span);
                zero.ty = String.new("usize");
                result.children.push(zero);
            } else {
                let value = table.types.constants.find(expr.names[0]);
                if value.error!=0 {
                    let receiver = self.find(String.new("this"));
                    if receiver<self.locals.len() {
                        let ty = table.types.find(self.locals[receiver].ty);
                        if ty<table.types.instances.len() {
                            let owner = table.types.instances[ty].declaration;
                            var field: usize = 0;
                            while field<items[owner].nodes.len() {
                                if items[owner].nodes[field].kind==54 && items[owner].nodes[field].names[0].equals(expr.names[0]) {
                                    let base = use_local(self.locals,receiver,expr.span);
                                    let accessed = crate.members.field(expr,base,self.lexical,items,table.types,errors);
                                    same(hint,accessed.ty,expr.span,errors);
                                    return accessed;
                                }
                                field += 1;
                            }
                        }
                    }
                }
                if value.error!=0 {
                    var item: usize = 0;
                    while item<items.len() {
                        if items[item].node_tag==11 && items[item].name.equals(expr.names[0]) {
                            let declared = table.types.resolve(items,items[item].nodes[0],0,errors);
                            if errors.len()!=0 { return result; }
                            var constant = self.expression(items[item].nodes[1],declared.name,true,items,entries,table,errors);
                            same(hint,constant.ty,expr.span,errors);
                            constant.span = site(expr.span);
                            return constant;
                        }
                        item += 1;
                    }
                    let function = lookup(entries,expr.names[0]);
                    if function<entries.len() {
                        let supplied: Array<SyntaxNode> = [];
                        return self.function_value(expr.span,function,supplied,hint,items,entries,table,errors);
                    }
                    return unknown(expr.span,"unknown value '",expr.names[0],errors);
                }
                result.kind = 10;
                result.ty = if value.ty==12 {String.new("bool")} else {integer_name(value.ty)};
                result.bits = value.raw;
            }
        } else if (k==12 || k==18) && raw_projection(expr) {
            result = self.dereference(expr,expr,false,items,entries,table,errors);
        } else if k==12 && (expr.names[0].equals(String.new("&")) || expr.names[0].equals(String.new("&var"))) {
            if self.unsafe_depth==0 { return fail(expr.span,"E0500","raw operation requires an explicit unsafe block (unsafe* { ... })",errors); }
            let mutable = expr.names[0].equals(String.new("&var"));
            if raw_projection(expr.children[0]) {
                let ptr = self.raw_place(expr.children[0],mutable,items,entries,table,errors);
                if errors.len()!=0 { return result; }
                if !crate.io_calls.pointer(ptr.ty) || (mutable && !crate.io_calls.writable(ptr.ty)) {
                    return fail(expr.span,"E0503","invalid raw address permission",errors);
                }
                let key = crate.poly_types.prefixed(if mutable {"*true"} else {"*false"},crate.io_calls.element(ptr.ty));
                same(hint,key,expr.span,errors);
                if ptr.ty.equals(key) { return ptr; }
                return crate.io_calls.cast(ptr,key,expr.span,self.unsafe_depth,table.types,items,errors);
            }
            let child = self.expression(expr.children[0],String.new(""),true,items,entries,table,errors);
            if errors.len()!=0 { return result; }
            let id = crate.hir.root(child);
            if id>=self.locals.len() || !table.types.memory_type(child.ty,items) {
                return fail(expr.span,"E0502","raw address requires an existing addressable plain-data place",errors);
            }
            if mutable && (self.locals[id].flags & 4)==0 { return crate.hir.immutable(self.locals,child,errors); }
            result.kind = 13;
            result.ty = crate.poly_types.prefixed(if mutable {"*true"} else {"*false"},child.ty);
            result.name = if mutable {String.new("raw_addr_mut")} else {String.new("raw_addr")};
            result.children.push(child);
        } else if k==12 {
            let child = self.expression(expr.children[0],hint,true,items,entries,table,errors);
            if errors.len()!=0 { return result; }
            if child.kind==12 && expr.names[0].equals(String.new("$capture_view")) { return child; }
            let valid = if expr.names[0].equals(String.new("-")) { integer(child.ty)<6 || child.ty.equals(String.new("f32")) || child.ty.equals(String.new("f64")) }
                else { expr.names[0].equals(String.new("!")) && (integer(child.ty)<12 || child.ty.equals(String.new("bool"))) };
            if !valid { return fail(expr.span,"E0311","operator is not available for this type",errors); }
            result.kind = 13;
            result.ty = copy_name(child.ty);
            result.name = copy_name(expr.names[0]);
            result.children.push(child);
        } else if k==13 { result = self.binary(expr,hint,items,entries,table,errors); }
        else if k==19 || k==50 { result = self.call(expr,hint,false,items,entries,table,errors); }
        else if k==37 || k==38 { result = self.control(expr,hint,context,items,entries,table,errors); }
        else if k==14 {
            if raw_projection(expr.children[0]) {
                let store = self.dereference(expr,expr.children[0],true,items,entries,table,errors);
                same(hint,store.ty,expr.span,errors);
                return store;
            }
            if expr.children[0].kind==24 && expr.names[0].equals(String.new("=")) {
                let base = self.known(expr.children[0].children[0],items,entries,table.types);
                let owner = table.types.find(base);
                if owner<table.types.instances.len() && items[table.types.instances[owner].declaration].name.equals(String.new("$core_vec")) {
                    var member = crate.captures.named(18,String.new("set"),expr.children[0].span);
                    member.children.push(crate.expressions.copy_node(expr.children[0].children[0]));
                    var call = SyntaxNode.new(19,site(expr.span));
                    call.children.push(member);
                    call.children.push(crate.expressions.copy_node(expr.children[0].children[1]));
                    call.children.push(crate.expressions.copy_node(expr.children[1]));
                    return self.call(call,hint,false,items,entries,table,errors);
                }
            }
            if expr.children[0].kind==18 {
                let field = expr.children[0];
                let key = self.known(field.children[0],items,entries,table.types);
                if crate.poly_types.polymorphic(key) && field.names[0].at(0)!=36 {
                    let member = crate.members.accessor(field,expr.names[0]);
                    var call = SyntaxNode.new(19,site(expr.span));
                    call.children.push(crate.expressions.copy_node(member));
                    call.children.push(crate.expressions.copy_node(expr.children[1]));
                    return self.method(call,member,hint,items,entries,table,errors);
                }
            }
            let place = self.assignment_place(expr.children[0],items,entries,table,errors);
            if errors.len()!=0 { return result; }
            let root = crate.hir.root(place);
            if place.kind==31 {
                if !expr.names[0].equals(String.new("=")) {
                    return fail(expr.span,"E0396","stored readonly borrow only supports rebinding",errors);
                }
                if root>=self.locals.len() || (self.locals[root].flags & 4)==0 {
                    return crate.hir.immutable(self.locals,place.children[0],errors);
                }
                let rhs = self.expression(expr.children[1],place.ty,true,items,entries,table,errors);
                if errors.len()!=0 { return result; }
                let owner = crate.hir.root(rhs);
                if owner<self.locals.len() && self.locals[owner].parameter!=0 && (self.locals[owner].flags & 3)==0 {
                    self.requests.push(self.locals[owner].parameter-1);
                }
                let value = self.stored(rhs,expr.children[1].span,true,table.types,errors);
                if !place.children[0].ty.equals(value.ty) {
                    return fail(value.span,"E0396","incompatible static storage or callable ABI modes",errors);
                }
                result.kind = 21;
                result.name = String.new("=");
                result.ty = String.new("()");
                result.children.push(crate.hir.copy_place(place.children[0]));
                result.children.push(value);
                return result;
            }
            if place.kind==12 {
                let ty = table.types.canonical(place.ty,place.span,errors);
                if self.locals[root].parameter==0 || !ty.copyable {
                    if (self.locals[root].flags & 4)==0 { return fail(expr.span,"E0382","rebinding an alias requires a `var` binding",errors); }
                    if !expr.names[0].equals(String.new("=")) {
                        return fail(expr.span,"E0382","compound assignment through an alias is not supported; update the original place",errors);
                    }
                    let value = self.expression(expr.children[1],place.ty,true,items,entries,table,errors);
                    if errors.len()!=0 { return result; }
                    let other = crate.hir.root(value);
                    if other>=self.locals.len() { return fail(expr.span,"E0382","rebinding an alias requires an existing place",errors); }
                    if (self.locals[root].flags & 3)==2 && (self.locals[other].flags & 4)==0 {
                        return crate.hir.immutable(self.locals,value,errors);
                    }
                    result.kind = 17;
                    result.slot = root;
                    result.ty = String.new("()");
                    result.children.push(value);
                    return result;
                }
            }
            if !crate.hir.mutable_result(place) && (root>=self.locals.len() || (self.locals[root].flags & 4)==0) {
                return crate.hir.immutable(self.locals,place,errors);
            }
            let op = copy_name(expr.names[0]);
            let shift = op.equals(String.new("<<=")) || op.equals(String.new(">>="));
            let expected = if shift {String.new("")} else {copy_name(place.ty)};
            let value = self.expression(expr.children[1],expected,true,items,entries,table,errors);
            let bitwise = shift || op.equals(String.new("&=")) || op.equals(String.new("|=")) || op.equals(String.new("^="));
            if !op.equals(String.new("=")) && (!numeric(place.ty) || (bitwise && integer(place.ty)>=12) || (shift && integer(value.ty)>=12)) {
                return fail(expr.span,"E0311","invalid compound assignment",errors);
            }
            result.kind = 21;
            result.name = copy_name(expr.names[0]);
            result.ty = String.new("()");
            if errors.len()!=0 { return result; }
            if place.kind==11 && root<self.targets.len() && table.types.callable_index(place.ty)<table.types.callables.len() {
                // A later assignment also constrains earlier calls and copies,
                // including calls before the assignment on a loop back edge.
                // Source identities survive speculative job rollback.
                var sources = self.sources(place);
                var j = sources.ids.len();
                sources.include(self.sources(value));
                while j<sources.ids.len() {
                    let anchor = self.locals[root].span;
                    var request = Node.new(4,anchor);
                    request.slot = sources.ids[j];
                    self.hints.push(request);
                    j += 1;
                }
                self.targets[root] = sources;
            }
            if op.equals(String.new("=")) && (place.kind==25 || place.kind==26) && root<self.locals.len() &&
               self.locals[root].parameter!=0 && place.children[0].kind==12 &&
               table.types.shape(place.children[0].ty)<table.types.products.len() {
                let stored = self.stored(value,expr.children[1].span,false,table.types,errors);
                if stored.kind==30 {
                    var rule = Node.new(2,place.span);
                    rule.slot = place.slot;
                    rule.parameter = self.locals[root].parameter;
                    self.hints.push(rule);
                }
                result.children.push(place);
                result.children.push(stored);
                return result;
            }
            if op.equals(String.new("=")) && place.kind==25 && root<self.locals.len() {
                let owner = table.types.find(place.children[0].ty);
                if owner<table.types.instances.len() && table.types.instances[owner].handle &&
                   (place.children[0].kind==11 || place.children[0].kind==12) {
                    let child = if crate.modes.borrowed(value) {self.stored(value,expr.children[1].span,true,table.types,errors)}
                        else {value};
                    let nested = table.feedback && child.layout!=0 && child.layout!=place.layout;
                    if nested || (!place.ty.equals(child.ty) && crate.modes.compatible(place.ty,child.ty,table.types)) {
                        let layout = table.types.refine_field(owner,self.locals[root].layout,place.slot,child.ty,child.layout);
                        self.locals[root].layout = layout;
                        // The pattern binding and the ABI parameter refer to
                        // the same aggregate when the pattern is a single name.
                        let parameter = self.locals[root].parameter;
                        if parameter!=0 && root>0 && self.locals[root-1].slot==parameter &&
                           self.locals[root-1].ty.equals(self.locals[root].ty) {
                            self.locals[root-1].layout = layout;
                        }
                        if child.kind==30 {
                            var location: usize = 0;
                            while location<self.constructed.len() {
                                if self.constructed[location].slot==root {
                                    let origin = self.constructed[location];
                                    var request = Node.new(0,origin.span);
                                    request.slot = place.slot;
                                    request.ty = copy_name(self.locals[root].ty);
                                    self.hints.push(request);
                                }
                                location += 1;
                            }
                        }
                        var destination = crate.hir.copy_place(place);
                        destination.ty = copy_name(child.ty);
                        destination.children[0].layout = layout;
                        result.children.push(destination);
                    } else { result.children.push(place); }
                    result.children.push(child);
                    return result;
                }
            }
            result.children.push(place);
            result.children.push(value);
        } else if k==25 {
            let target = table.types.resolve(items,expr.children[1],0,errors);
            let value = self.expression(expr.children[0],String.new(""),true,items,entries,table,errors);
            if errors.len()!=0 { return result; }
            if crate.io_calls.pointer(value.ty) || crate.io_calls.pointer(target.name) {
                let converted = crate.io_calls.cast(value,target.name,expr.span,self.unsafe_depth,table.types,items,errors);
                same(hint,converted.ty,expr.span,errors);
                return converted;
            }
            let valid = (numeric(value.ty) && numeric(target.name)) ||
                ((value.ty.equals(String.new("char")) || value.ty.equals(String.new("bool"))) && integer(target.name)<12) ||
                (integer(value.ty)==6 && target.name.equals(String.new("char")));
            if !valid { return fail(expr.span,"E0312","invalid cast",errors); }
            result.kind = 22;
            result.ty = copy_name(target.name);
            result.children.push(value);
        } else if k==16 && expr.children.len()==0 { result = unit(expr.span,10); }
        else if k==16 || k==17 { result = self.product(expr,hint,items,entries,table,errors); }
        else if k==59 { result = self.named_value(expr,hint,items,entries,table,errors); }
        else if k==56 { result = self.construct(expr,hint,items,entries,table,errors); }
        else if k==18 || k==24 {
            if k==18 && expr.children[0].kind==49 {
                let last = expr.children[0].children.len()-1;
                if expr.children[0].children[last].kind==11 {
                    let owner = crate.nominals.definition(items,expr.children[0].children[last].names[0]);
                    if owner < items.len() && items[owner].node_tag==10 {
                        return self.variant(expr,expr,false,owner,hint,items,entries,table,errors);
                    }
                }
            }
            if k==18 && expr.children[0].kind==11 && self.find(expr.children[0].names[0])==self.locals.len() {
                let owner = crate.nominals.definition(items,expr.children[0].names[0]);
                if owner < items.len() && items[owner].node_tag==10 {
                    return self.variant(expr,expr,false,owner,hint,items,entries,table,errors);
                }
            }
            if k==18 && (expr.children[0].kind==11 || expr.children[0].kind==49) {
                let base = expr.children[0];
                let path = if base.kind==11 {crate.expressions.copy_node(base)} else {crate.expressions.copy_node(base.children[base.children.len()-1])};
                if path.kind==11 && self.find(path.names[0])==self.locals.len() {
                    let name = crate.environment.qualified(path.names[0],expr.names[0]);
                    if lookup(entries,name)<entries.len() {
                        var reference = SyntaxNode.new(49,site(expr.span));
                        reference.children.push(crate.expressions.copy_node(expr));
                        return self.specialized_value(reference,hint,items,entries,table,errors);
                    }
                }
            }
            result = self.project(expr,items,entries,table,errors);
        }
        else { return fail(expr.span,"E0900","unsupported expression in provisional HIR",errors); }
        if hint.len()!=0 && !result.diverges() && !crate.modes.compatible(hint,result.ty,table.types) {
            crate.contract_text.compare(hint,result.ty,expr.span,table.types,errors);
        }
        return result;
    }

    // These edges select a new slot only when a possible observer is
    // still used. MIR remains responsible for proving the actual origins.
    fn track_inputs(var self, value: Node, local: usize) {
        var j: usize = 0;
        while j<value.children.len() {
            let arg = value.children[j];
            if arg.kind==18 && arg.children[0].kind==11 {
                var input = Node.new(0,value.span);
                input.slot = local;
                input.parameter = arg.children[0].slot;
                self.retained_inputs.push(input);
            }
            j += 1;
        }
    }

    // The handle observes its inputs and their retained owners. A sibling
    // can still need the same object at its last named use in a nested block.
    fn track_task_inputs(var self, args: Node, handle: usize) {
        var owners: Array<usize> = [];
        var i: usize = 0;
        while i<args.children.len() {
            let arg = args.children[i];
            if arg.kind==18 {
                let root = crate.hir.root(arg.children[0]);
                if root<self.alias_roots.len() { owners.push(self.alias_roots[root]); }
            }
            i += 1;
        }
        i = 0;
        let count = self.retained_inputs.len();
        while i<owners.len() {
            let owner = owners[i]+0;
            var j: usize = 0;
            while j<count {
                let edge = self.retained_inputs[j];
                if edge.slot==owner && !crate.provenance.contains(owners,edge.parameter) { owners.push(edge.parameter); }
                j += 1;
            }
            var input = Node.new(0,args.span);
            input.slot = handle;
            input.parameter = owner;
            self.retained_inputs.push(input);
            i += 1;
        }
    }

    fn binding(var self, source: SyntaxNode, parent: Span, items: Array<ModuleDecl>, entries: Array<Entry>,
               var table: Queue, var errors: Array<Diagnostic>): Node {
        let pattern = crate.expressions.copy_node(source.children[0]);
        if crate.patterns.refutable(pattern) { return fail(pattern.span,"E0344","binding requires an irrefutable pattern",errors); }
        let change = (source.flags & 1)!=0 || (pattern.flags & 1)!=0;
        if pattern.kind==28 && change {
            let previous = self.find(pattern.names[0]);
            if previous < self.readonly.len() && self.readonly[previous] {
                return fail(pattern.span,"E0317","cannot redeclare a read-only parameter as mutable; use a different local name",errors);
            }
        }
        var hint = String.new("");
        if source.children.len()==3 {
            let resolved = table.types.resolve(items,source.children[1],0,errors);
            hint = copy_name(resolved.name);
        }
        let rhs = source.children[source.children.len()-1];
        var value = self.expression(rhs,hint,true,items,entries,table,errors);
        if errors.len()!=0 { return Node.new(0,parent); }
        if change && indexed(rhs) && !table.types.canonical(value.ty,rhs.span,errors).copyable {
            value = self.assignment_place(rhs,items,entries,table,errors);
            if errors.len()!=0 { return Node.new(0,parent); }
        }
        var block = unit(pattern.span,3);
        if value.diverges() { block.flags = 1; }
        let shape = table.types.shape(value.ty);
        let id = table.types.find(value.ty);
        let owned = (id < table.types.instances.len() && !table.types.instances[id].ty.copyable) ||
            table.types.task_index(value.ty)<table.types.tasks.len();
        let aggregate = shape < table.types.products.len() && (table.types.products[shape].array || !table.types.products[shape].ty.copyable);
        let source_root = crate.hir.root(value);
        let destructured = (pattern.kind==40 || pattern.kind==41) && source_root < self.locals.len() &&
            (self.loops>0 || (self.locals[source_root].flags & 3)!=0 || self.uses.later(self.locals[source_root].name,value.span));
        let explicit = pattern.kind==28 && (pattern.flags & 2)!=0;
        if pattern.kind==28 && !explicit && named_choice(value,table.types) {
            let slot = self.local(pattern.names[0],value.ty,if change {6} else {1},pattern.span,0,true,!change);
            self.locals[slot].layout = value.layout;
            var arm: usize = 1;
            while arm<=2 {
                let input = value.children[arm].children[0].children[0];
                if change && (self.locals[input.slot].flags & 4)==0 { return crate.hir.immutable(self.locals,input,errors); }
                if input.kind==11 {
                    var origin = Node.new(0,input.span);
                    origin.slot = slot;
                    origin.parameter = input.slot;
                    self.retained_inputs.push(origin);
                }
                var borrow = unit(input.span,17);
                borrow.slot = slot;
                borrow.children.push(crate.hir.copy_place(input));
                value.children[arm].children[0].children[0] = borrow;
                value.children[arm].ty = String.new("()");
                arm += 1;
            }
            value.ty = String.new("()");
            value.layout = 0;
            var choice = Node.new(6,pattern.span);
            choice.children.push(value);
            return choice;
        }
        if explicit && source_root>=self.locals.len() && value.kind!=15 && !crate.modes.borrowed(value) {
            return fail(value.span,"E0382","explicit ref requires an existing local place",errors);
        }
        let returned = crate.modes.returned(value);
        let borrow = explicit || ((source_root < self.locals.len() || returned!=0) && (owned || aggregate || destructured));
        let scope = self.bound.len();
        if borrow {
            if change && returned!=2 && (source_root>=self.locals.len() || (self.locals[source_root].flags & 4)==0) {
                return crate.hir.immutable(self.locals,value,errors);
            }
            let mode: u8 = if change {2} else {1};
            let original = forwarded_root(value);
            let binding = self.locals.len()+1;
            if pattern.kind==28 && value.kind==15 && returned!=0 && value.children.len()>1 &&
               id<table.types.instances.len() && table.types.instances[id].handle {
                self.track_inputs(value,binding);
            }
            let temp = self.local(String.new("<pattern view>"),value.ty,mode,value.span,0,false,false);
            self.locals[temp].layout = value.layout;
            let place = use_local(self.locals,temp,value.span);
            var view = unit(value.span,17);
            view.slot = temp;
            view.children.push(value);
            var evaluation = Node.new(6,pattern.span);
            evaluation.children.push(view);
            block.children.push(evaluation);
            self.pattern(pattern,place,mode,change,false,scope,pattern.span,table.types,block.children,errors);
            if pattern.kind==28 && original<temp && self.locals.len()==temp+2 {
                let root = self.alias_roots[original]+0;
                self.alias_roots[temp+1] = root;
            }
        } else {
            let temp = self.local(String.new("<binding value>"),value.ty,0,pattern.span,0,false,false);
            self.locals[temp].layout = value.layout;
            if table.types.callable_index(value.ty)<table.types.callables.len() {
                let sources = self.sources(value);
                self.targets[temp] = sources;
            }
            if value.kind==27 && pattern.kind==28 {
                var created = Node.new(0,value.span);
                created.slot = self.locals.len();
                self.constructed.push(created);
            }
            if pattern.kind==28 && value.layout!=0 && (value.kind==15 || value.kind==27) &&
               id<table.types.instances.len() && table.types.instances[id].handle {
                self.track_inputs(value,temp+1);
            }
            if pattern.kind==28 && value.kind==14 && value.name.equals(String.new("task_spawn")) {
                self.track_task_inputs(value.children[1],temp+1);
            }
            block.children.push(initialize(temp,value,pattern.span));
            let place = use_local(self.locals,temp,pattern.span);
            self.pattern(pattern,place,0,change,false,scope,pattern.span,table.types,block.children,errors);
        }
        var nested = unit(pattern.span,16);
        nested.children.push(block);
        var statement = Node.new(6,parent);
        statement.children.push(nested);
        return statement;
    }

    // Promotion is scoped, but the final MIR local must remain writable.
    // Non-copy owners need a short read loan to check initialization.
    fn promote(var self, source: SyntaxNode, types: crate.nominals.Registry, var errors: Array<Diagnostic>): Node {
        let value = source.children[0];
        let name = value.names[0];
        let id = self.find(name);
        if id==self.locals.len() { return fail(value.span,"E0317","owner promotion requires an existing owner",errors); }
        if (self.locals[id].flags & 3)!=0 {
            var error = Diagnostic.new("E0317",String.new("cannot promote a borrowed binding"),site(value.span));
            var note = String.new("`");
            note.append_string(name);
            note.append("` refers to a value owned elsewhere; declare it as `var ");
            note.append_string(name);
            note.append("` here (for a parameter, `var ");
            note.append_string(name);
            note.append(": T`) to change it");
            error.notes.push(DiagnosticNote.new(site(self.locals[id].span),note));
            errors.push(error);
            return Node.new(0,value.span);
        }
        if self.readonly[id] {
            return fail(value.span,"E0317","cannot promote a read-only parameter; use a different local name",errors);
        }
        if (self.locals[id].flags & 4)==0 {
            self.promotions.push(id);
            self.promoted.push(id);
            let flags = self.locals[id].flags | 4;
            self.locals[id].flags = flags;
        }
        let local = use_local(self.locals,id,value.span);
        let ty = types.canonical(local.ty,value.span,errors);
        if errors.len()!=0 || ty.copyable { return local; }
        let temp = self.local(String.new("<promotion check>"),local.ty,1,value.span,0,false,false);
        var borrow = unit(value.span,17);
        borrow.slot = temp;
        borrow.children.push(local);
        var statement = Node.new(6,source.span);
        statement.children.push(borrow);
        var block = unit(source.span,3);
        storage(block,temp,temp+1);
        block.children.push(statement);
        var nested = unit(source.span,16);
        nested.children.push(block);
        return nested;
    }

    // A write into an owning field keeps the destination layout. Install
    // the local alias only after the old value has been cleaned up and the
    // store has succeeded. Normal loan liveness protects the field.
    fn field_binding(var self, expr: Node, table: Queue, var statements: Array<Node>) {
        if expr.kind==21 && expr.name.equals(String.new("=")) {
            self.installed(expr.children[0],expr.children[1],table.types,statements);
        } else if expr.kind==15 && expr.declaration<table.facts.stores.len() {
            let effect = table.facts.stores[expr.declaration];
            if effect.input==0 || effect.guard!=0 || effect.input>expr.children.len() || effect.receiver>expr.children.len() { return; }
            let argument = expr.children[effect.receiver-1];
            if argument.kind!=18 || argument.flags!=2 { return; }
            let holder = argument.children[0];
            let key = table.types.find(holder.ty);
            if key>=table.types.instances.len() || effect.field>=table.types.instances[key].fields.len() { return; }
            var place = Node.new(25,holder.span);
            place.ty = table.types.field_type(key,holder.layout,effect.field);
            place.slot = effect.field;
            place.layout = table.types.inner(holder.layout,effect.field);
            place.children.push(crate.hir.copy_place(holder));
            self.installed(place,expr.children[effect.input-1],table.types,statements);
        }
    }

    fn installed(var self, place: Node, value: Node, types: crate.nominals.Registry, var statements: Array<Node>) {
        if place.kind!=25 || value.kind!=11 || !place.ty.equals(value.ty) ||
           place.layout!=value.layout || !self.future.needed(value.span) { return; }
        let key = types.find(value.ty);
        let parent = types.find(place.children[0].ty);
        if key>=types.instances.len() || !types.instances[key].handle || types.instances[key].ty.copyable ||
           types.instances[key].ty.name.at(0)==36 ||
           (self.loops!=0 && !self.uses.later(self.locals[value.slot].name,value.span)) ||
           parent>=types.instances.len() || !types.instances[parent].handle { return; }
        let holder = field_root(place);
        if holder>=self.locals.len() || holder==value.slot || self.locals[holder].parameter!=0 { return; }
        let owner = self.locals[value.slot];
        if owner.parameter!=0 || owner.name.len()==0 || owner.name.at(0)==60 || self.find(owner.name)!=value.slot { return; }
        let mutable = (owner.flags & 4)!=0;
        let binding = copy_name(owner.name);
        let alias = self.local(binding,value.ty,if mutable {6} else {1},value.span,0,true,!mutable);
        self.locals[alias].layout = value.layout;
        self.installations[alias] = value.slot;
        self.alias_roots[alias] = holder;
        var view = unit(value.span,17);
        view.slot = alias;
        view.children.push(crate.hir.copy_place(place));
        var statement = Node.new(6,value.span);
        statement.children.push(view);
        statements.push(statement);
    }

    fn store_arm(var self, span: Span, place: Node, value: Node, types: crate.nominals.Registry): Node {
        var block = unit(span,3);
        let scope = self.bound.len();
        let start = self.locals.len();
        var extra: Array<Node> = [];
        self.installed(place,value,types,extra);
        while self.bound.len()>scope { self.bound.pop(); }
        storage(block,start,self.locals.len());
        var assignment = unit(span,21);
        assignment.name = String.new("=");
        assignment.children.push(crate.hir.copy_place(place));
        assignment.children.push(crate.hir.copy_place(value));
        var statement = Node.new(6,span);
        statement.children.push(assignment);
        block.children.push(statement);
        drain(extra,block.children);
        return block;
    }

    // Expand only a conditional store with a complete effect summary. Ordinary calls
    // still execute their own body. The condition runs exactly once.
    fn guarded_store(var self, expr: Node, table: Queue): Node {
        if expr.kind==21 {
            let place = expr.children[0];
            let choice = expr.children[1];
            if !expr.name.equals(String.new("=")) || place.kind!=25 || place.children[0].kind!=11 ||
               !named_choice(choice,table.types) || choice.children[1].children[0].children[0].kind!=11 ||
               choice.children[2].children[0].children[0].kind!=11 { return Node.new(0,expr.span); }
            var split = unit(expr.span,19);
            split.children.push(crate.hir.copy_place(choice.children[0]));
            var arm: usize = 1;
            while arm<=2 {
                let value = choice.children[arm].children[0].children[0];
                let block = self.store_arm(expr.span,place,value,table.types);
                split.children.push(block);
                arm += 1;
            }
            return split;
        }
        if expr.declaration>=table.facts.stores.len() { return Node.new(0,expr.span); }
        let effect = table.facts.stores[expr.declaration];
        let n = expr.children.len();
        if effect.guard==0 || effect.guard>n || effect.receiver>n || effect.input>n || effect.other>n {
            return Node.new(0,expr.span);
        }
        let argument = expr.children[effect.receiver-1];
        if argument.kind!=18 || argument.flags!=2 || argument.children[0].kind!=11 { return Node.new(0,expr.span); }
        let holder = argument.children[0];
        let key = table.types.find(holder.ty);
        if key>=table.types.instances.len() || effect.field>=table.types.instances[key].fields.len() { return Node.new(0,expr.span); }
        let guard = expr.children[effect.guard-1];
        if !guard.ty.equals(String.new("bool")) || !independent(guard) { return Node.new(0,expr.span); }
        var place = Node.new(25,holder.span);
        place.ty = table.types.field_type(key,holder.layout,effect.field);
        place.slot = effect.field;
        place.layout = table.types.inner(holder.layout,effect.field);
        place.children.push(crate.hir.copy_place(holder));
        var needed = false;
        var i: usize = 0;
        while i<n {
            if i+1==effect.input || i+1==effect.other {
                let value = expr.children[i];
                if value.kind!=11 || holder.slot==value.slot || self.locals[value.slot].parameter!=0 ||
                   value.layout!=place.layout || !value.ty.equals(place.ty) { return Node.new(0,expr.span); }
                if self.future.needed(value.span) { needed = true; }
            } else if i+1!=effect.guard && i+1!=effect.receiver {
                let arg = expr.children[i];
                if arg.kind!=18 || arg.flags!=2 || arg.children[0].kind!=11 ||
                   !crate.consume.effect_scalar(arg.children[0].ty) { return Node.new(0,expr.span); }
                var j: usize = 0;
                while j<i {
                    if expr.children[j].kind==18 && expr.children[j].children[0].slot==arg.children[0].slot {
                        return Node.new(0,expr.span);
                    }
                    j += 1;
                }
            }
            i += 1;
        }
        if !needed { return Node.new(0,expr.span); }
        var result = unit(expr.span,19);
        result.children.push(crate.hir.copy_place(guard));
        var yes = self.store_arm(expr.span,place,expr.children[effect.input-1],table.types);
        var no = if effect.other==0 { unit(expr.span,3) } else {
            self.store_arm(expr.span,place,expr.children[effect.other-1],table.types)
        };
        add_effects(yes,effect.effects,1,expr.children);
        add_effects(no,effect.effects,3,expr.children);
        result.children.push(yes);
        result.children.push(no);
        return result;
    }

    fn collect_exit(self, stmt: Node, arm: usize, var sources: Array<Node>) {
        if stmt.kind!=6 || stmt.children[0].kind!=17 { return; }
        let id = stmt.children[0].slot;
        let root = self.installations[id];
        if root==id || self.find(self.locals[root].name)!=root { return; }
        var j: usize = 0;
        while j<sources.len() && sources[j].slot!=root { j += 1; }
        if j==sources.len() {
            var pair = Node.new(0,stmt.span);
            pair.slot = root;
            pair.parameter = root;
            pair.declaration = root;
            sources.push(pair);
        }
        if arm==1 { sources[j].parameter = id; }
        else { sources[j].declaration = id; }
    }

    fn observed_owner(self, id: usize, span: Span): bool {
        if self.observed(id,span) { return true; }
        var i: usize = 0;
        while i<self.retained_inputs.len() {
            let input = self.retained_inputs[i];
            if input.parameter==id && input.slot<self.locals.len() {
                let name = self.locals[input.slot].name;
                if self.find(name)==input.slot && (self.uses.later(name,span) || self.observed(input.slot,span)) { return true; }
            }
            i += 1;
        }
        return false;
    }

    fn versionable(self, id: usize, types: crate.nominals.Registry): bool {
        if id>=self.locals.len() || (self.locals[id].flags & 4)==0 ||
           self.locals[id].slot!=0 || self.locals[id].parameter!=0 { return false; }
        let key = types.find(self.locals[id].ty);
        return key<types.instances.len() && types.instances[key].handle && !types.instances[key].ty.copyable &&
            self.locals[id].ty.at(0)!=36;
    }

    // Only descend into statement bodies. A binding hides its outer
    // namesake for the rest of the block, including nested branches.
    fn redirects(var self, expr: SyntaxNode, start: usize, types: crate.nominals.Registry,
                 var hidden: Array<Node>, var output: Array<Node>) {
        if expr.kind==14 && expr.names[0].equals(String.new("=")) && expr.children[0].kind==11 {
            let name = expr.children[0].names[0];
            let id = self.find(name);
            if id<start || !self.versionable(id,types) || (self.locals[id].flags & 3)!=0 { return; }
            let rhs = expr.children[1];
            var inner = false;
            var i: usize = 0;
            while i<hidden.len() {
                if hidden[i].name.equals(name) { return; }
                // A loop back edge alone never keeps an iteration-local
                // owner alive. Require a later read in its declaring block.
                if rhs.kind==11 && hidden[i].name.equals(rhs.names[0]) {
                    inner = self.uses.later_in(rhs.names[0],rhs.span,hidden[i].span.end);
                }
                i += 1;
            }
            if !self.observed_owner(id,expr.children[0].span) && !(inner && self.future.needed(rhs.span)) { return; }
            let original = use_local(self.locals,id,expr.span);
            let slot = self.local(name,original.ty,6,expr.span,0,true,false);
            self.locals[slot].layout = original.layout;
            self.alias_roots[slot] = id;
            var view = unit(expr.span,17);
            view.slot = slot;
            view.children.push(original);
            var statement = Node.new(6,expr.span);
            statement.children.push(view);
            output.push(statement);
        } else if expr.kind==37 || expr.kind==38 || expr.kind==39 || expr.kind==30 || expr.kind==31 {
            let scope = hidden.len();
            var j: usize = if expr.kind==37 || expr.kind==38 {1} else {0};
            while j<expr.children.len() {
                let child = expr.children[j];
                if child.kind==32 && child.children[0].kind==28 {
                    var binding = Node.new(0,expr.span);
                    binding.name = copy_name(child.children[0].names[0]);
                    hidden.push(binding);
                } else { self.redirects(child,start,types,hidden,output); }
                j += 1;
            }
            while hidden.len()>scope { hidden.pop(); }
        }
    }

    fn version(self, expr: SyntaxNode, start: usize, types: crate.nominals.Registry): usize {
        let missing = self.locals.len();
        if expr.kind!=14 || !expr.names[0].equals(String.new("=")) || expr.children[0].kind!=11 ||
           (expr.children[1].kind!=56 && !(expr.children[1].kind==19 && expr.children[1].children.len()==1 &&
           expr.children[1].children[0].kind==11)) { return missing; }
        let id = self.find(expr.children[0].names[0]);
        if !self.versionable(id,types) { return missing; }
        if (self.locals[id].flags & 3)==2 || (id>=start && self.observed_owner(id,expr.span)) { return id; }
        return missing;
    }

    // Merge the view of each source at normal exits. When an arm
    // skipped the store it still has the original owner in its slot.
    fn join_installations(var self, var expr: Node) {
        if expr.kind!=19 || !expr.ty.equals(String.new("()")) { return; }
        var sources: Array<Node> = [];
        var arm: usize = 1;
        while arm<expr.children.len() {
            let block = expr.children[arm];
            var i: usize = 0;
            while block.flags==0 && i<block.children.len() {
                let stmt = block.children[i];
                if stmt.kind==6 && stmt.children[0].kind==19 && stmt.children[0].children.len()==3 {
                    // Nested joins define their common slots on each normal exit.
                    let inner = stmt.children[0];
                    let side: usize = if inner.children[1].flags==0 {1} else {2};
                    let steps = inner.children[side].children;
                    var j: usize = 0;
                    while j<steps.len() {
                        if steps[j].kind==6 && steps[j].children[0].kind==17 {
                            let local = self.locals[steps[j].children[0].slot];
                            if local.span.source==inner.span.source && local.span.start==inner.span.start && local.span.end==inner.span.end {
                                self.collect_exit(steps[j],arm,sources);
                            }
                        }
                        j += 1;
                    }
                } else { self.collect_exit(stmt,arm,sources); }
                i += 1;
            }
            arm += 1;
        }
        if sources.len()==0 { return; }
        if expr.children.len()==2 { expr.children.push(unit(expr.span,3)); }
        var i: usize = 0;
        while i<sources.len() {
            let root = sources[i].slot;
            let name = copy_name(self.locals[root].name);
            let ty = copy_name(self.locals[root].ty);
            let mutable = (self.locals[root].flags & 4)!=0;
            let layout = self.locals[root].layout+0;
            let local = self.local(name,ty,if mutable {6} else {1},expr.span,0,true,!mutable);
            self.locals[local].layout = layout;
            self.installations[local] = root;
            arm = 1;
            while arm<3 {
                if expr.children[arm].flags==0 {
                    let input_slot = if arm==1 {sources[i].parameter} else {sources[i].declaration};
                    if input_slot!=root {
                        var origin = Node.new(0,expr.span);
                        origin.parameter = self.alias_roots[input_slot];
                        origin.slot = local;
                        self.retained_inputs.push(origin);
                    }
                    var borrow = unit(expr.span,17);
                    borrow.slot = local;
                    borrow.children.push(use_local(self.locals,input_slot,expr.span));
                    var statement = Node.new(6,expr.span);
                    statement.children.push(borrow);
                    expr.children[arm].children.push(statement);
                }
                arm += 1;
            }
            i += 1;
        }
    }

    pub fn block(var self, source: SyntaxNode, hint: String, context: bool, root: bool, var prelude: Array<Node>,
                 items: Array<ModuleDecl>, entries: Array<Entry>, var table: Queue, var errors: Array<Diagnostic>): Node {
        let scope = self.bound.len();
        let promoted = self.promotions.len();
        let start: usize = if root { 0 } else { self.locals.len() };
        var body = unit(source.span,3);
        var statements: Array<Node> = [];
        var i: usize = 0;
        while i < source.children.len() && errors.len()==0 {
            let k = source.children[i].kind;
            var statement = Node.new(6,source.span);
            if k==31 {
                let tail = context && i+1==source.children.len();
                let expr = source.children[i].children[0];
                if expr.kind==37 || expr.kind==38 || expr.kind==39 {
                    var hidden: Array<Node> = [];
                    self.redirects(expr,start,table.types,hidden,statements);
                }
                let version = self.version(expr,start,table.types);
                if version<self.locals.len() {
                    let ty = copy_name(self.locals[version].ty);
                    let init = self.expression(expr.children[1],ty,true,items,entries,table,errors);
                    if errors.len()!=0 { break; }
                    if self.locals[version].layout!=init.layout {
                        return fail(expr.span,"E0396","incompatible field storage on reassignment",errors);
                    }
                    let outer = version<start;
                    let name = if outer {String.new("<rebound owner>")} else {copy_name(expr.children[0].names[0])};
                    let slot = self.local(name,ty,4,expr.span,0,!outer,false);
                    self.locals[slot].layout = init.layout;
                    statements.push(initialize(slot,init,expr.span));
                    if outer {
                        self.lifted[slot] = version;
                        var view = unit(expr.span,17);
                        view.slot = version;
                        view.children.push(use_local(self.locals,slot,expr.span));
                        var redirect = Node.new(6,expr.span);
                        redirect.children.push(view);
                        statements.push(redirect);
                    }
                    i += 1;
                    continue;
                }
                let expected = if tail { copy_name(hint) } else { String.new("") };
                let value = self.expression(source.children[i].children[0],expected,tail,items,entries,table,errors);
                if errors.len()!=0 { break; }
                if tail && body.flags==0 { body.ty = copy_name(value.ty); }
                if value.diverges() { body.flags = 1; }
                statement.children.push(value);
            } else if k==32 {
                let previous = self.waits_for_input;
                self.waits_for_input = forwarded_wait(source,i);
                statement = self.binding(source.children[i],source.span,items,entries,table,errors);
                self.waits_for_input = previous;
                if errors.len()==0 && statement.children[0].diverges() { body.flags = 1; }
            } else if k==33 {
                statement.kind = 7;
                if source.children[i].children.len()>0 {
                    let expected = copy_name(self.result);
                    let value = self.expression(source.children[i].children[0],expected,true,items,entries,table,errors);
                    if errors.len()==0 && !value.diverges() {
                        self.result_layout = table.types.combine(self.result_layout,value.layout);
                        if table.feedback && table.types.callable_index(value.ty)<table.types.callables.len() {
                            let sources = self.sources(value);
                            self.outputs.include(sources);
                        }
                    }
                    if errors.len()==0 && !value.diverges() && !expected.equals(value.ty) &&
                       crate.modes.compatible(expected,value.ty,table.types) { self.result = copy_name(value.ty); }
                    statement.children.push(value);
                } else if !self.result.equals(String.new("()")) {
                    errors.push(Diagnostic.new("E0304",String.new("return without value requires unit result"),site(source.children[i].span)));
                }
                body.flags = 1;
            } else if k==43 {
                let value = self.promote(source.children[i],table.types,errors);
                statement.children.push(value);
            } else if k==36 {
                self.unsafe_depth += 1;
                var empty: Array<Node> = [];
                let inner = self.block(source.children[i].children[0],String.new(""),false,false,empty,items,entries,table,errors);
                self.unsafe_depth -= 1;
                if inner.flags==1 { body.flags = 1; }
                var nested = unit(source.children[i].span,16);
                nested.children.push(inner);
                statement.children.push(nested);
            } else if k==34 || k==35 {
                if self.loops==0 { errors.push(Diagnostic.new("E0305",String.new("loop control outside a loop"),site(source.children[i].span))); }
                statement.kind = if k==34 {8} else {9};
                body.flags = 1;
            } else {
                errors.push(Diagnostic.new("E0900",String.new("unsupported statement in provisional HIR"),site(source.children[i].span)));
            }
            // The name stays local, but its storage can be anchored at an
            // enclosing binding that still refers to this object on exit.
            if k==31 && errors.len()==0 && statement.children[0].kind==17 {
                let redirect = statement.children[0];
                let value = redirect.children[0];
                if redirect.slot<start && (value.kind==11 || value.kind==12) && self.versionable(redirect.slot,table.types) {
                    let owner = self.alias_roots[value.slot]+0;
                    if redirect.slot<self.lifted[owner] && (self.locals[owner].flags & 3)==0 &&
                       self.locals[owner].ty.equals(value.ty) { self.lifted[owner] = redirect.slot; }
                }
            }
            if k==31 && errors.len()==0 && (statement.children[0].kind==15 || statement.children[0].kind==21) {
                let guarded = self.guarded_store(statement.children[0],table);
                if guarded.kind==19 { statement.children[0] = guarded; }
            }
            if k==31 && errors.len()==0 && statement.children[0].kind==19 {
                self.join_installations(statement.children[0]);
            }
            if k==31 && errors.len()==0 && (statement.children[0].kind==21 || statement.children[0].kind==15) {
                var extra: Array<Node> = [];
                self.field_binding(statement.children[0],table,extra);
                statements.push(statement);
                drain(extra,statements);
            } else { statements.push(statement); }
            i += 1;
        }
        while self.bound.len()>scope { self.bound.pop(); }
        while self.promotions.len()>promoted {
            let id = self.promotions[self.promotions.len()-1];
            let flags = self.locals[id].flags & 251;
            self.locals[id].flags = flags;
            self.promotions.pop();
        }
        if context && body.flags==0 { same(hint,body.ty,body.span,errors); }
        var slot = start;
        while slot<self.locals.len() {
            if self.lifted[slot]>=start { storage(body,slot,slot+1); }
            slot += 1;
        }
        drain(prelude,body.children);
        drain(statements,body.children);
        return body;
    }
}

// Retry local storage constraints before promoting consuming parameters.
// Discard every provisional job and deferred error created by this attempt.
// The existing queue prefix and its concrete IDs must remain unchanged.
fn declaration(f: SyntaxNode, initial: Entry, items: Array<ModuleDecl>, entries: Array<Entry>,
               var table: Queue, var errors: Array<Diagnostic>): Node {
    let jobs = table.jobs.len();
    let audits = table.audits.len();
    let constraints = table.constraints.len();
    let scheduled = table.scheduled.len();
    let deferred = table.ownership_errors.len();
    let warnings = table.warnings.len();
    let callbacks = table.callbacks.len();
    let instances = table.types.instances.len();
    let products = table.types.products.len();
    let layouts = table.types.layouts.len();
    let markers = table.types.markers.len();
    let descriptors = table.types.descriptors.len();
    let signatures = table.types.callables.len();
    let tasks = table.types.tasks.len();
    var entry = duplicate(initial);
    var hints: Array<Node> = [];
    var attempt: usize = 0;
    while attempt<64 {
        var requests: Array<usize> = [];
        let known = hints.len();
        let result = check_modes(f,entry,items,entries,table,requests,hints,errors);
        if requests.len()==0 && hints.len()==known { return result; }
        var i: usize = 0;
        while i<requests.len() {
            let id = requests[i];
            entry.modes[id] = if (f.children[id].flags & 1)!=0 {2} else {1};
            i += 1;
        }
        errors.clear();
        while table.jobs.len()>jobs { table.jobs.pop(); }
        while table.constraints.len()>constraints { table.constraints.pop(); }
        while table.audits.len()>audits { table.audits.pop(); }
        while table.scheduled.len()>scheduled { table.scheduled.pop(); }
        while table.callbacks.len()>callbacks { table.callbacks.pop(); table.sites.pop(); }
        while table.warnings.len()>warnings { table.warnings.pop(); }
        while table.ownership_errors.len()>deferred { table.ownership_errors.pop(); }
        while table.types.instances.len()>instances { table.types.instances.pop(); }
        while table.types.layouts.len()>layouts { table.types.layouts.pop(); }
        while table.types.products.len()>products { table.types.products.pop(); }
        while table.types.markers.len()>markers { table.types.markers.pop(); }
        while table.types.tasks.len()>tasks { table.types.tasks.pop(); }
        while table.types.callables.len()>signatures { table.types.callables.pop(); }
        while table.types.descriptors.len()>descriptors { table.types.descriptors.pop(); }
        attempt += 1;
    }
    return fail(f.span,"E0396","local storage mode inference did not converge",errors);
}

fn check_modes(f: SyntaxNode, entry: Entry, items: Array<ModuleDecl>, entries: Array<Entry>,
               var table: Queue, var requests: Array<usize>, var hints: Array<Node>, var errors: Array<Diagnostic>): Node {
    let count = entry.types.len()-1;
    if f.children.len()!=count+2 || f.children[count+1].kind!=30 { return fail(f.span,"E0300","function body required",errors); }
    let result_name = copy_name(entry.types[count].name);
    var checker = Checker.new(result_name);
    var h: usize = 0;
    while h<hints.len() {
        checker.hints.push(crate.hir.copy_place(hints[h]));
        h += 1;
    }
    var prelude: Array<Node> = [];
    checker.lexical = crate.members.owner(items[entry.declaration].name);
    checker.uses.collect(f.children[count+1]);
    checker.future.collect(f.children[count+1],f.children[count+1]);
    checker.parameters(f,entry,f.children[count+1].span,table.types,prelude,errors);
    if errors.len()!=0 { return Node.new(0,f.span); }
    let body = checker.block(f.children[count+1],String.new(""),false,true,prelude,items,entries,table,errors);
    if checker.hints.len()>h {
        while h<checker.hints.len() {
            hints.push(crate.hir.copy_place(checker.hints[h]));
            h += 1;
        }
        return Node.new(0,f.span);
    }
    if checker.requests.len()!=0 {
        var i: usize = 0;
        while i<checker.requests.len() { requests.push(checker.requests[i]); i += 1; }
        return Node.new(0,f.span);
    }
    if errors.len()!=0 { return Node.new(0,f.span); }
    if !entry.types[count].name.equals(String.new("()")) && body.flags==0 {
        return fail(f.span,"E0302","non-unit function must explicitly return on every path",errors);
    }
    var i: usize = 0;
    while i<checker.promoted.len() {
        let id = checker.promoted[i];
        let flags = checker.locals[id].flags | 4;
        checker.locals[id].flags = flags;
        i += 1;
    }
    i = 0;
    while i<checker.locals.len() && errors.len()==0 {
        table.schedule(checker.locals[i].ty,f.span,items,entries,errors);
        if checker.locals[i].layout!=0 && errors.len()==0 && !table.auditing {
            table.schedule_drop(checker.locals[i],items,entries,errors);
        }
        i += 1;
    }
    table.schedule(entry.types[count].name,f.span,items,entries,errors);
    if errors.len()!=0 { return Node.new(0,f.span); }
    var result = Node.new(1,f.span);
    result.flags = f.flags & 1;
    result.name = copy_name(entry.name);
    result.ty = copy_name(checker.result);
    result.layout = checker.result_layout;
    result.slot = count;
    drain(checker.locals,result.children);
    result.children.push(body);
    if !table.auditing {
        let generic = crate.signatures.generic_count(items[entry.declaration].nodes[0].children)!=0;
        table.facts.record(result,entry,f,generic,table.first,errors);
        if table.feedback { table.outputs.push(checker.outputs.duplicate()); }
    }
    return result;
}

// A factory body may be scheduled after its caller. Bind the concrete
// target numbers only once the pass has populated the complete queue.
fn resolve_pending(var value: Node, table: Queue, var errors: Array<Diagnostic>) {
    if value.kind==38 && value.declaration!=0 {
        let ids = table.pending_calls[value.declaration-1].ids;
        var name = String.new("");
        var i: usize = 0;
        while i<ids.len() {
            let id = table.resolve_identity(ids[i]);
            if id>=table.first+table.jobs.len() {
                errors.push(Diagnostic.new("E0397",String.new("function pointer source is not yet instantiated"),site(value.span)));
                return;
            }
            if i!=0 { name.append(","); }
            crate.diagnostic.append_number(name,id);
            i += 1;
        }
        value.name = name;
        value.declaration = 0;
    }
    pending_list(value.children,table,errors);
}

fn pending_list(var nodes: Array<Node>, table: Queue, var errors: Array<Diagnostic>) {
    var reverse: Array<Node> = [];
    while nodes.len()>0 {
        match nodes.pop() {
            Option.Some(node)=>{reverse.push(node);},
            Option.None=>{assert(false);},
        };
    }
    while reverse.len()>0 {
        let span = Span.new(0,0,0);
        var current = Node.new(0,span);
        match reverse.pop() {
            Option.Some(node)=>{ current = node; },
            Option.None=>{ assert(false); },
        };
        if errors.len()==0 { resolve_pending(current,table,errors); }
        nodes.push(current);
    }
}

fn pass(items: Array<ModuleDecl>, entries: Array<Entry>, var table: Queue, var functions: Array<Node>, var errors: Array<Diagnostic>) {
    var i: usize = 0;
    var first: usize = 0;
    while first < entries.len() && !entries[first].template { first += 1; }
    table.first = first;
    table.warnings.clear();
    table.outputs.clear();
    table.pending_calls.clear();
    table.defaults(items,entries,errors);
    if errors.len()!=0 { return; }
    var main = entries.len();
    while i < entries.len() && !entries[i].template {
        if entries[i].name.equals(String.new("main")) { main = i; }
        var failures: Array<Diagnostic> = [];
        let f = declaration(items[entries[i].declaration].nodes[0],entries[i],items,entries,table,failures);
        if failures.len()==0 { functions.push(f); }
        else {
            match failures.pop() {
                Option.Some(d)=>{ errors.push(d); },
                Option.None=>{ assert(false); },
            };
        }
        i += 1;
    }
    i = 0;
    while i < table.jobs.len() {
        let source = crate.expressions.copy_node(table.jobs[i].body);
        let entry = duplicate(table.jobs[i].entry);
        var failures: Array<Diagnostic> = [];
        let f = declaration(source,entry,items,entries,table,failures);
        if failures.len()==0 { functions.push(f); }
        else {
            match failures.pop() {
                Option.Some(d)=>{ errors.push(d); },
                Option.None=>{ assert(false); },
            };
        }
        i += 1;
    }
    if table.pending_calls.len()!=0 { pending_list(functions,table,errors); }
    var deferred: Array<Diagnostic> = [];
    while table.ownership_errors.len()>0 {
        match table.ownership_errors.pop() {
            Option.Some(d)=>{deferred.push(d);},
            Option.None=>{assert(false);},
        };
    }
    while deferred.len()>0 {
        match deferred.pop() {
            Option.Some(d)=>{errors.push(d);},
            Option.None=>{assert(false);},
        };
    }
    if errors.len()==0 {
        table.auditing = true;
        let first = table.jobs.len();
        i = 0;
        while i < table.audits.len() + (table.jobs.len()-first) {
            let queued = i>=table.audits.len();
            let id = if queued {first+(i-table.audits.len())} else {i};
            let source = if queued { crate.expressions.copy_node(table.jobs[id].body) }
                else { crate.expressions.copy_node(table.audits[id].body) };
            let entry = if queued { duplicate(table.jobs[id].entry) } else { duplicate(table.audits[id].entry) };
            var failures: Array<Diagnostic> = [];
            let checked = declaration(source,entry,items,entries,table,failures);
            if failures.len()!=0 {
                var message = String.new("generic body is not valid under its declared constraints: ");
                message.append_string(failures[0].message);
                errors.push(Diagnostic.new("E0373",message,site(failures[0].span)));
                break;
            }
            i += 1;
        }
    }
    if main < entries.len() && ((items[entries[main].declaration].nodes[0].flags & 32)!=0 || entries[main].types.len()!=1 ||
        (!entries[main].types[0].name.equals(String.new("()")) && !entries[main].types[0].name.equals(String.new("i32")))) {
        errors.push(Diagnostic.new("E0303",String.new("main must be safe, have no parameters and return () or i32"),site(items[entries[main].declaration].span)));
    }
}

// Declaration IDs and consumption facts persist across retries. New
// specializations and all provisional trees belong to the current pass.
pub fn check(items: Array<ModuleDecl>, var entries: Array<Entry>, var table: Queue, var functions: Array<Node>, var errors: Array<Diagnostic>) {
    // Type-check every branch, including unselected constant branches.
    // Evaluation itself short-circuits and reports arithmetic faults only
    // for executed operations.
    var constant: usize = 0;
    while constant<items.len() {
        let item = items[constant];
        if item.node_tag==11 {
            let declared = table.types.resolve(items,item.nodes[0],0,errors);
            if errors.len()!=0 { return; }
            let empty = String.new("()");
            var checker = Checker.new(empty);
            let checked = checker.expression(item.nodes[1],declared.name,true,items,entries,table,errors);
            if errors.len()!=0 { return; }
        }
        constant += 1;
    }
    table.facts.prepare(items);
    let shapes = table.types.products.len();
    let signatures = table.types.callables.len();
    let tasks = table.types.tasks.len();
    let instances = table.types.instances.len();
    var round: usize = 0;
    while round<64 {
        pass(items,entries,table,functions,errors);
        if !table.facts.propagate() {
            crate.shared_calls.verify(functions,table.callbacks,table.sites,errors);
            return;
        }
        table.remaining -= 1;
        table.callbacks.clear();
        table.sites.clear();
        while errors.len()>0 { errors.pop(); }
        while functions.len()>0 { functions.pop(); }
        while table.scheduled.len()>0 { table.scheduled.pop(); }
        while table.jobs.len()>0 { table.jobs.pop(); }
        while table.audits.len()>0 { table.audits.pop(); }
        while table.ownership_errors.len()>0 { table.ownership_errors.pop(); }
        while table.types.tasks.len()>tasks { table.types.tasks.pop(); }
        while table.types.descriptors.len()>0 { table.types.descriptors.pop(); }
        table.constraints.clear();
        while table.types.markers.len()>0 { table.types.markers.pop(); }
        while table.types.callables.len()>signatures { table.types.callables.pop(); }
        table.types.layouts.clear();
        while table.types.products.len()>shapes { table.types.products.pop(); }
        while table.types.instances.len()>instances { table.types.instances.pop(); }
        table.auditing = false;
        var i: usize = 0;
        while i < entries.len() && !entries[i].template {
            var next = duplicate(entries[i]);
            table.facts.apply(next);
            entries.set(i,next);
            i += 1;
        }
        round += 1;
    }
    let span = if items.len()==0 {Span.new(0,0,0)} else {site(items[0].span)};
    errors.push(Diagnostic.new("E0395",String.new("result contracts did not converge"),span));
}

// A result can name storage inside an argument. Once its access mode
// is known, passing that result to another borrower requires no owner
// temporary. Rebuild the queue since destructor order can change.
fn learn_views(items: Array<ModuleDecl>, entries: Array<Entry>, var table: Queue,
               functions: Array<Node>, var errors: Array<Diagnostic>): bool {
    var graphs: Array<crate.flow.Builder> = [];
    var edges = crate.calls.Edges.new();
    var i: usize = 0;
    while i<functions.len() {
        var graph = crate.flow.Builder.new();
        graph.lower(functions[i],table.types);
        if !crate.structure.validate(graph,i,functions,table.types,items,errors) { return false; }
        crate.reachability.prune(graph,table.types,items);
        let effect = crate.flow.dependencies(graph,functions[i].flags!=0,edges);
        graphs.push(graph);
        i += 1;
    }
    var facts: Array<crate.returns.Fact> = [];
    var failures: Array<crate.returns.Failure> = [];
    crate.returns.infer(graphs,edges,table.types,facts,failures);
    // Report any failure through the normal result diagnostic path.
    if failures.len()!=0 { return false; }
    var next: Array<crate.specialize.Requirement> = [];
    var changed = false;
    i = 0;
    while i<facts.len() {
        if facts[i].origins.len()!=0 || facts[i].components.len()!=0 || functions[i].layout!=0 || table.outputs[i].ids.len()!=0 {
            let input = if i<table.first {duplicate(entries[i])} else {duplicate(table.jobs[i-table.first].entry)};
            let layouts: Array<usize> = [];
            var item = crate.specialize.Requirement.new(input,layouts);
            if facts[i].origins.len()!=0 { item.access = if facts[i].readonly {1} else {2}; }
            let declared = input.types[input.types.len()-1].name;
            if !declared.equals(functions[i].ty) && crate.modes.compatible(declared,functions[i].ty,table.types) {
                item.result = copy_name(functions[i].ty);
            }
            item.layout = functions[i].layout;
            item.sources = table.outputs[i].duplicate();
            if item.access!=0 || item.result.len()!=0 || item.layout!=0 || item.sources.ids.len()!=0 {
                let prior = table.result_index(input);
                if prior==table.returned.len() || table.returned[prior].access!=item.access || table.returned[prior].layout!=item.layout ||
                   !table.returned[prior].sources.same(item.sources) || !table.returned[prior].result.equals(item.result) { changed = true; }
                next.push(item);
            }
        }
        i += 1;
    }
    if next.len()!=table.returned.len() { changed = true; }
    if changed { table.returned = next; }
    return changed;
}

// Apply representation constraints only after completing a typed pass.
// Layout IDs live in the shared type registry. Jobs and caller-local IDs
// are rebuilt for each new queue. No verified MIR is published here.
pub fn feedback(items: Array<ModuleDecl>, entries: Array<Entry>, var table: Queue,
                var functions: Array<Node>, var errors: Array<Diagnostic>) {
    var first = true;
    while table.remaining>0 && errors.len()==0 {
        var changed = first && functions.len()>0;
        first = false;
        var i: usize = 0;
        while i<functions.len() {
            let input = if i<table.first {duplicate(entries[i])} else {duplicate(table.jobs[i-table.first].entry)};
            if table.learn(input,functions[i]) { changed = true; }
            i += 1;
        }
        if !changed { changed = learn_views(items,entries,table,functions,errors); }
        if !changed { return; }
        table.remaining -= 1;
        if table.remaining==0 { return; }
        functions.clear();
        table.callbacks.clear();
        table.sites.clear();
        table.scheduled.clear();
        table.jobs.clear();
        table.audits.clear();
        table.constraints.clear();
        table.ownership_errors.clear();
        table.auditing = false;
        pass(items,entries,table,functions,errors);
        if errors.len()!=0 { return; }
        crate.shared_calls.verify(functions,table.callbacks,table.sites,errors);
    }
}
