use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.{ModuleDecl, Binding, copy_path};
use crate.diagnostic.{Diagnostic, append_number};
use crate.loader.{site,contains};
use crate.expressions.{copy_node,copy_name};
use crate.captures.{Local,Captures,named,header,bind,find,signature,future};
use crate.environment.{generated,helper_name,qualified,parameter,same_type,function_node,target,owned,generic_types};

fn infer(value: SyntaxNode, locals: Array<Local>, items: Array<ModuleDecl>): SyntaxNode {
    let k = value.kind;
    if k == 11 {
        let i = find(locals,value.names[0]);
        if i < locals.len() { return copy_node(locals[i].ty); }
    }
    if k == 10 { return named(1,String.new("i32"),value.span); }
    if k == 20 { return named(1,String.new("f64"),value.span); }
    if k == 21 { return named(1,String.new("str"),value.span); }
    if k == 22 { return named(1,String.new("char"),value.span); }
    if k == 23 { return named(1,String.new("bool"),value.span); }
    if k == 56 || k == 59 { return copy_node(value.children[0]); }
    if k == 25 { return copy_node(value.children[1]); }
    if k == 13 {
        let op = value.names[0];
        if op.equals(String.new("==")) || op.equals(String.new("!=")) || op.equals(String.new("<")) ||
           op.equals(String.new(">")) || op.equals(String.new("<=")) || op.equals(String.new(">=")) ||
           op.equals(String.new("&&")) || op.equals(String.new("||")) { return named(1,String.new("bool"),value.span); }
    }
    if k == 12 {
        let child = infer(value.children[0],locals,items);
        if child.kind==0 { return child; }
        let op = value.names[0];
        if op.equals(String.new("&")) || op.equals(String.new("&var")) {
            var pointer = SyntaxNode.new(58,site(value.span));
            if op.equals(String.new("&var")) { pointer.flags = 1; }
            pointer.children.push(child);
            return pointer;
        }
        if op.equals(String.new("*")) && child.kind==58 { return copy_node(child.children[0]); }
        return child;
    }
    if k == 13 || k == 15 { return infer(value.children[0],locals,items); }
    if k == 19 && value.children[0].kind == 11 {
        let f = signature(items,locals,value.children[0]);
        if f.kind == 26 {
            let last = f.children.len()-1;
            return copy_node(f.children[if f.children[last].kind == 30 { last-1 } else { last }]);
        }
    }
    return SyntaxNode.new(0,site(value.span));
}

fn annotation_matches(ty: SyntaxNode, closure: SyntaxNode): bool {
    if ty.kind != 3 || (ty.flags & 1) != 0 || ((closure.flags & 1) != 0 && (ty.flags & 2) == 0) { return false; }
    if ty.children.len()+1 != closure.children.len() { return false; }
    var i: usize = 0;
    while i+1 < ty.children.len() {
        if closure.children[i].kind != 27 || closure.children[i].children.len() != 2 ||
           ((ty.children[i].flags & 8) != 0) != ((closure.children[i].flags & 1) != 0) ||
           !same_type(ty.children[i],closure.children[i].children[1]) { return false; }
        i += 1;
    }
    return same_type(ty.children[i],closure.children[i]);
}

pub fn copy_item(item: ModuleDecl, nodes: Array<SyntaxNode>): ModuleDecl {
    var attrs: Array<SyntaxNode> = [];
    var i: usize = 0;
    while i < item.attrs.len() { attrs.push(copy_node(item.attrs[i])); i += 1; }
    let imports: Array<Binding> = [];
    let children: Array<ModuleDecl> = [];
    return ModuleDecl.new(attrs,nodes,item.node_tag,copy_path(item.scope),imports,copy_name(item.name),item.hidden,false,children,site(item.span));
}

fn anonymous(node: SyntaxNode): bool {
    if node.kind == 53 { return true; }
    var i: usize = 0;
    while i < node.children.len() {
        if anonymous(node.children[i]) { return true; }
        i += 1;
    }
    return false;
}

