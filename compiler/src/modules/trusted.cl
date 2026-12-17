// Only the loader's embedded module identity selects these transformations.
use core.string.String;
use crate.types.SyntaxNode;
use crate.source.Span;
use crate.loader.site;
use crate.expressions.{copy_node, copy_name};

fn named(kind: u8, name: str, span: Span): SyntaxNode {
    var result = SyntaxNode.new(kind, site(span));
    result.names.push(String.new(name));
    return result;
}

fn wrap(kind: u8, child: SyntaxNode, span: Span): SyntaxNode {
    var result = SyntaxNode.new(kind, site(span));
    result.children.push(child);
    return result;
}

fn allocate(span: Span): SyntaxNode {
    var call = SyntaxNode.new(50, site(span));
    call.children.push(named(11,"count",span));
    var function = SyntaxNode.new(49, site(span));
    function.children.push(named(1,"T",span));
    function.children.push(named(11,"allocate",span));
    call.children.push(function);
    return call;
}

fn call(name: str, a: str, b: str, c: str, span: Span): SyntaxNode {
    var result = SyntaxNode.new(19,site(span));
    result.children.push(named(11,name,span));
    result.children.push(named(11,a,span));
    if b.len() == 0 { result.children.push(named(10,"0",span)); }
    else { result.children.push(named(11,b,span)); }
    if c.len() > 0 { result.children.push(named(11,c,span)); }
    return result;
}

fn storage_marker(marker: String, span: Span): SyntaxNode {
    var block = SyntaxNode.new(30,site(span));
    if marker.equals(String.new("make_empty")) {
        var value = SyntaxNode.new(59, site(span));
        value.names.push(String.new("storage"));
        value.names.push(String.new("length"));
        var ty = named(1,"OwnedBuffer",span);
        ty.children.push(named(1,"T",span));
        value.children.push(ty);
        value.children.push(allocate(span));
        value.children.push(named(10,"0",span));
        block.children.push(wrap(33,value,span));
    } else if marker.equals(String.new("push_slot")) {
        block.children.push(wrap(31,call("initialize","storage","length","value",span),span));
    } else if marker.equals(String.new("pop_slot")) {
        var function = SyntaxNode.new(49,site(span));
        function.children.push(named(1,"T",span));
        function.children.push(named(11,"BufferResult",span));
        var member = named(18,"Some",span);
        member.children.push(function);
        var some = SyntaxNode.new(19,site(span));
        some.children.push(member);
        some.children.push(call("take","storage","length","",span));
        block.children.push(wrap(33,some,span));
    } else if marker.equals(String.new("read_slot")) {
        block.children.push(wrap(33,call("view","storage","valid","",span),span));
    } else if marker.equals(String.new("write_view")) {
        block.children.push(wrap(33,call("view_mut","storage","valid","",span),span));
    } else if marker.equals(String.new("replace_slot")) {
        block.children.push(wrap(33,call("replace","storage","valid","value",span),span));
    } else if marker.equals(String.new("destroy_prefix")) {
        block.children.push(wrap(31,call("drop_range","storage","","count",span),span));
    } else if marker.equals(String.new("grow_initialized")) {
        var binding = SyntaxNode.new(32,site(span));
        binding.flags = 1;
        binding.children.push(named(28,"$grown",span));
        binding.children.push(allocate(span));
        block.children.push(binding);
        var transfer_slots = call("move_slots","$grown","","storage",span);
        transfer_slots.children.push(named(10,"0",span));
        transfer_slots.children.push(named(11,"length",span));
        block.children.push(wrap(31,transfer_slots,span));
        var assign = named(14,"=",span);
        assign.children.push(named(11,"storage",span));
        assign.children.push(named(11,"$grown",span));
        block.children.push(wrap(31,assign,span));
    } else { return SyntaxNode.new(0,site(span)); }
    return wrap(36,block,span);
}

fn unsafe_body(name: String): bool {
    return name.equals(String.new("allocate")) || name.equals(String.new("from_raw_parts")) ||
        name.equals(String.new("check_range")) || name.equals(String.new("move_within")) ||
        name.equals(String.new("move_from")) || name.equals(String.new("initialize")) ||
        name.equals(String.new("view")) || name.equals(String.new("view_mut")) ||
        name.equals(String.new("slot_address")) || name.equals(String.new("slot_address_mut")) ||
        name.equals(String.new("take")) || name.equals(String.new("replace")) ||
        name.equals(String.new("drop_range")) || name.equals(String.new("drop_slot")) ||
        name.equals(String.new("release")) || name.equals(String.new("move_slots")) ||
        name.equals(String.new("drop_in_place")) || name.equals(String.new("into_raw_parts")) ||
        name.equals(String.new("read_owned")) || name.equals(String.new("write_owned"));
}

fn lower(source: SyntaxNode, storage: bool): SyntaxNode {
    if storage && source.kind == 31 && source.children[0].kind == 19 &&
       source.children[0].children.len() == 1 && source.children[0].children[0].kind == 11 {
        let marker = storage_marker(source.children[0].children[0].names[0],source.span);
        if marker.kind != 0 { return marker; }
    }
    var result = SyntaxNode.new(source.kind,site(source.span));
    result.flags = source.flags;
    if !storage && source.kind == 56 && source.children[0].kind == 1 {
        let i = source.children[0].names.len()-1;
        if source.children[0].names[i].equals(String.new("RawStorage")) {
            result.kind = 59;
            result.names.push(String.new("data"));
            result.names.push(String.new("cap"));
        } else if source.children[0].names[i].equals(String.new("Released")) {
            result.kind = 59;
            result.names.push(String.new("storage"));
        }
    }
    var i: usize = 0;
    while i < source.names.len() { result.names.push(copy_name(source.names[i])); i += 1; }
    i = 0;
    while i < source.children.len() { result.children.push(lower(source.children[i],storage)); i += 1; }
    return result;
}

fn protected_block(block: SyntaxNode): SyntaxNode {
    return wrap(30,wrap(36,lower(block,false),block.span),block.span);
}

pub fn prepare(source: SyntaxNode, name: String, storage: bool): SyntaxNode {
    if source.kind == 30 && !storage { return protected_block(source); }
    if source.kind != 26 { return lower(source,storage); }
    let protect = !storage && unsafe_body(name);
    var result = SyntaxNode.new(26,site(source.span));
    result.flags = source.flags & 247;
    if protect { result.flags = result.flags | 32; }
    var i: usize = 0;
    while i < source.names.len() { result.names.push(copy_name(source.names[i])); i += 1; }
    i = 0;
    while i < source.children.len() {
        if protect && source.children[i].kind == 30 { result.children.push(protected_block(source.children[i])); }
        else { result.children.push(lower(source.children[i],storage)); }
        i += 1;
    }
    return result;
}
