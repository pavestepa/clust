use crate.arrays.{Parameter, lower_arrays};
use crate.trusted.prepare;
use core.string.String;
use crate.types.SyntaxNode;
use crate.source.Span;
use crate.modules.{ModuleDecl, Binding, copy_path};
use crate.diagnostic.Diagnostic;
use crate.expressions.{copy_name, copy_node};
use crate.loader.{Unit, Package, site, contains};
use crate.linker.{resolve, verify_uses};
use crate.symbols.Table;

fn bind_generics(nodes: Array<SyntaxNode>, var locals: Array<String>) {
    var i: usize = 0;
    while i < nodes.len() && (nodes[i].kind == 4 || nodes[i].kind == 5) {
        locals.push(copy_name(nodes[i].names[0]));
        i += 1;
    }
}

fn truncate(var locals: Array<String>, n: usize) {
    while locals.len() > n { locals.pop(); }
}

fn expression_path(node: SyntaxNode, var names: Array<String>): bool {
    if node.kind == 18 {
        if !expression_path(node.children[0], names) { return false; }
    } else if node.kind != 11 { return false; }
    names.push(copy_name(node.names[0]));
    return true;
}

fn member_path(names: Array<String>, count: usize, span: Span): SyntaxNode {
    let kind: u8 = if count == 1 { 11 } else { 18 };
    var result = SyntaxNode.new(kind, site(span));
    result.names.push(copy_name(names[count-1]));
    if count > 1 { result.children.push(member_path(names, count-1, span)); }
    return result;
}

// A member chain may have a shorter module prefix. A local binding shadows
// the entire path. Visibility and ambiguity errors stop prefix fallback.
fn path(table: Table, id: usize, locals: Array<String>, names: Array<String>, count: usize, span: Span, var output: Array<String>, var errors: Array<Diagnostic>): bool {
    if count == 0 || contains(locals,names[0]) { return false; }
    var lookup = copy_path(names);
    if lookup[0].equals(String.new("this")) { lookup.set(0, String.new("self")); }
    var n = count;
    while n > 0 {
        var pending: Array<Diagnostic> = [];
        let symbol = resolve(table,id,lookup,n,span,pending);
        if symbol.canonical != 0 {
            if n == 1 && names[0].equals(table.names[symbol.canonical]) { return false; }
            output.push(copy_name(table.names[symbol.canonical]));
            while n < names.len() { output.push(copy_name(names[n])); n += 1; }
            return true;
        }
        if pending.len() > 0 {
            let code = String.new(pending[0].code);
            if code.equals(String.new("E0502")) || code.equals(String.new("E0504")) {
                errors.push(Diagnostic.new(pending[0].code, copy_name(pending[0].message), site(span)));
                return false;
            }
        }
        n -= 1;
    }
    if names[0].equals(String.new("Array")) {
        output.push(String.new("$core_vec"));
        var i: usize = 1;
        while i < names.len() { output.push(copy_name(names[i])); i += 1; }
        return true;
    }
    return false;
}

fn node(table: Table, id: usize, var locals: Array<String>, source: SyntaxNode, var errors: Array<Diagnostic>): SyntaxNode {
    let kind = source.kind;
    if kind == 11 || kind == 18 {
        var chain: Array<String> = [];
        var resolved: Array<String> = [];
        let prior = errors.len();
        if expression_path(source, chain) && path(table,id,locals,chain,chain.len(),source.span,resolved,errors) {
            return member_path(resolved,resolved.len(),source.span);
        }
        if errors.len()!=prior { return copy_node(source); }
    }
    var result = SyntaxNode.new(kind, site(source.span));
    result.flags = source.flags;
    var changed = false;
    if kind == 1 || (kind >= 46 && kind <= 48) {
        let count = if kind == 48 { source.names.len() - source.children.len() } else { source.names.len() };
        changed = path(table,id,locals,source.names,count,source.span,result.names,errors);
    }
    if !changed {
        var j: usize = 0;
        while j < source.names.len() { result.names.push(copy_name(source.names[j])); j += 1; }
    }
    let base = locals.len();
    let scope = kind == 26 || kind == 53 || kind == 30 || kind == 45 || kind == 52;
    if kind == 26 || kind == 53 { bind_generics(source.children, locals); }
    if kind == 52 { locals.push(String.new("this")); }
    if kind == 28 { locals.push(copy_name(source.names[0])); }
    if kind == 27 || kind == 32 {
        // Initializers and type annotations see the enclosing binding.
        var tail: Array<SyntaxNode> = [];
        var i: usize = 1;
        while i < source.children.len() {
            tail.push(node(table,id,locals,source.children[i],errors));
            i += 1;
        }
        result.children.push(node(table,id,locals,source.children[0],errors));
        i = 0;
        while i < tail.len() { result.children.push(copy_node(tail[i])); i += 1; }
    } else if kind == 43 {
        result.children.push(copy_node(source.children[0]));
    } else {
        var i: usize = 0;
        while i < source.children.len() {
            result.children.push(node(table,id,locals,source.children[i],errors));
            i += 1;
        }
    }
    if scope { truncate(locals, base); }
    return result;
}