class Lower {
    locals: Array<Local>;
    generics: Array<SyntaxNode>;
    owner: String;
    pub generated_items: Array<ModuleDecl>;
    new() {
        let locals: Array<Local> = [];
        let generics: Array<SyntaxNode> = [];
        let additions: Array<ModuleDecl> = [];
        self.locals = locals;
        self.generics = generics;
        self.owner = String.new("");
        self.generated_items = additions;
    }

    fn restore(var self, n: usize) {
        while self.locals.len() > n { self.locals.pop(); }
    }

    fn convert(var self, items: Array<ModuleDecl>, source: SyntaxNode, later: Array<String>, statement: SyntaxNode, var aliases: Array<SyntaxNode>, var errors: Array<Diagnostic>): SyntaxNode {
        let bound = statement.kind == 32 && statement.children[0].kind == 28;
        let typed = bound && statement.children.len() == 3;
        let function = self.visit(items,source,later,true,errors);
        if errors.len() > 0 { return SyntaxNode.new(0,site(source.span)); }
        var captures = Captures.new();
        captures.analyze(function,items,self.locals);
        var scoped = bound && captures.order.len() > 0 && (captures.mutated() || (typed && statement.children[1].kind == 3));
        var i: usize = 0;
        while i < captures.order.len() {
            let at = captures.order[i];
            let j = find(self.locals,captures.names[at]);
            if bound && self.locals[j].writable && contains(later,captures.names[at]) { scoped = true; }
            i += 1;
        }
        let helper = helper_name(scoped,source.span);
        let name = qualified(self.owner,helper);
        var generated_function = function_node(function,self.generics);
        var names: Array<String> = [];
        i = 0;
        while i < captures.order.len() {
            let at = captures.order[i];
            let j = find(self.locals,captures.names[at]);
            let change = contains(captures.writes,captures.names[at]);
            let location = site(captures.locations[at]);
            if self.locals[j].ty.kind == 0 {
                var message = String.new("capture '");
                message.append_string(captures.names[at]);
                message.append("' needs an explicit binding type");
                errors.push(Diagnostic.new("E0405",message,location));
                return SyntaxNode.new(0,site(source.span));
            }
            if scoped {
                if change && !self.locals[j].writable {
                    errors.push(Diagnostic.new("E0317",String.new("mutable capture requires write access"),location));
                    return SyntaxNode.new(0,site(source.span));
                }
                var alias = copy_name(helper);
                alias.append("$capture");
                append_number(alias,i);
                generated_function.children.push(parameter(captures.names[at],location,self.locals[j].ty,change));
                var binding = SyntaxNode.new(32,site(location));
                binding.flags = if change { 1 } else { 0 };
                var pattern = named(28,alias,location.synthetic(32));
                pattern.flags = if change { 3 } else { 2 };
                binding.children.push(pattern);
                binding.children.push(named(11,captures.names[at],location));
                aliases.push(binding);
                names.push(alias);
            } else if (change && (!self.locals[j].writable || self.locals[j].parameter)) ||
                      (self.locals[j].writable && contains(later,captures.names[at])) {
                var message = String.new("mutable capture '");
                message.append_string(captures.names[at]);
                message.append("' requires an exclusive local owner with no later outside use");
                errors.push(Diagnostic.new("E0405",message,location));
                return SyntaxNode.new(0,site(source.span));
            }
            i += 1;
        }
        let lowered = captures.substitute(function,scoped);
        if captures.order.len() > 0 && !scoped {
            return owned(items,lowered,captures,self.locals,self.owner,self.generics,self.generated_items,errors);
        }
        i = 0;
        while i < lowered.children.len() { generated_function.children.push(copy_node(lowered.children[i])); i += 1; }
        var nodes: Array<SyntaxNode> = [];
        nodes.push(generated_function);
        self.generated_items.push(generated(12,name,nodes,source.span));
        if scoped {
            if typed && !annotation_matches(statement.children[1],source) {
                errors.push(Diagnostic.new("E0405",String.new("scoped closure annotation must match its function signature"),site(statement.children[1].span)));
            }
            i = 0;
            while i < names.len() {
                let at = captures.order[i];
                let j = find(self.locals,captures.names[at]);
                let empty: Array<String> = [];
                let local = Local.new(copy_name(names[i]),copy_node(self.locals[j].ty),contains(captures.writes,captures.names[at]),
                    false,String.new(""),empty);
                self.locals.push(local);
                i += 1;
            }
            self.locals.push(Local.new(copy_name(statement.children[0].names[0]),SyntaxNode.new(2,site(source.span)),
                (statement.flags & 1) != 0,false,copy_name(name),names));
            return SyntaxNode.new(16,site(source.span));
        }
        return target(name,self.generics,source.span);
    }

