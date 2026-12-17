// Declaration-order independent constants. Resolve names in both branches
// before evaluating a selected expression. Only usize values are substituted
// into the lengths and const arguments of inherited signatures.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.source.Span;
use crate.loader.{site, before};
use crate.diagnostic.{Diagnostic, append_number};
use crate.captures.named;
use crate.expressions.copy_name;
use crate.integer.{Integer,literal};

pub fn order(items: Array<ModuleDecl>, var ids: Array<usize>, index: usize) {
    var pos = ids.len();
    ids.push(index);
    while pos > 0 && before(items[index].name,items[ids[pos-1]].name) {
        let previous = ids[pos-1]; ids[pos] = previous;
        pos -= 1;
    }
    ids[pos] = index;
}

pub fn integer_type(ty: SyntaxNode): u8 {
    if ty.kind != 1 || ty.names.len() != 1 || ty.children.len() != 0 { return 12; }
    var i: u8 = 0;
    while i < 12 {
        var name = if i < 6 { String.new("i") } else { String.new("u") };
        if i%6 == 5 { name.append("size"); }
        else { append_number(name,crate.integer.width(i) as usize); }
        if name.equals(ty.names[0]) { return i; }
        i += 1;
    }
    return 12;
}

fn invalid(): Integer { return Integer.new(0,0,255); }

pub fn parse(text: String, ty: u8, negative: bool): Integer {
    var end = text.len();
    if end >= 3 && text.at(end-3)==117 && text.at(end-2)==54 && text.at(end-1)==52 {
        if ty != 9 { return Integer.new(ty,0,7); }
        end -= 3;
    }
    var i: usize = 0;
    var base: u128 = 10;
    if end >= 2 && text.at(0)==48 {
        if text.at(1)==120 { base = 16; i = 2; }
        if text.at(1)==111 { base = 8; i = 2; }
        if text.at(1)==98 { base = 2; i = 2; }
    }
    var value: u128 = 0;
    let limit: u128 = 340282366920938463463374607431768211455;
    var count: usize = 0;
    while i < end {
        let c = text.at(i);
        i += 1;
        if c==95 { continue; }
        var digit: u128 = 16;
        if c >= 48 && c <= 57 { digit = (c-48) as u128; }
        else if c >= 65 && c <= 70 { digit = (c-55) as u128; }
        else if c >= 97 && c <= 102 { digit = (c-87) as u128; }
        if digit >= base || value > (limit-digit)/base { return Integer.new(ty,0,8); }
        value = value*base+digit;
        count += 1;
    }
    if count == 0 { return Integer.new(ty,0,8); }
    return literal(ty,value,negative);
}

fn binary(op: String): u8 {
    if op.equals(String.new("+")) { return 0; }
    if op.equals(String.new("-")) { return 1; }
    if op.equals(String.new("*")) { return 2; }
    if op.equals(String.new("/")) { return 3; }
    if op.equals(String.new("%")) { return 4; }
    if op.equals(String.new("&")) { return 5; }
    if op.equals(String.new("|")) { return 6; }
    if op.equals(String.new("^")) { return 7; }
    if op.equals(String.new("<<")) { return 8; }
    if op.equals(String.new(">>")) { return 9; }
    return 255;
}

fn fault(result: Integer, span: Span, var errors: Array<Diagnostic>): Integer {
    if result.error == 0 || result.error == 255 || errors.len()>0 { return Integer.new(result.ty,result.raw,result.error); }
    let code = if result.error == 2 || result.error >= 7 { "E0319" } else { "E0332" };
    let message = if result.error == 2 { "integer literal out of range" }
        else if result.error == 7 { "u64 literal requires a u64 context" }
        else if result.error == 8 { "integer literal exceeds 128 bits" }
        else if result.error == 4 { "constant evaluation failed: Arithmetic(DivisionByZero)" }
        else if result.error == 5 { "constant evaluation failed: Arithmetic(InvalidShift)" }
        else { "constant evaluation failed: Arithmetic(Overflow)" };
    errors.push(Diagnostic.new(code,String.new(message),site(span)));
    return Integer.new(result.ty,result.raw,result.error);
}

pub class Values {
    pub names: Array<String>;
    pub values: Array<Integer>;
    new() {
        let names: Array<String> = [];
        let values: Array<Integer> = [];
        self.names = names;
        self.values = values;
    }

    pub fn find(self, name: String): Integer {
        var i: usize = 0;
        while i < self.names.len() {
            if self.names[i].equals(name) { return Integer.new(self.values[i].ty,self.values[i].raw,self.values[i].error); }
            i += 1;
        }
        return invalid();
    }

