// Normalize the application C ABI. A stub is a typed placeholder for
// contract inference only. Foreign symbols remain separate from its body.
use core.string.String;
use crate.types.SyntaxNode;
use crate.modules.ModuleDecl;
use crate.loader.site;
use crate.source.Span;
use crate.diagnostic.{Diagnostic,append_scalar};
use crate.expressions.{copy_name,copy_node};
use crate.captures.named;
use crate.closures.copy_item;

pub class Symbol {
    pub name: String;
    pub symbol: String;
    pub is_export: bool;
    pub library: String;
    pub safety: String;
    pub flags: u8;
    new(name: String, symbol: String, is_export: bool) {
        self.name = name;
        self.symbol = symbol;
        self.is_export = is_export;
        self.library = String.new("");
        self.safety = String.new("");
        self.flags = 0;
    }
}

fn fail(var errors: Array<Diagnostic>, span: Span, message: str) {
    if errors.len() == 0 { errors.push(Diagnostic.new("E0505",String.new(message),site(span))); }
}

fn byte_buffer(ty: SyntaxNode): bool {
    return ty.kind == 1 && ty.names.len() == 1 && ty.names[0].equals(String.new("$core_vec")) &&
        ty.children.len() == 1 && crate.constants.integer_type(ty.children[0]) == 6;
}

fn placeholder(ty: SyntaxNode, result: bool, var errors: Array<Diagnostic>): SyntaxNode {
    if ty.kind==3 && (ty.flags & 16)!=0 { return named(11,String.new("null"),ty.span); }
    // A pointer crosses the ABI as one address. The checker resolves its pointee.
    if ty.kind == 58 {
        var zero = SyntaxNode.new(25,site(ty.span));
        zero.children.push(named(10,String.new("0"),ty.span));
        zero.children.push(named(1,String.new("usize"),ty.span));
        var pointer = SyntaxNode.new(25,site(ty.span));
        pointer.children.push(zero);
        pointer.children.push(copy_node(ty));
        return pointer;
    }
    if ty.kind == 2 && ty.children.len() == 0 && result { return SyntaxNode.new(16,site(ty.span)); }
    if ty.kind == 1 && ty.names.len() == 1 && ty.children.len() == 0 {
        if ty.names[0].equals(String.new("char")) || ty.names[0].equals(String.new("str")) ||
           ty.names[0].equals(String.new("i128")) || ty.names[0].equals(String.new("u128")) {
            fail(errors,ty.span,"unsupported foreign ABI value type");
        } else if ty.names[0].equals(String.new("bool")) { return SyntaxNode.new(23,site(ty.span)); }
        else if ty.names[0].equals(String.new("f32")) || ty.names[0].equals(String.new("f64")) {
            return named(20,String.new("0.0"),ty.span);
        } else if crate.constants.integer_type(ty)<12 { return named(10,String.new("0"),ty.span); }
    }
    fail(errors,ty.span,"Rust adapter boundary currently supports only scalar values and static str");
    return SyntaxNode.new(0,site(ty.span));
}

fn stub(value: SyntaxNode, span: Span): SyntaxNode {
    var ret = SyntaxNode.new(33,site(span));
    ret.children.push(value);
    var inner = SyntaxNode.new(30,site(span));
    inner.children.push(ret);
    var guard = SyntaxNode.new(36,site(span));
    guard.children.push(inner);
    var block = SyntaxNode.new(30,site(span));
    block.children.push(guard);
    return block;
}

pub fn symbol_name(name: String): String {
    var start: usize = 0;
    var i: usize = 0;
    while i < name.len() {
        if name.at(i)==58 { start = i+1; }
        i += 1;
    }
    var result = String.new("");
    i = start;
    while i < name.len() {
        let c = name.at(i);
        if !(c==95 || (c>=65 && c<=90) || (c>=97 && c<=122) || (i>start && c>=48 && c<=57)) {
            return String.new("");
        }
        append_scalar(result,c as u32);
        i += 1;
    }
    return result;
}

fn lower(item: ModuleDecl, f: SyntaxNode, var symbols: Array<Symbol>, var errors: Array<Diagnostic>): ModuleDecl {
    let count = f.children.len();
    let is_export = f.children[count-1].kind == 30;
    var symbol = Symbol.new(copy_name(f.names[0]),symbol_name(f.names[0]),is_export);
    if symbol.symbol.equals(String.new("main")) { fail(errors,item.span,"main must be a Clust function"); }
    if symbol.symbol.len()==0 { fail(errors,item.span,"Rust adapter path must contain only identifier segments separated by ."); }
    var i: usize = 0;
    while i < item.attrs.len() {
        let kind = item.attrs[i].flags;
        if kind == 5 && (symbol.flags & 1)==0 {
            symbol.library.append_string(item.attrs[i].names[0]);
            symbol.flags = symbol.flags | 1;
        }
        if kind == 8 && (symbol.flags & 2)==0 {
            symbol.safety.append_string(item.attrs[i].names[0]);
            symbol.flags = symbol.flags | 2;
        }
        i += 1;
    }
    i = 0;
    while i < count && f.children[i].kind == 27 && errors.len() == 0 {
        if f.children[i].children.len() == 2 && byte_buffer(f.children[i].children[1]) {
            if is_export && (f.children[i].flags & 3)!=0 {
                fail(errors,f.children[i].span,"C exports only accept read-only byte buffers");
            }
            if (f.flags & 1) != 0 { fail(errors,f.children[i].span,"C byte buffers require a synchronous call"); }
        } else if (f.children[i].flags & 3) != 0 {
            fail(errors,f.children[i].span,"scalar Rust adapters take immutable value parameters");
        } else if f.children[i].children.len() != 2 {
            fail(errors,f.children[i].span,"adapter parameter requires a type");
        } else {
            let checked = placeholder(f.children[i].children[1],false,errors);
        }
        i += 1;
    }
    let value = placeholder(f.children[i],true,errors);
    if is_export && ((symbol.flags & 1)!=0 || item.hidden) {
        fail(errors,item.span,"C exports are public definitions without a link attribute");
    }
    var function = SyntaxNode.new(26,site(f.span));
    // Keep the foreign bit. Taking this declaration as a C callback must
    // select the platform symbol, never the internal fault-aware wrapper.
    function.flags = f.flags | 32;
    i = 0;
    while i < count { function.children.push(copy_node(f.children[i])); i += 1; }
    if !is_export { function.children.push(stub(value,f.span)); }
    var nodes: Array<SyntaxNode> = [];
    nodes.push(function);
    var output = copy_item(item,nodes);
    output.name.append_string(f.names[0]);
    output.node_tag = 12;
    symbols.push(symbol);
    return output;
}

pub fn prepare(items: Array<ModuleDecl>, var output: Array<ModuleDecl>, var symbols: Array<Symbol>, var errors: Array<Diagnostic>) {
    var i: usize = 0;
    while i < items.len() && errors.len()==0 {
        if items[i].node_tag == 16 {
            output.push(lower(items[i],items[i].nodes[0],symbols,errors));
        } else {
            var nodes: Array<SyntaxNode> = [];
            var j: usize = 0;
            while j < items[i].nodes.len() { nodes.push(copy_node(items[i].nodes[j])); j += 1; }
            output.push(copy_item(items[i],nodes));
        }
        i += 1;
    }
}