    fn binding(var self, items: Array<ModuleDecl>, stmt: SyntaxNode, later: Array<String>, var body: SyntaxNode, var errors: Array<Diagnostic>) {
        let end = stmt.children.len()-1;
        let before = self.locals.len();
        let value = if stmt.children[end].kind == 53 {
            self.convert(items,stmt.children[end],later,stmt,body.children,errors)
        } else { self.visit(items,stmt.children[end],later,false,errors) };
        if errors.len() != 0 { return; }
        var result = header(stmt);
        result.children.push(copy_node(stmt.children[0]));
        if self.locals.len() == before {
            let ty = if end == 2 { copy_node(stmt.children[1]) } else { infer(value,self.locals,items) };
            bind(self.locals,stmt.children[0],ty,(stmt.flags & 1) != 0,false);
            if end == 2 { result.children.push(copy_node(stmt.children[1])); }
        }
        result.children.push(value);
        body.children.push(result);
    }

    fn block(var self, items: Array<ModuleDecl>, source: SyntaxNode, later: Array<String>, var errors: Array<Diagnostic>): SyntaxNode {
        let base = self.locals.len();
        var body = header(source);
        var i: usize = 0;
        while i < source.children.len() && errors.len() == 0 {
            var tail = copy_path(later);
            if anonymous(source.children[i]) {
                var j = i+1;
                while j < source.children.len() { future(source.children[j],tail); j += 1; }
            }
            if source.children[i].kind == 32 {
                self.binding(items,source.children[i],tail,body,errors);
            } else if source.children[i].kind == 43 {
                let j = find(self.locals,source.children[i].children[0].names[0]);
                if j < self.locals.len() {
                    if self.locals[j].helper.len() > 0 {
                        errors.push(Diagnostic.new("E0317",String.new("cannot promote a scoped borrowed closure"),site(source.children[i].children[0].span)));
                    } else {
                        let aliases: Array<String> = [];
                        let local = Local.new(copy_name(self.locals[j].name),copy_node(self.locals[j].ty),true,
                            self.locals[j].parameter,String.new(""),aliases);
                        self.locals.push(local);
                    }
                }
                body.children.push(copy_node(source.children[i]));
            } else { body.children.push(self.visit(items,source.children[i],tail,false,errors)); }
            i += 1;
        }
        self.restore(base);
        return body;
    }

    fn scoped_call(var self, items: Array<ModuleDecl>, source: SyntaxNode, index: usize, later: Array<String>, var errors: Array<Diagnostic>): SyntaxNode {
        let generic = self.generics.len() > 0;
        var result = header(source);
        var callee = target(self.locals[index].helper,self.generics,source.children[0].span);
        if generic { callee.span = site(source.span); }
        if generic { result.kind = 50; }
        else { result.children.push(copy_node(callee)); }
        var i: usize = 0;
        while i < self.locals[index].aliases.len() {
            result.children.push(named(11,self.locals[index].aliases[i],source.span.synthetic(32+i)));
            i += 1;
        }
        i = 1;
        while i < source.children.len() {
            result.children.push(self.visit(items,source.children[i],later,false,errors));
            i += 1;
        }
        if generic { result.children.push(callee); }
        return result;
    }

