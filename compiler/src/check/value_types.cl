// Initial unqualified type facts. A handle's payload is kept in Registry
// separately, so a self-referential class does not duplicate its fields.
use core.string.String;
use crate.types.SyntaxNode;
use crate.source.Span;
use crate.captures.named;
use crate.diagnostic.{Diagnostic,append_number};
use crate.expressions.{copy_name,copy_node};
use crate.loader.site;
use crate.layout.{Layout,compound};
use crate.type_layout.Shape;
use crate.constants.integer_type;

pub class ValueType {
    pub name: String;
    pub size: u64;
    pub align: u64;
    pub copyable: bool;
    pub payload: bool;
    pub explicit: bool;
    // Only opaque audit parameters can assert Plain without a concrete layout.
    pub plain_marker: bool;
    new(name: String, size: u64, align: u64, copyable: bool, payload: bool, explicit: bool) {
        self.name = name;
        self.size = size;
        self.align = align;
        self.copyable = copyable;
        self.payload = payload;
        self.explicit = explicit;
        self.plain_marker = false;
    }
    pub fn duplicate(self): ValueType {
        var result = ValueType.new(copy_name(self.name),self.size,self.align,self.copyable,self.payload,self.explicit);
        result.plain_marker = self.plain_marker;
        return result;
    }
    pub fn properties(self): u8 {
        var flags: u8 = 0;
        if self.copyable { flags = flags | 1; }
        if self.payload { flags = flags | 2; }
        if self.explicit { flags = flags | 4; }
        return flags;
    }
}

pub fn invalid(): ValueType { return ValueType.new(String.new(""),0,1,false,false,false); }

pub fn fail(span: Span, code: str, message: str, var errors: Array<Diagnostic>): ValueType {
    if errors.len()==0 { errors.push(Diagnostic.new(code,String.new(message),site(span))); }
    return invalid();
}

fn scalar(name: String, shape: Shape): ValueType {
    let result = crate.type_layout.scalar(shape);
    return ValueType.new(copy_name(name),result.size,result.align,true,true,true);
}

pub fn primitive(ty: SyntaxNode): ValueType {
    let tag = integer_type(ty);
    if tag < 12 { return scalar(ty.names[0],Shape.Integer(tag)); }
    if ty.names[0].equals(String.new("bool")) { return scalar(ty.names[0],Shape.Bool); }
    if ty.names[0].equals(String.new("char")) { return scalar(ty.names[0],Shape.Char); }
    if ty.names[0].equals(String.new("f32")) { return scalar(ty.names[0],Shape.F32); }
    if ty.names[0].equals(String.new("f64")) { return scalar(ty.names[0],Shape.F64); }
    if ty.names[0].equals(String.new("str")) || ty.names[0].equals(String.new("string")) {
        return scalar(String.new("str"),Shape.Str);
    }
    if ty.names[0].equals(String.new("$never")) { return ValueType.new(String.new("$never"),0,1,false,false,false); }
    return invalid();
}

pub fn aggregate(fields: Array<ValueType>, kind: u8, span: Span, var errors: Array<Diagnostic>): ValueType {
    var layouts: Array<Layout> = [];
    var copyable = true;
    var explicit = true;
    var payload = true;
    var name = String.new("(");
    var i: usize = 0;
    while i < fields.len() {
        layouts.push(Layout.new(fields[i].size,fields[i].align));
        copyable = copyable && fields[i].copyable;
        explicit = explicit && fields[i].explicit;
        payload = payload && fields[i].payload;
        if i>0 { name.append(","); }
        name.append_string(fields[i].name);
        i += 1;
    }
    name.append(")");
    let result = compound(layouts,kind==10);
    if result.layout.error != 0 {
        let message = if kind==10 { "invalid enum layout: ObjectTooLarge" }
            else if kind==19 { "invalid struct layout: ObjectTooLarge" }
            else { "invalid tuple layout: ObjectTooLarge" };
        return fail(span,"E0318",message,errors);
    }
    return ValueType.new(name,result.layout.size,result.layout.align,copyable,payload,explicit);
}

pub fn fixed(ty: ValueType, count: u64, span: Span, var errors: Array<Diagnostic>): ValueType {
    let layout = Layout.new(ty.size,ty.align);
    let result = layout.array(count);
    if result.error != 0 { return fail(span,"E0318","invalid array layout: ObjectTooLarge",errors); }
    var name = String.new("{");
    name.append_string(ty.name);
    name.append(";");
    append_number(name,count as usize);
    name.append("}");
    return ValueType.new(name,result.size,result.align,ty.copyable,ty.payload,ty.explicit);
}

fn flag(var name: String, value: bool) {
    if value { name.append("true"); } else { name.append("false"); }
}

pub fn callable(ty: SyntaxNode, parts: Array<ValueType>): ValueType {
    var name = String.new("fn");
    if (ty.flags & 16)!=0 { name.append("C"); }
    flag(name,(ty.flags & 1)!=0);
    name.append(":");
    flag(name,(ty.flags & 2)!=0);
    name.append(":");
    flag(name,(ty.flags & 4)!=0);
    name.append("(");
    var i: usize = 0;
    while i+1 < parts.len() {
        if i>0 { name.append(","); }
        flag(name,(ty.children[i].flags & 8)!=0);
        name.append_string(parts[i].name);
        i += 1;
    }
    name.append(")->");
    name.append_string(parts[i].name);
    return ValueType.new(name,8,8,true,false,true);
}