fn instance(method: SyntaxNode): bool {
    if method.kind != 26 { return false; }
    var i: usize = 0;
    while i < method.children.len() {
        if method.children[i].kind == 27 && (method.children[i].flags & 2) != 0 { return true; }
        i += 1;
    }
    return false;
}

fn declaration(table: Table, id: usize, name: String): String {
    let index = table.lookup(id,name);
    assert(index < table.entries.len());
    return copy_name(table.names[table.entries[index].canonical]);
}

fn rewrite_item(table: Table, id: usize, builtin: String, params: Array<Parameter>, item: ModuleDecl, index: usize, var errors: Array<Diagnostic>): ModuleDecl {
    var nodes: Array<SyntaxNode> = [];
    var attrs: Array<SyntaxNode> = [];
    var locals: Array<String> = [];
    let bindings: Array<Binding> = [];
    let children: Array<ModuleDecl> = [];
    var i: usize = 0;
    while i < item.attrs.len() { attrs.push(copy_node(item.attrs[i])); i += 1; }
    if item.node_tag == 16 || item.node_tag == 17 {
        var foreign = node(table,id,locals,item.nodes[index],errors);
        foreign.names.set(0, declaration(table,id,item.nodes[index].names[0]));
        nodes.push(lower_arrays(foreign,params));
        let location = if item.node_tag == 17 { site(item.nodes[index].span) } else { site(item.span) };
        return ModuleDecl.new(attrs,nodes,16,copy_path(item.scope),bindings,String.new(""),false,false,children,location);
    }
    let storage = builtin.equals(String.new("storage"));
    let trusted = storage || builtin.equals(String.new("intrinsic"));
    bind_generics(item.nodes,locals);
    let aggregate = item.node_tag == 14 || item.node_tag == 15;
    if aggregate { locals.push(String.new("super")); }
    i = 0;
    while i < item.nodes.len() {
        let base = locals.len();
        if aggregate && instance(item.nodes[i]) {
            var j: usize = 0;
            while j < item.nodes.len() {
                let k = item.nodes[j].kind;
                if k == 54 || k == 55 || k == 26 { locals.push(copy_name(item.nodes[j].names[0])); }
                j += 1;
            }
        }
        if aggregate && item.nodes[i].kind == 30 { locals.push(String.new("this")); }
        if trusted {
            if item.nodes[i].kind != 52 {
                let name = if item.nodes[i].kind == 26 && item.nodes[i].names.len() > 0 {
                    copy_name(item.nodes[i].names[0])
                } else { copy_name(item.name) };
                let prepared = prepare(item.nodes[i],name,storage);
                nodes.push(node(table,id,locals,prepared,errors));
            }
        } else { nodes.push(lower_arrays(node(table,id,locals,item.nodes[i],errors),params)); }
        truncate(locals,base);
        i += 1;
    }
    // A C record is an inline product. Ordinary structs keep their constructor
    // and class semantics. Resolve both with the same module visibility.
    var tag: u8 = if trusted && aggregate { 19 } else { item.node_tag };
    if item.node_tag==15 {
        var attr: usize = 0;
        while attr<attrs.len() {
            if attrs[attr].flags==6 { tag = 19; }
            attr += 1;
        }
    }
    return ModuleDecl.new(attrs,nodes,tag,copy_path(item.scope),bindings,declaration(table,id,item.name),item.hidden && item.node_tag != 12,false,children,site(item.span));
}

fn parameters(table: Table, id: usize, unit: Unit, var errors: Array<Diagnostic>): Array<Parameter> {
    var params: Array<Parameter> = [];
    var locals: Array<String> = [];
    var i: usize = 0;
    while i < unit.items.len() {
        if unit.items[i].node_tag == 12 {
            var j: usize = 0;
            while j < unit.items[i].nodes[0].children.len() && unit.items[i].nodes[0].children[j].kind == 27 {
                if unit.items[i].nodes[0].children[j].children.len() == 2 {
                    let ty = node(table,id,locals,unit.items[i].nodes[0].children[j].children[1],errors);
                    if ty.kind == 1 && ty.names.len() == 1 && ty.names[0].equals(String.new("$core_vec")) {
                        params.push(Parameter.new(declaration(table,id,unit.items[i].name),j,ty));
                    }
                }
                j += 1;
            }
        }
        i += 1;
    }
    return params;
}

pub fn rewrite(table: Table, package: Package, var result: Array<ModuleDecl>, var errors: Array<Diagnostic>) {
    var rank: usize = 0;
    while rank < package.order.len() && errors.len() == 0 {
        let u = package.order[rank];
        verify_uses(table,package.units[u],u+1,errors);
        let params = parameters(table,u+1,package.units[u],errors);
        var i: usize = 0;
        while i < package.units[u].items.len() && errors.len() == 0 {
            let tag = package.units[u].items[i].node_tag;
            if tag != 0 {
                let count: usize = if tag == 17 { package.units[u].items[i].nodes.len() } else { 1 };
                var j: usize = 0;
                while j < count {
                    result.push(rewrite_item(table,u+1,package.units[u].builtin,params,package.units[u].items[i],j,errors));
                    j += 1;
                }
            }
            i += 1;
        }
        rank += 1;
    }
}
