mod type_layout;
use crate.type_layout.{TypeLayout,Shape};
use core.string.String;
mod integer;
mod layout;
mod storage;
use crate.integer.{Integer,literal,from_float_bits};
use crate.layout.{Layout,compound};
use crate.storage.{Modes,Conflict};

extern "C" fn getchar(): i32;
extern "C" fn putchar(ch: i32): i32;

fn read(size: u32): u128 {
    var value: u128 = 0;
    var shift: u32 = 0;
    while shift < size*8 {
        var next: i32 = 0;
        unsafe* { next = getchar(); }
        assert(next >= 0);
        value = value | ((next as u128) << shift);
        shift += 8;
    }
    return value;
}

fn write_bits(value: u128, size: u32) {
    var shift: u32 = 0;
    while shift < size*8 {
        unsafe* { putchar(((value >> shift) & 255) as i32); }
        shift += 8;
    }
}

fn evaluate(op: u8, ty: u8, other: u8, checked: bool, a: u128, b: u128): Integer {
    let x = Integer.new(ty,a,0);
    let y = Integer.new(other,b,0);
    if op < 10 { return x.binary(op,y,checked); }
    if op == 10 { return x.negate(checked); }
    if op == 11 { return x.complement(); }
    if op == 12 { return x.convert(other); }
    if op == 13 { return x.compare(y); }
    if op == 14 { return literal(ty,a,checked); }
    return from_float_bits(ty,a as u64);
}

fn layouts(op: u8) {
    let count = read(2) as usize;
    var fields: Array<Layout> = [];
    var i: usize = 0;
    var invalid: u8 = 0;
    while i < count {
        let size = read(8) as u64;
        let align = read(8) as u64;
        let field = Layout.new(size,align);
        if invalid == 0 { invalid = field.error; }
        fields.push(field);
        i += 1;
    }
    if op == 16 {
        let result = fields[0].array(read(8) as u64);
        write_bits(result.error as u128,1);
        if result.error == 0 { write_bits(result.size as u128,8); write_bits(result.align as u128,8); }
        return;
    }
    if invalid != 0 { write_bits(invalid as u128,1); return; }
    let result = compound(fields,op == 18);
    write_bits(result.layout.error as u128,1);
    if result.layout.error != 0 { return; }
    write_bits(result.layout.size as u128,8);
    write_bits(result.layout.align as u128,8);
    if op == 18 {
        write_bits(if result.tag { 1 } else { 0 },1);
        write_bits(result.payload as u128,8);
    } else {
        i = 0;
        while i < result.offsets.len() { write_bits(result.offsets[i] as u128,8); i += 1; }
    }
}

fn conflict(result: Conflict) {
    write_bits(result.code as u128,1);
    if result.code == 2 { write_bits(result.first as u128,4); write_bits(result.second as u128,4); }
}

fn storage_modes() {
    var modes = Modes.new();
    let count = read(2) as usize;
    var i: usize = 0;
    while i < count { modes.variable(); i += 1; }
    let steps = read(2) as usize;
    i = 0;
    while i < steps {
        let op = read(1) as u8;
        let left = read(2) as usize;
        let right = read(2) as usize;
        if op == 0 { conflict(modes.unify(left,right)); }
        else { conflict(modes.constrain(left,op,i as u32)); }
        write_bits(modes.requirement(left) as u128,1);
        i += 1;
    }
    let values = modes.finish();
    i = 0;
    while i < values.len() { write_bits(values[i] as u128,1); i += 1; }
}

fn main():i32 {
    while true {
        var op: i32 = 0;
        unsafe* { op = getchar(); }
        if op < 0 { break; }
        if op < 16 {
            let ty = read(1) as u8;
            let other = read(1) as u8;
            let checked = read(1) != 0;
            let a = read(16);
            let b = read(16);
            let result = evaluate(op as u8,ty,other,checked,a,b);
            write_bits(result.error as u128,1);
            if result.error == 0 { write_bits(result.raw,16); }
        } else if op <= 18 { layouts(op as u8); }
        else if op==19 { storage_modes(); }
        else { typed_layout(); }
    }
    return 0;
}

fn leaf(tag: u8): Shape {
    if tag < 12 { return Shape.Integer(tag); }
    if tag==12 { return Shape.Unit; }
    if tag==13 { return Shape.Bool; }
    if tag==14 { return Shape.Char; }
    if tag==15 { return Shape.F32; }
    if tag==16 { return Shape.F64; }
    if tag==17 { return Shape.Str; }
    if tag==18 { return Shape.Pointer; }
    if tag==19 { return Shape.Function; }
    if tag==20 { return Shape.Class; }
    if tag==21 { return Shape.Task; }
    assert(tag==22);
    return Shape.StoredView;
}

fn read_type(tag: u8): TypeLayout {
    var fields: Array<TypeLayout> = [];
    if tag < 23 { return TypeLayout.new(leaf(tag),fields); }
    if tag == 24 {
        let count = read(8) as u64;
        fields.push(read_type(read(1) as u8));
        return TypeLayout.new(Shape.FixedArray(count),fields);
    }
    let count = read(2) as usize;
    while fields.len() < count {
        if tag==26 { fields.push(read_type(23)); }
        else { fields.push(read_type(read(1) as u8)); }
    }
    let shape = if tag==23 { Shape.Tuple } else if tag==25 { Shape.Record } else { Shape.Enum };
    return TypeLayout.new(shape,fields);
}

fn typed_layout() {
    let ty = read_type(read(1) as u8);
    var errors: Array<String> = [];
    let result = ty.resolve(errors);
    if errors.len()==0 {
        write_bits(0,1);
        write_bits(result.size as u128,8);
        write_bits(result.align as u128,8);
    } else {
        write_bits(1,1);
        let message = errors[0];
        write_bits(message.len() as u128,2);
        var i: usize = 0;
        while i < message.len() { write_bits(message.at(i) as u128,1); i += 1; }
    }
}
