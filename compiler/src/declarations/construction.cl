// Validation of source-level base constructor calls. Bit 0 represents paths
// without initialization and bit 1 represents paths with one initialization.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.loader.{contains, site};
use crate.source.Span;
use crate.expressions.copy_name;
use crate.diagnostic.Diagnostic;

fn bind(pattern: SyntaxNode, var names: Array<String>) {
    if pattern.kind == 28 { names.push(copy_name(pattern.names[0])); }
    if pattern.kind == 40 || pattern.kind == 41 || pattern.kind == 47 || pattern.kind == 48 {
        var i: usize = 0;
        while i < pattern.children.len() { bind(pattern.children[i],names); i += 1; }
    }
}

fn base_call(callee: SyntaxNode): bool {
    return callee.kind == 18 && callee.names[0].equals(String.new("new")) &&
        callee.children[0].kind == 11 && callee.children[0].names[0].equals(String.new("super"));
}

fn fail(var errors: Array<Diagnostic>, span: Span, message: str) {
    if errors.len() == 0 { errors.push(Diagnostic.new("E0393",String.new(message),site(span))); }
}

class Contract {
    derived: bool;
    constructing: bool;
    locals: Array<String>;
    fields: Array<String>;
    counts: u8;
    new(derived: bool, constructing: bool, members: Array<SyntaxNode>) {
        self.derived = derived;
        self.constructing = constructing;
        self.counts = if constructing { 1 } else { 2 };
        let locals: Array<String> = [];
        var fields: Array<String> = [];
        var i: usize = 0;
        while i < members.len() {
            if members[i].kind == 54 { fields.push(copy_name(members[i].names[0])); }
            i += 1;
        }
        self.fields = fields;
        self.locals = locals;
    }

    fn restore(var self, n: usize) {
        while self.locals.len() > n { self.locals.pop(); }
    }

    fn block(var self, body: SyntaxNode, repeated: bool, var errors: Array<Diagnostic>) {
        let n = self.locals.len();
        var i: usize = 0;
        while i < body.children.len() && errors.len() == 0 {
            self.statement(body.children[i],repeated,errors);
            i += 1;
        }
        self.restore(n);
    }

    fn statement(var self, stmt: SyntaxNode, repeated: bool, var errors: Array<Diagnostic>) {
        if stmt.kind == 32 {
            self.visit(stmt.children[stmt.children.len()-1],repeated,errors);
            bind(stmt.children[0],self.locals);
        } else if stmt.kind == 33 && self.constructing {
            fail(errors,stmt.span,"constructors cannot return early");
        } else if stmt.kind == 36 { self.block(stmt.children[0],repeated,errors); }
        else if stmt.children.len() > 0 { self.visit(stmt.children[0],repeated,errors); }
    }

    fn initialize(var self, expr: SyntaxNode, first: usize, end: usize, repeated: bool, var errors: Array<Diagnostic>) {
        if !self.constructing || !self.derived {
            fail(errors,expr.span,"super.new is only valid inside a derived constructor");
        } else if repeated {
            fail(errors,expr.span,"base initialization cannot occur in a loop or match guard");
        } else if (self.counts & 2) != 0 {
            fail(errors,expr.span,"direct base may already be initialized on this path");
        } else {
            var i = first;
            while i < end && errors.len() == 0 { self.visit(expr.children[i],repeated,errors); i += 1; }
            if (self.counts & 2) != 0 { fail(errors,expr.span,"direct base is initialized by a constructor argument"); }
            self.counts = 2;
        }
    }

