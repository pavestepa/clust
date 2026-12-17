// A closed class family lowers to an enum payload plus dispatch functions.
// Every generated expression uses a distinct synthetic source role.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.source.Span;
use crate.expressions.{copy_node,copy_name};
use crate.diagnostic.append_number;
use crate.captures.{named,header};
use crate.loader.site;
use crate.environment.{generated,qualified};
use crate.poly_types.{prefixed,change};
use crate.signatures.generic_count;

fn operation(index: usize): String {
    if index==0 { return String.new("get"); }
    if index==1 { return String.new("="); }
    if index==2 { return String.new("+="); }
    if index==3 { return String.new("-="); }
    if index==4 { return String.new("*="); }
    if index==5 { return String.new("/="); }
    return String.new("%=");
}

fn push_generics(nodes: Array<SyntaxNode>, var out: Array<SyntaxNode>) {
    var i: usize = 0;
    while i < nodes.len() && (nodes[i].kind==4 || nodes[i].kind==5) {
        out.push(copy_node(nodes[i]));
        i += 1;
    }
}

fn member(field: String, receiver: str, span: Span, role: usize): SyntaxNode {
    var result = named(18,field,span);
    result.children.push(named(11,String.new(receiver),span.source_origin().synthetic(role)));
    return result;
}

fn action(span: Span, name: String, types: SyntaxNode, args: Array<SyntaxNode>, field: String, op: usize): SyntaxNode {
    if field.len()>0 {
        let place = member(field,"$object",span.synthetic(12),8);
        if op==0 { return place; }
        var assign = named(14,operation(op),span.synthetic(13));
        assign.children.push(place);
        assign.children.push(copy_node(args[0]));
        return assign;
    }
    let callee = member(name,"$object",span.synthetic(14),8);
    var result = SyntaxNode.new(19,span.synthetic(15));
    if types.children.len()==0 { result.children.push(copy_node(callee)); }
    else { result.kind = 50; }
    var i: usize = 0;
    while i < args.len() { result.children.push(copy_node(args[i])); i += 1; }
    if types.children.len()>0 {
        var target = copy_node(types);
        target.children.push(callee);
        result.children.push(target);
    }
    return result;
}

pub class Family {
    pub name: String;
    pub poly: String;
    pub cases: String;
    pub span: Span;
    pub generics: Array<SyntaxNode>;
    pub targets: Array<SyntaxNode>;
    pub exposed: Array<SyntaxNode>;
    new(name: String, span: Span, parameters: Array<SyntaxNode>) {
        self.poly = prefixed("$poly$",name);
        self.cases = prefixed("$cases$",name);
        self.name = name;
        self.span = span;
        var generics: Array<SyntaxNode> = [];
        push_generics(parameters,generics);
        self.generics = generics;
        let targets: Array<SyntaxNode> = [];
        let exposed: Array<SyntaxNode> = [];
        self.targets = targets;
        self.exposed = exposed;
    }

    pub fn instance(self, name: String): SyntaxNode {
        var ty = named(1,name,self.span);
        crate.base_calls.arguments(self.generics,ty);
        return ty;
    }

    pub fn payload(self, var output: Array<ModuleDecl>) {
        var variants: Array<SyntaxNode> = [];
        push_generics(self.generics,variants);
        var i: usize = 0;
        while i < self.targets.len() {
            var variant = named(7,self.targets[i].names[0],self.span);
            variant.children.push(copy_node(self.targets[i]));
            variants.push(variant);
            i += 1;
        }
        output.push(generated(10,self.cases,variants,self.span));
        var nodes: Array<SyntaxNode> = [];
        push_generics(self.generics,nodes);
        var field = named(54,String.new("$value"),self.span);
        field.children.push(self.instance(self.cases));
        nodes.push(field);
        var init = SyntaxNode.new(52,site(self.span));
        var param = SyntaxNode.new(27,self.span.synthetic(1));
        param.children.push(named(28,String.new("$input"),self.span.synthetic(1)));
        param.children.push(self.instance(self.cases));
        init.children.push(param);
        var block = SyntaxNode.new(30,site(self.span));
        var stmt = SyntaxNode.new(31,site(self.span));
        var assign = named(14,String.new("="),self.span.synthetic(5));
        assign.children.push(member(String.new("$value"),"this",self.span.synthetic(3),2));
        assign.children.push(named(11,String.new("$input"),self.span.synthetic(4)));
        stmt.children.push(assign);
        block.children.push(stmt);
        init.children.push(block);
        nodes.push(init);
        output.push(generated(14,self.poly,nodes,self.span));
    }

