// Typed declarations own their locals and body. Slot numbers are function-local
// indices for places and global entry IDs for direct calls. Source offsets stay
// attached to the expression even when the checker inserts a temporary.
use core.string.String;
use core.option.Option;
use crate.source.Span;
use crate.loader.site;
use crate.diagnostic.{Diagnostic,append_number,append_scalar};
use crate.expressions.copy_name;
use crate.types.SyntaxNode;

// 1 function, 2 local, 3 block, 4 storage, 5 initialize, 6 evaluate,
// 7 return, 8 break, 9 continue, 10 literal, 11 local use, 12 view,
// 13 unary, 14 binary, 15 direct call, 16 block expression, 17 borrow,
// 18 argument view, 19 if, 20 while, 21 assignment, 22 cast,
// 23 tuple, 24 array, 25 field, 26 index, 27 construction, 28 enum,
// 29 take, 30 store view, 31 stored view,
// 32 payload, 33 tag, 34 identity, 35 match, 36 arm, 37 construction order,
// 38 indirect call, 39 ordered atomic operation.
pub class Node {
    pub kind: u8;
    pub flags: u8;
    pub span: Span;
    pub slot: usize;
    // Internal links survive only during the provisional ownership pass.
    // Zero denotes the declared nominal layout. Specialized layouts live
    // in the registry and never alter the source type or its identity.
    pub layout: usize;
    pub declaration: usize;
    pub parameter: usize;
    pub bits: u128;
    pub name: String;
    pub ty: String;
    pub children: Array<Node>;
    new(kind: u8, span: Span) {
        self.kind = kind;
        self.span = site(span);
        self.flags = 0;
        self.slot = 0;
        self.layout = 0;
        self.declaration = 0;
        self.parameter = 0;
        self.bits = 0;
        self.name = String.new("");
        self.ty = String.new("");
        let children: Array<Node> = [];
        self.children = children;
    }

    pub fn breaks(self): bool {
        if self.kind==8 { return true; }
        if self.kind==20 { return false; }
        var i: usize = 0;
        while i < self.children.len() {
            if self.children[i].breaks() { return true; }
            i += 1;
        }
        return false;
    }

    pub fn diverges(self): bool {
        if self.kind==16 { return self.children[0].flags==1; }
        if self.kind==19 && self.children.len()==3 { return self.children[1].flags==1 && self.children[2].flags==1; }
        if self.kind==20 { return self.children[0].kind==10 && self.children[0].bits==1 && !self.children[1].breaks(); }
        return self.ty.equals(String.new("$never"));
    }
}

pub fn drain(var source: Array<Node>, var dest: Array<Node>) {
    var reverse: Array<Node> = [];
    while source.len()>0 {
        match source.pop() {
            Option.Some(node)=>{reverse.push(node);},
            Option.None=>{assert(false);},
        };
    }
    while reverse.len()>0 {
        match reverse.pop() {
            Option.Some(node)=>{dest.push(node);},
            Option.None=>{assert(false);},
        };
    }
}

pub fn storage(var block: Node, first: usize, end: usize) {
    var i = first;
    while i < end {
        var slot = Node.new(4,block.span);
        slot.slot = i;
        block.children.push(slot);
        i += 1;
    }
}

pub fn use_local(locals: Array<Node>, id: usize, span: Span): Node {
    var value = Node.new(if (locals[id].flags & 3)==0 { 11 } else { 12 },span);
    value.slot = id;
    value.ty = copy_name(locals[id].ty);
    value.layout = locals[id].layout;
    return value;
}

pub fn initialize(id: usize, value: Node, span: Span): Node {
    var statement = Node.new(5,span);
    statement.slot = id;
    statement.children.push(value);
    return statement;
}

pub fn integer_name(tag: u8): String {
    var name = if tag<6 {String.new("i")} else {String.new("u")};
    if tag%6==5 { name.append("size"); }
    else { append_number(name,crate.integer.width(tag) as usize); }
    return name;
}

pub fn integer(name: String): u8 {
    if name.len()<2 || (name.at(0)!=105 && name.at(0)!=117) { return 12; }
    var i: u8 = if name.at(0)==105 {0} else {6};
    let end = i+6;
    while i < end {
        if integer_name(i).equals(name) { return i; }
        i += 1;
    }
    return 12;
}