    fn operand(self, node: SyntaxNode): u8 {
        if node.kind==23 { return 12; }
        if node.kind==11 {
            let value = self.find(node.names[0]);
            if value.error==0 { return value.ty; }
        }
        if node.kind==25 { return integer_type(node.children[1]); }
        if node.kind==10 && node.names[0].len()>=3 {
            let text = node.names[0];
            let n = text.len();
            if text.at(n-3)==117 && text.at(n-2)==54 && text.at(n-1)==52 { return 9; }
        }
        if node.kind==12 || node.kind==15 { return self.operand(node.children[0]); }
        if node.kind==13 {
            if binary(node.names[0])==255 { return 12; }
            let left = self.operand(node.children[0]);
            if left!=255 { return left; }
            return self.operand(node.children[1]);
        }
        return 255;
    }

    fn predicate(self, node: SyntaxNode, var errors: Array<Diagnostic>): Integer {
        let op = node.names[0];
        let and_op = op.equals(String.new("&&"));
        if and_op || op.equals(String.new("||")) {
            let first = self.eval(node.children[0],12,errors);
            if first.error!=0 || first.ty!=12 { return invalid(); }
            if and_op && first.raw==0 { return Integer.new(12,0,0); }
            if !and_op && first.raw!=0 { return Integer.new(12,1,0); }
            return self.eval(node.children[1],12,errors);
        }
        var ty = self.operand(node.children[0]);
        if ty==255 { ty = self.operand(node.children[1]); }
        if ty==255 { ty = 2; }
        let left = self.eval(node.children[0],ty,errors);
        let right = self.eval(node.children[1],ty,errors);
        if left.error!=0 || right.error!=0 || left.ty!=right.ty { return invalid(); }
        let order = left.compare(right);
        let yes = (op.equals(String.new("==")) && order.raw==1) ||
            (op.equals(String.new("!=")) && order.raw!=1) ||
            (op.equals(String.new("<")) && order.raw==0) ||
            (op.equals(String.new(">")) && order.raw==2) ||
            (op.equals(String.new("<=")) && order.raw!=2) ||
            (op.equals(String.new(">=")) && order.raw!=0);
        return Integer.new(12,if yes {1} else {0},0);
    }

    pub fn eval(self, expr: SyntaxNode, ty: u8, var errors: Array<Diagnostic>): Integer {
        if ty > 12 || errors.len() > 0 { return invalid(); }
        let kind = expr.kind;
        if kind==23 { return Integer.new(12,expr.flags as u128,0); }
        if kind==37 && expr.children.len()==3 {
            let condition = self.eval(expr.children[0],12,errors);
            if condition.error!=0 || condition.ty!=12 { return invalid(); }
            return self.eval(expr.children[if condition.raw==1 {1} else {2}],ty,errors);
        }
        if kind==39 || kind==31 { return self.eval(expr.children[0],ty,errors); }
        if kind==30 && expr.children.len()!=0 {
            var j: usize = 0;
            while j+1<expr.children.len() && errors.len()==0 {
                let ignored = self.eval(expr.children[j],2,errors);
                j += 1;
            }
            return self.eval(expr.children[j],ty,errors);
        }
        if kind==10 && ty==12 { return invalid(); }
        if kind == 10 { return fault(parse(expr.names[0],ty,false),expr.span,errors); }
        if kind == 11 { return self.find(expr.names[0]); }
        if kind == 15 { return self.eval(expr.children[0],ty,errors); }
        if kind == 12 {
            let negative = expr.names[0].equals(String.new("-"));
            if negative && ty<12 && expr.children[0].kind == 10 {
                return fault(parse(expr.children[0].names[0],ty,true),expr.span,errors);
            }
            let value = self.eval(expr.children[0],ty,errors);
            if value.error != 0 { return Integer.new(value.ty,value.raw,value.error); }
            if value.ty==12 && expr.names[0].equals(String.new("!")) { return Integer.new(12,1-value.raw,0); }
            if value.ty==12 { return invalid(); }
            if negative { return fault(value.negate(true),expr.span,errors); }
            if expr.names[0].equals(String.new("!")) { return value.complement(); }
        }
        if kind == 13 {
            let op = binary(expr.names[0]);
            if op==255 { return self.predicate(expr,errors); }
            if ty==12 { return invalid(); }
            let a = self.eval(expr.children[0],ty,errors);
            let b = self.eval(expr.children[1],ty,errors);
            if a.error != 0 || b.error != 0 || a.ty==12 || b.ty==12 { return invalid(); }
            return fault(a.binary(op,b,true),expr.span,errors);
        }
        if kind == 25 {
            let to = integer_type(expr.children[1]);
            let input = self.eval(expr.children[0],2,errors);
            if to < 12 && input.error == 0 && input.ty<12 { return input.convert(to); }
        }
        return invalid();
    }
}