    fn visit(var self, expr: SyntaxNode, repeated: bool, var errors: Array<Diagnostic>) {
        if errors.len() != 0 { return; }
        let kind = expr.kind;
        let n = expr.children.len();
        if kind == 53 {
            errors.push(Diagnostic.new("E0405",String.new("closure was not lowered"),site(expr.span)));
        } else if kind == 19 && base_call(expr.children[0]) {
            self.initialize(expr,1,n,repeated,errors);
        } else if kind == 11 || kind == 28 {
            if self.constructing && self.derived && (self.counts & 1) != 0 &&
                (expr.names[0].equals(String.new("this")) ||
                 (contains(self.fields,expr.names[0]) && !contains(self.locals,expr.names[0]))) {
                fail(errors,expr.span,"initialize the direct base before accessing self or derived fields");
            }
        } else if kind == 37 {
            self.visit(expr.children[0],repeated,errors);
            let before = self.counts;
            self.block(expr.children[1],repeated,errors);
            let yes = self.counts;
            self.counts = before;
            if n > 2 { self.visit(expr.children[2],repeated,errors); }
            self.counts = self.counts | yes;
        } else if kind == 38 {
            self.visit(expr.children[0],true,errors);
            let before = self.counts;
            self.block(expr.children[1],true,errors);
            self.counts = before;
        } else if kind == 44 {
            self.visit(expr.children[0],repeated,errors);
            let before = self.counts;
            var joined: u8 = 0;
            var i: usize = 1;
            while i < n && errors.len() == 0 {
                let base = self.locals.len();
                self.counts = before;
                bind(expr.children[i].children[0],self.locals);
                let last = expr.children[i].children.len()-1;
                if last == 2 { self.visit(expr.children[i].children[1],true,errors); }
                self.visit(expr.children[i].children[last],repeated,errors);
                joined = joined | self.counts;
                self.restore(base);
                i += 1;
            }
            self.counts = joined;
        } else if kind == 13 && (expr.names[0].equals(String.new("&&")) || expr.names[0].equals(String.new("||"))) {
            self.visit(expr.children[0],repeated,errors);
            let before = self.counts;
            self.visit(expr.children[1],repeated,errors);
            self.counts = self.counts | before;
        } else if kind == 39 { self.block(expr.children[0],repeated,errors); }
        else if kind == 49 { self.visit(expr.children[n-1],repeated,errors); }
        else if kind == 25 { self.visit(expr.children[0],repeated,errors); }
        else {
            var first: usize = if kind == 56 || kind == 59 { 1 } else { 0 };
            var end = n;
            if kind == 50 {
                end -= 1;
                let callee = expr.children[end].children.len()-1;
                if base_call(expr.children[end].children[callee]) {
                    self.initialize(expr,0,end,repeated,errors);
                    return;
                }
                self.visit(expr.children[end],repeated,errors);
            }
            while first < end && errors.len() == 0 { self.visit(expr.children[first],repeated,errors); first += 1; }
        }
    }

    pub fn check(var self, member: SyntaxNode, var errors: Array<Diagnostic>) {
        if member.kind == 30 { self.block(member,false,errors); return; }
        let last = member.children.len()-1;
        if member.children[last].kind != 30 { return; }
        if self.constructing {
            var i: usize = 0;
            while i < last { bind(member.children[i].children[0],self.locals); i += 1; }
        }
        self.block(member.children[last],false,errors);
        if self.constructing && self.derived && self.counts != 2 {
            fail(errors,member.children[last].span,"every constructor path must initialize the direct base exactly once");
        }
    }
}

fn is_class(item: ModuleDecl): bool { return item.node_tag == 14 || item.node_tag == 15; }

fn validate_class(item: ModuleDecl, classes: Array<String>, var errors: Array<Diagnostic>) {
    var derived = false;
    var i: usize = 0;
    while i < item.nodes.len() {
        if item.nodes[i].kind == 1 && item.nodes[i].names.len() == 1 && contains(classes,item.nodes[i].names[0]) { derived = true; }
        i += 1;
    }
    i = 0;
    while i < item.nodes.len() && errors.len() == 0 {
        let kind = item.nodes[i].kind;
        if kind == 26 || kind == 30 || kind == 52 {
            var contract = Contract.new(derived,kind == 52,item.nodes);
            contract.check(item.nodes[i],errors);
        }
        i += 1;
    }
}

pub fn validate(items: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    var classes: Array<String> = [];
    var i: usize = 0;
    while i < items.len() {
        if is_class(items[i]) { classes.push(copy_name(items[i].name)); }
        i += 1;
    }
    i = 0;
    while i < items.len() && errors.len() == 0 {
        if is_class(items[i]) { validate_class(items[i],classes,errors); }
        i += 1;
    }
}