pub fn debug_name(ty: String): String {
    if crate.shared_calls.handle(ty) {
        var result = String.new("Record { copy: true, name: \"");
        result.append_string(ty);
        result.append("\", fields: [RecordField { name: \"$slot\", ty: Integer(Usize), private: true, source: SourceId(18446744073709551615) }] }");
        return result;
    }
    if crate.io_calls.pointer(ty) {
        var result = String.new(if crate.io_calls.writable(ty) {"var *"} else {"*"});
        result.append_string(crate.io_calls.element(ty));
        return result;
    }
    if ty.equals(String.new("()")) { return String.new("Unit"); }
    if ty.len()>7 && ty.at(0)==36 && ty.at(1)==97 && ty.at(2)==117 && ty.at(3)==100 && ty.at(4)==105 && ty.at(5)==116 && ty.at(6)==60 {
        var result = String.new("Record { copy: false, name: \"");
        var i: usize = 6;
        while i<ty.len() { append_scalar(result,ty.at(i) as u32); i += 1; }
        result.append("\", fields: [] }");
        return result;
    }
    if ty.len()>4 && ty.at(0)==123 && ty.at(ty.len()-1)==125 {
        var inner = String.new("");
        var i: usize = 1;
        var depth: usize = 0;
        while i+1<ty.len() {
            if ty.at(i)==59 && depth==0 { break; }
            if ty.at(i)==123 { depth += 1; }
            if ty.at(i)==125 && depth!=0 { depth -= 1; }
            append_scalar(inner,ty.at(i) as u32);
            i += 1;
        }
        if i+1<ty.len() {
            var result = String.new("Array(");
            result.append_string(debug_name(inner));
            result.append(", ");
            i += 1;
            while i+1<ty.len() { append_scalar(result,ty.at(i) as u32); i += 1; }
            result.append(")");
            return result;
        }
    }
    let closure = String.new("$closure$");
    var prefix: usize = 0;
    while prefix<closure.len() && prefix<ty.len() && ty.at(prefix)==closure.at(prefix) { prefix += 1; }
    if prefix==closure.len() {
        var result = String.new("Class { name: \"");
        result.append_string(ty);
        result.append("\", copy: false, storage: None }");
        return result;
    }
    let numeric = integer(ty)<12;
    var name = if numeric { String.new("Integer(") } else {String.new("")};
    var i: usize = 0;
    while i < ty.len() {
        let c = ty.at(i);
        append_scalar(name,if i==0 && c>=97 && c<=122 {(c-32) as u32} else {c as u32});
        i += 1;
    }
    if numeric { name.append(")"); }
    return name;
}

pub fn same(expected: String, actual: String, span: Span, var errors: Array<Diagnostic>) {
    if errors.len()>0 || expected.len()==0 || expected.equals(actual) { return; }
    var message = String.new("expected ");
    message.append_string(debug_name(expected));
    message.append(", found ");
    message.append_string(debug_name(actual));
    errors.push(Diagnostic.new("E0320",message,site(span)));
}

pub fn fail(span: Span, code: str, message: str, var errors: Array<Diagnostic>): Node {
    if errors.len()==0 { errors.push(Diagnostic.new(code,String.new(message),site(span))); }
    return Node.new(0,span);
}

pub fn unknown(span: Span, prefix: str, name: String, var errors: Array<Diagnostic>): Node {
    var message = String.new(prefix);
    message.append_string(name);
    message.append("'");
    errors.push(Diagnostic.new("E0310",message,site(span)));
    return Node.new(0,span);
}