pub fn number_node(value: Integer, span: Span): SyntaxNode {
    var name = String.new("");
    append_number(name,value.raw as usize);
    return named(10,name,span);
}

fn dependencies(node: SyntaxNode, var names: Array<SyntaxNode>, var errors: Array<Diagnostic>) {
    if errors.len() != 0 { return; }
    let kind = node.kind;
    if kind == 11 { names.push(named(11,node.names[0],node.span)); return; }
    if kind == 1 || kind == 3 || kind == 58 || kind == 10 || (kind >= 20 && kind <= 23) { return; }
    if kind == 30 {
        var i: usize = 0;
        while i < node.children.len() && errors.len() == 0 {
            if node.children[i].kind != 31 {
                errors.push(Diagnostic.new("E0330",String.new("constant branch must contain pure expressions"),site(node.children[i].span)));
                return;
            }
            dependencies(node.children[i].children[0],names,errors);
            i += 1;
        }
        return;
    }
    if kind != 2 && kind != 9 && kind != 12 && kind != 13 && (kind < 15 || kind > 18) &&
        kind != 24 && kind != 25 && kind != 37 && kind != 39 {
        errors.push(Diagnostic.new("E0330",String.new("operation is not allowed in a constant expression"),site(node.span)));
        return;
    }
    var i: usize = 0;
    while i < node.children.len() { dependencies(node.children[i],names,errors); i += 1; }
}

fn resolve(items: Array<ModuleDecl>, ids: Array<usize>, var state: Array<u8>, id: usize,
           depth: usize, var values: Values, var errors: Array<Diagnostic>) {
    if state[id] == 2 || errors.len() != 0 { return; }
    if state[id] == 1 {
        errors.push(Diagnostic.new("E0331",String.new("cycle in constant evaluation"),site(items[id].nodes[1].span)));
        return;
    }
    if depth >= 32 {
        errors.push(Diagnostic.new("E0334",String.new("constant dependency depth limit exceeded"),site(items[id].nodes[1].span)));
        return;
    }
    state[id] = 1;
    var names: Array<SyntaxNode> = [];
    dependencies(items[id].nodes[1],names,errors);
    dependencies(items[id].nodes[0],names,errors);
    var i: usize = 0;
    while i < names.len() && errors.len() == 0 {
        var j: usize = 0;
        while j < ids.len() && !items[ids[j]].name.equals(names[i].names[0]) { j += 1; }
        if j == ids.len() {
            var message = String.new("unknown constant '");
            message.append_string(names[i].names[0]);
            message.append("'");
            errors.push(Diagnostic.new("E0310",message,site(names[i].span)));
            return;
        }
        resolve(items,ids,state,ids[j],depth+1,values,errors);
        i += 1;
    }
    if errors.len() > 0 { return; }
    let ty = integer_type(items[id].nodes[0]);
    let scalar = ty<12 || (items[id].nodes[0].kind==1 && items[id].nodes[0].names[0].equals(String.new("bool")));
    let value = if scalar { values.eval(items[id].nodes[1],ty,errors) } else { invalid() };
    if scalar && value.error==0 && value.ty!=ty {
        let expected = if ty==12 { String.new("bool") } else { crate.hir.integer_name(ty) };
        let found = if value.ty==12 { String.new("bool") } else { crate.hir.integer_name(value.ty) };
        crate.hir.same(expected,found,items[id].nodes[1].span,errors);
    }
    values.names.push(copy_name(items[id].name));
    values.values.push(value);
    state[id] = 2;
}

pub fn evaluate(items: Array<ModuleDecl>, var values: Values, var errors: Array<Diagnostic>) {
    var state: Array<u8> = [];
    var ids: Array<usize> = [];
    var i: usize = 0;
    while i < items.len() {
        state.push(0);
        if items[i].node_tag == 11 {
            var j: usize = 0;
            while j < ids.len() {
                if items[i].name.equals(items[ids[j]].name) {
                    errors.push(Diagnostic.new("E0301",String.new("duplicate constant declaration"),site(items[i].span)));
                    return;
                }
                j += 1;
            }
            order(items,ids,i);
        }
        i += 1;
    }
    i = 0;
    while i < ids.len() && errors.len() == 0 { resolve(items,ids,state,ids[i],0,values,errors); i += 1; }
}
