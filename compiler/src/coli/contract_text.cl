// Source contracts in type errors use the same declaration and syntax
// spans as the ordered set of callable targets. Render only on a mismatch.
use core.string.String;
use crate.types.SyntaxNode;
use crate.source.Span;
use crate.diagnostic.{Diagnostic,append_number};
use crate.nominals.{Registry,Callable};
use crate.loader.site;

fn boolean(var out: String, yes: bool) {
    if yes { out.append("true"); } else { out.append("false"); }
}

fn location(var out: String, span: Span) {
    out.append("Span { source: SourceId(");
    append_number(out,span.source);
    out.append("), start: ");
    append_number(out,span.start);
    out.append(", end: ");
    append_number(out,span.end);
    out.append(" }");
}

fn quoted(var out: String, text: String) {
    out.append("\\\"");
    out.append_string(text);
    out.append("\\\"");
}

fn expression(var out: String, expr: SyntaxNode): bool {
    out.append("Expr { kind: ");
    let k = expr.kind;
    if k==11 {
        out.append("Name(");
        quoted(out,expr.names[0]);
        out.append(")");
    } else if k==10 || k==20 {
        if k==10 { out.append("Literal(Integer("); } else { out.append("Literal(Float("); }
        quoted(out,expr.names[0]);
        out.append("))");
    } else if k==13 {
        out.append("Binary { operator: ");
        quoted(out,expr.names[0]);
        out.append(", left: ");
        if !expression(out,expr.children[0]) { return false; }
        out.append(", right: ");
        if !expression(out,expr.children[1]) { return false; }
        out.append(" }");
    } else if k==19 {
        out.append("Call { callee: ");
        if !expression(out,expr.children[0]) { return false; }
        out.append(", types: [], arguments: [");
        var i: usize = 1;
        while i<expr.children.len() {
            if i>1 { out.append(", "); }
            if !expression(out,expr.children[i]) { return false; }
            i += 1;
        }
        out.append("] }");
    } else { return false; }
    out.append(", span: ");
    location(out,expr.span);
    out.append(" }");
    return true;
}

fn block(var out: String, body: SyntaxNode): bool {
    if body.kind!=30 { return false; }
    out.append("Some(Block { statements: [");
    var i: usize = 0;
    while i<body.children.len() {
        let s = body.children[i];
        if i!=0 { out.append(", "); }
        out.append("Statement { kind: ");
        if s.kind==33 && s.children.len()==0 { out.append("Return(None)"); }
        else if s.kind==33 || s.kind==31 {
            if s.kind==33 { out.append("Return(Some("); } else { out.append("Expression("); }
            if !expression(out,s.children[0]) { return false; }
            if s.kind==33 { out.append("))"); } else { out.append(")"); }
        } else if s.kind==32 && s.children.len()==2 && s.children[0].kind==28 {
            let pattern = s.children[0];
            out.append("Binding { mutable: ");
            boolean(out,(s.flags & 1)!=0);
            out.append(", pattern: Pattern { kind: Binding { name: ");
            quoted(out,pattern.names[0]);
            out.append(", by_ref: ");
            boolean(out,(pattern.flags & 2)!=0);
            out.append(", mutable: ");
            boolean(out,(pattern.flags & 1)!=0);
            out.append(" }, span: ");
            location(out,pattern.span);
            out.append(" }, ty: None, value: ");
            if !expression(out,s.children[1]) { return false; }
            out.append(" }");
        } else { return false; }
        out.append(", span: ");
        location(out,s.span);
        out.append(" }");
        i += 1;
    }
    out.append("], span: ");
    location(out,body.span);
    out.append(" })");
    return true;
}

fn signature(var out: String, value: Callable) {
    out.append("Function { unsafe_: ");
    boolean(out,(value.syntax.flags & 1)!=0);
    out.append(", async_effect: ");
    boolean(out,(value.syntax.flags & 2)!=0);
    out.append(", mutable_receiver: ");
    boolean(out,(value.syntax.flags & 4)!=0);
    out.append(", parameters: [");
    var i: usize = 0;
    while i+1<value.fields.len() {
        if i>0 { out.append(", "); }
        out.append("(");
        boolean(out,(value.syntax.children[i].flags & 8)!=0);
        out.append(", ");
        out.append_string(crate.hir.debug_name(value.fields[i].name));
        out.append(")");
        i += 1;
    }
    out.append("], result: ");
    out.append_string(crate.hir.debug_name(value.fields[i].name));
    out.append(", contract: ");
}

pub fn mismatch(declaration: SyntaxNode, actual: String, hint: String, types: Registry, span: Span,
                var errors: Array<Diagnostic>) {
    if hint.len()==0 || hint.equals(actual) || errors.len()!=0 { return; }
    let value = types.callables[types.callable_index(actual)];
    var out = String.new("expected ");
    signature(out,value);
    out.append("Some(FunctionContract { sources: [\"");
    location(out,declaration.span);
    out.append(":");
    if !block(out,declaration.children[declaration.children.len()-1]) {
        crate.hir.same(actual,hint,span,errors);
        return;
    }
    out.append(":[");
    var i: usize = 0;
    while i+1<value.fields.len() {
        if i>0 { out.append(", "); }
        out.append_string(crate.hir.debug_name(value.fields[i].name));
        i += 1;
    }
    out.append("]:");
    out.append_string(crate.hir.debug_name(value.fields[i].name));
    out.append("\"], modes: [");
    i = 0;
    while i+1<value.fields.len() {
        if i>0 { out.append(", "); }
        if (value.syntax.children[i].flags & 8)!=0 { out.append("Some(Mutable)"); }
        else if !value.fields[i].copyable { out.append("Some(ReadOnly)"); }
        else { out.append("None"); }
        i += 1;
    }
    out.append("], view: None, storage: [], writes: [] }) }, found ");
    let target = types.callable_index(hint);
    if target<types.callables.len() {
        signature(out,types.callables[target]);
        out.append("None }");
    } else { out.append_string(crate.hir.debug_name(hint)); }
    errors.push(Diagnostic.new("E0320",out,site(span)));
}

fn type_name(key: String, types: Registry): String {
    let owner = types.find(key);
    if owner==types.instances.len() || !types.instances[owner].handle { return crate.hir.debug_name(key); }
    var out = String.new("Class { name: \"");
    out.append_string(key);
    out.append("\", copy: ");
    boolean(out,types.instances[owner].ty.copyable);
    out.append(", storage: None }");
    return out;
}

pub fn compare(expected: String, actual: String, span: Span, types: Registry, var errors: Array<Diagnostic>) {
    if errors.len()!=0 || expected.len()==0 || expected.equals(actual) { return; }
    var out = String.new("expected ");
    out.append_string(type_name(expected,types));
    out.append(", found ");
    out.append_string(type_name(actual,types));
    errors.push(Diagnostic.new("E0320",out,site(span)));
}