pub fn literal(source: SyntaxNode, expected: String, constants: crate.constants.Values, var errors: Array<Diagnostic>): Node {
    var result = Node.new(10,source.span);
    if source.kind==20 {
        let narrow = expected.equals(String.new("f32"));
        result.ty = if narrow {String.new("f32")} else {String.new("f64")};
        result.bits = crate.decimal.bits(source.names[0],narrow);
    } else if source.kind==23 {
        result.ty = String.new("bool");
        result.bits = source.flags as u128;
    } else if source.kind==21 || source.kind==22 {
        result.ty = if source.kind==21 { String.new("str") } else { String.new("char") };
        result.name = copy_name(source.names[0]);
    } else {
        var tag = integer(expected);
        if expected.len()==0 {
            let suffix = if source.kind==12 { copy_name(source.children[0].names[0]) } else { copy_name(source.names[0]) };
            let n = suffix.len();
            tag = if n>=3 && suffix.at(n-3)==117 && suffix.at(n-2)==54 && suffix.at(n-1)==52 {9} else {2};
        }
        if tag>=12 { return fail(source.span,"E0319","integer literal requires an integer context",errors); }
        let value = constants.eval(source,tag,errors);
        result.ty = integer_name(tag);
        result.bits = value.raw;
    }
    same(expected,result.ty,source.span,errors);
    return result;
}

pub fn field_number(name: String): usize {
    var value: usize = 0;
    var i: usize = 0;
    while i < name.len() {
        let c = name.at(i);
        if c<48 || c>57 || value>(18446744073709551615-((c-48) as usize))/10 { return 18446744073709551615; }
        value = value*10+((c-48) as usize);
        i += 1;
    }
    return value;
}

pub fn copy_place(source: Node): Node {
    var result = Node.new(source.kind,source.span);
    result.flags = source.flags;
    result.name = copy_name(source.name);
    result.ty = copy_name(source.ty);
    result.slot = source.slot;
    result.layout = source.layout;
    result.declaration = source.declaration;
    result.parameter = source.parameter;
    result.bits = source.bits;
    var i: usize = 0;
    while i < source.children.len() {
        result.children.push(copy_place(source.children[i]));
        i += 1;
    }
    return result;
}

pub fn root(value: Node): usize {
    if value.kind==11 || value.kind==12 { return value.slot; }
    if value.kind==25 || value.kind==26 || value.kind==31 { return root(value.children[0]); }
    return 18446744073709551615;
}

pub fn base_span(place: Node): Span {
    if place.kind==25 || place.kind==26 { return base_span(place.children[0]); }
    return site(place.span);
}

pub fn immutable(locals: Array<Node>, place: Node, var errors: Array<Diagnostic>): Node {
    let source = base_span(place);
    var d = Diagnostic.new("E0317",String.new("assignment requires a mutable place"),site(source));
    let id = root(place);
    if id < locals.len() && (locals[id].flags & 3)==1 {
        d.notes.push(crate.diagnostic.DiagnosticNote.new(site(locals[id].span),String.new("this binding only grants readonly access")));
    }
    errors.push(d);
    return Node.new(0,source);
}

// A destructuring pattern may need places for later reads. Collect only
// expression uses. Type names, declarations and labels are separate scopes.
pub class Uses {
    names: Array<String>;
    sites: Array<Span>;
    new() {
        let names: Array<String> = [];
        let sites: Array<Span> = [];
        self.names = names;
        self.sites = sites;
    }
    pub fn collect(var self, node: SyntaxNode) {
        let k = node.kind;
        if k==11 {
            self.names.push(copy_name(node.names[0]));
            self.sites.push(site(node.span));
            return;
        }
        if k==32 {
            self.collect(node.children[node.children.len()-1]);
            return;
        }
        if k==43 {
            self.names.push(copy_name(node.children[0].names[0]));
            self.sites.push(site(node.children[0].span));
            return;
        }
        if k==1 || k==2 || k==3 || k==9 || k==58 { return; }
        var i: usize = if k==45 || k==56 {1} else {0};
        while i < node.children.len() {
            self.collect(node.children[i]);
            i += 1;
        }
    }

    pub fn later(self, name: String, source: Span): bool {
        return self.later_in(name,source,18446744073709551615);
    }
    pub fn later_in(self, name: String, source: Span, end: usize): bool {
        var i: usize = 0;
        while i < self.names.len() {
            if self.sites[i].source==source.source && self.sites[i].start>=source.end &&
               self.sites[i].start<end && self.names[i].equals(name) { return true; }
            i += 1;
        }
        return false;
    }
}


// Only the checked mutable vector projection creates this place. Do not
// propagate permission through arbitrary calls with mutable receivers.
pub fn mutable_result(place: Node): bool {
    if place.kind==25 || place.kind==26 { return mutable_result(place.children[0]); }
    return place.kind==15 && place.parameter==1;
}