    fn body(self, name: String, types: SyntaxNode, args: Array<SyntaxNode>, field: String, op: usize, mutable: bool): SyntaxNode {
        var choose = SyntaxNode.new(44,site(self.span));
        choose.children.push(member(String.new("$value"),"this",self.span,2));
        var i: usize = 0;
        while i < self.targets.len() {
            var arm = SyntaxNode.new(45,site(self.span));
            var pattern = named(47,self.cases,self.span);
            pattern.names.push(copy_name(self.targets[i].names[0]));
            var object = named(28,String.new("$object"),self.span);
            object.flags = if mutable { 3 } else { 2 };
            pattern.children.push(object);
            arm.children.push(pattern);
            arm.children.push(action(self.span,name,types,args,field,op));
            choose.children.push(arm);
            i += 1;
        }
        var ret = SyntaxNode.new(33,site(self.span));
        ret.children.push(choose);
        var result = SyntaxNode.new(30,site(self.span));
        result.children.push(ret);
        return result;
    }

    pub fn emit(self, method: SyntaxNode, field: String, op: usize, roots: Array<String>): ModuleDecl {
        var f = SyntaxNode.new(26,site(method.span));
        f.flags = method.flags & 243;
        push_generics(self.generics,f.children);
        push_generics(method.children,f.children);
        var types = SyntaxNode.new(49,self.span.synthetic(15));
        var args: Array<SyntaxNode> = [];
        let count = generic_count(method.children);
        let mutable = (method.children[count].flags & 1)!=0;
        let empty: Array<SyntaxNode> = [];
        var i: usize = 0;
        while i < count {
            if method.children[i].kind==4 {
                types.children.push(named(1,method.children[i].names[0],method.children[i].span));
            } else {
                types.children.push(named(11,method.children[i].names[0],method.children[i].span.synthetic(10)));
            }
            i += 1;
        }
        while i < method.children.len() && method.children[i].kind == 27 {
            var param = header(method.children[i]);
            let receiver = (param.flags & 2)!=0;
            var name = if receiver { String.new("this") } else { String.new("$arg") };
            if !receiver { append_number(name,i-count); }
            var binding = named(28,name,self.span);
            binding.flags = param.flags;
            param.children.push(binding);
            if receiver { param.children.push(self.instance(self.poly)); }
            else {
                args.push(named(11,name,self.span.synthetic(10)));
                param.children.push(change(method.children[i].children[1],roots,empty,method.children,false));
            }
            f.children.push(param);
            i += 1;
        }
        f.children.push(change(method.children[i],roots,empty,method.children,false));
        f.children.push(self.body(method.names[0],types,args,field,op,mutable));
        var nodes: Array<SyntaxNode> = [];
        nodes.push(f);
        return generated(12,qualified(self.poly,method.names[0]),nodes,self.span);
    }

    pub fn accessors(self, field: String, ty: SyntaxNode, roots: Array<String>, var output: Array<ModuleDecl>) {
        let numeric = crate.constants.integer_type(ty)<12 || (ty.kind==1 && ty.names.len()==1 &&
            (ty.names[0].equals(String.new("f32")) || ty.names[0].equals(String.new("f64"))));
        let end: usize = if numeric { 7 } else { 2 };
        var op: usize = 0;
        while op < end {
            var name = prefixed("$field$",operation(op));
            name.append("$");
            name.append_string(field);
            var f = named(26,name,self.span);
            var receiver = SyntaxNode.new(27,self.span.synthetic(30));
            receiver.flags = if op == 0 { 2 } else { 3 };
            f.children.push(receiver);
            if op!=0 {
                var arg = SyntaxNode.new(27,self.span.synthetic(31));
                arg.children.push(named(28,String.new("$argument"),self.span.synthetic(31)));
                arg.children.push(copy_node(ty));
                f.children.push(arg);
                f.children.push(SyntaxNode.new(2,site(self.span)));
            } else { f.children.push(copy_node(ty)); }
            output.push(self.emit(f,field,op,roots));
            op += 1;
        }
    }
}
