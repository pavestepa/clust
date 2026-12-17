use crate.ir_format.{fmt3};
// Rust's DefaultHasher gives private constant globals a reproducible name.
// SipHash-1-3 with both keys zero. Each UTF-8 string ends with 0xff.
use core.string.String;
use crate.flow.{Builder,Block};
use crate.nominals.Registry;
use crate.modules.ModuleDecl;
use crate.ir_body.{Body,Value};
use crate.ir_module.Module;
use crate.ir_text.{number,hex,id};
use crate.ir_types.reference;

fn add(a: u64, b: u64): u64 {
    return (((a as u128)+(b as u128)) & 18446744073709551615) as u64;
}

fn rot(v: u64, n: u64): u64 {
    return (v << n) | (v >> (64-n));
}

class Hash {
    a: u64;
    b: u64;
    c: u64;
    d: u64;
    tail: u64;
    size: u64;
    new() {
        self.a = 8317987319222330741;
        self.b = 7237128888997146477;
        self.c = 7816392313619706465;
        self.d = 8387220255154660723;
        self.tail = 0;
        self.size = 0;
    }

    fn round(var self) {
        self.a = add(self.a,self.b);
        self.b = rot(self.b,13) ^ self.a;
        self.a = rot(self.a,32);
        self.c = add(self.c,self.d);
        self.d = rot(self.d,16) ^ self.c;
        self.a = add(self.a,self.d);
        self.d = rot(self.d,21) ^ self.a;
        self.c = add(self.c,self.b);
        self.b = rot(self.b,17) ^ self.c;
        self.c = rot(self.c,32);
    }

    fn word(var self) {
        self.d = self.d ^ self.tail;
        self.round();
        self.a = self.a ^ self.tail;
        self.tail = 0;
    }

    pub fn push(var self, text: String) {
        var i: usize = 0;
        while i<=text.len() {
            let byte: u64 = if i==text.len() {255} else {text.at(i) as u64};
            self.tail = self.tail | (byte << ((self.size & 7)*8));
            self.size += 1;
            if (self.size & 7)==0 { self.word(); }
            i += 1;
        }
    }

    pub fn finish(var self): u64 {
        self.tail = self.tail | (self.size << 56);
        self.word();
        self.c = self.c ^ 255;
        self.round();
        self.round();
        self.round();
        return self.a ^ self.b ^ self.c ^ self.d;
    }
}

pub fn constant_name(ty: String, value: String): String {
    var hash = Hash.new();
    hash.push(ty);
    hash.push(value);
    var name = String.new("@clust.constant.");
    hex(name,hash.finish(),16,false);
    return name;
}

pub fn copy_block(var b: Body, var m: Module, f: Builder, block: Block, dest: Value,
                unwind: usize, types: Registry, items: Array<ModuleDecl>): bool {
    if block.target.children.len()!=0 { return false; }
    let op = block.op;
    if op!=1 && op!=2 && op!=3 && op!=9 { return false; }
    let size = reference(f.locals[block.target.slot],types);
    if size==0 { return false; }
    var ptr = String.new("");
    if op==2 || op==3 {
        let address = crate.ir_values.place(b,m,f,block.args[0],unwind,types,items);
        ptr = crate.expressions.copy_name(address.text);
    } else if op==1 {
        let arg = block.args[0];
        if arg.kind!=1 || (f.locals[arg.slot].flags & 3)!=0 { return false; }
        ptr = id("%l",arg.slot);
    } else {
        var i: usize = 0;
        while i<block.args.len() {
            if block.args[i].kind!=3 { return false; }
            i += 1;
        }
        let value = crate.ir_values.aggregate(b,m,f,block,dest.ty,types,items);
        ptr = constant_name(dest.ty,value);
        m.declare(fmt3("~ = private unnamed_addr constant ~ ~",ptr,dest.ty,value));
    }
    m.declare(String.new("declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)"));
    b.out.append_string(fmt3("  call void @llvm.memcpy.p0.p0.i64(ptr ~, ptr ~, i64 ~, i1 false)\n",dest.text,ptr,number(size)));
    return true;
}