    fn visit(var self, items: Array<ModuleDecl>, source: SyntaxNode, later: Array<String>, inside: bool, var errors: Array<Diagnostic>): SyntaxNode {
        if errors.len() > 0 { return SyntaxNode.new(0,site(source.span)); }
        let kind = source.kind;
        if kind == 30 { return self.block(items,source,later,errors); }
        if kind == 53 && !inside {
            var aliases: Array<SyntaxNode> = [];
            return self.convert(items,source,later,source,aliases,errors);
        }
        if kind == 11 {
            let index = find(self.locals,source.names[0]);
            if index < self.locals.len() && self.locals[index].helper.len() > 0 {
                errors.push(Diagnostic.new("E0405",String.new("a closure borrowing mutable locals cannot escape its scope or be stored"),site(source.span)));
            }
        }
        if kind == 19 && source.children[0].kind == 11 {
            let j = find(self.locals,source.children[0].names[0]);
            if j < self.locals.len() && self.locals[j].helper.len() > 0 {
                return self.scoped_call(items,source,j,later,errors);
            }
        }
        if kind == 50 {
            let last = source.children.len()-1;
            let callee = source.children[last].children.len()-1;
            if source.children[last].children[callee].kind == 11 {
                let j = find(self.locals,source.children[last].children[callee].names[0]);
                if j < self.locals.len() && self.locals[j].helper.len() > 0 {
                    errors.push(Diagnostic.new("E0405",String.new("closure calls do not take type arguments"),site(source.span)));
                }
            }
        }
        let start = self.locals.len();
        let count = self.generics.len();
        if kind == 45 { bind(self.locals,source.children[0],SyntaxNode.new(0,site(source.span)),false,false); }
        var result = header(source);
        var i: usize = 0;
        while i < source.children.len() && errors.len() == 0 {
            let child = source.children[i].kind;
            if child == 27 && (source.children[i].flags & 2) == 0 {
                let ty = if source.children[i].children.len() == 2 { copy_node(source.children[i].children[1]) } else { SyntaxNode.new(0,site(source.span)) };
                bind(self.locals,source.children[i].children[0],ty,(source.children[i].flags & 1) != 0,true);
            }
            if child == 4 || child == 5 { self.generics.push(copy_node(source.children[i])); }
            if child == 30 && (kind == 53 || kind == 26 || kind == 52) {
                let empty: Array<String> = [];
                result.children.push(self.block(items,source.children[i],empty,errors));
            } else { result.children.push(self.visit(items,source.children[i],later,false,errors)); }
            i += 1;
        }
        self.restore(start);
        while self.generics.len() > count { self.generics.pop(); }
        return result;
    }

    pub fn item(var self, items: Array<ModuleDecl>, item: ModuleDecl, var errors: Array<Diagnostic>): ModuleDecl {
        let aggregate = item.node_tag == 14 || item.node_tag == 15 || item.node_tag == 19;
        if aggregate { self.owner = copy_name(item.name); }
        else { self.owner = String.new(""); }
        var nodes: Array<SyntaxNode> = [];
        let empty: Array<String> = [];
        var i: usize = 0;
        while i < item.nodes.len() && errors.len() == 0 {
            let kind = item.nodes[i].kind;
            if kind == 4 || kind == 5 { self.generics.push(copy_node(item.nodes[i])); }
            if (kind == 26 || kind == 52 || kind == 30) && anonymous(item.nodes[i]) {
                if aggregate {
                    var receiver = named(1,item.name,item.span);
                    generic_types(self.generics,receiver);
                    let writable = kind != 26 || (item.nodes[i].children[0].flags & 1) != 0;
                    let aliases: Array<String> = [];
                    self.locals.push(Local.new(String.new("this"),receiver,writable,true,String.new(""),aliases));
                }
                nodes.push(self.visit(items,item.nodes[i],empty,false,errors));
                self.restore(0);
            } else { nodes.push(copy_node(item.nodes[i])); }
            i += 1;
        }
        self.generics.clear();
        return copy_item(item,nodes);
    }
}

pub fn prepare(items: Array<ModuleDecl>, var output: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    var lower = Lower.new();
    var i: usize = 0;
    while i < items.len() && errors.len() == 0 {
        output.push(lower.item(items,items[i],errors));
        i += 1;
    }
    i = 0;
    while i < lower.generated_items.len() && errors.len() == 0 {
        var nodes: Array<SyntaxNode> = [];
        var j: usize = 0;
        while j < lower.generated_items[i].nodes.len() { nodes.push(copy_node(lower.generated_items[i].nodes[j])); j += 1; }
        output.push(copy_item(lower.generated_items[i],nodes));
        i += 1;
    }
}
