// T4. Recognize decoding a packed little-endian field. A mask records
// the source lanes already used in a partial result. Only disjoint lanes
// can be added. Reject hidden effects and all other forms of arithmetic.
use core.string.String;
use crate.flow.Builder;
use crate.hir.Node;
use crate.ir_module.Module;
use crate.ir_format.{fmt1,fmt2,fmt3};
use crate.ir_text.{id,number};
use crate.puro_graph.{direct,method};

// Values are unknown (0), byte vector (1), record index (2), literal (3),
// byte offset (4), byte loan (5), byte (6), widened byte (7), lane mask (8).
pub fn width(f: Builder, functions: Array<Node>, m: Module): usize {
    if f.parameters.len()!=2 || f.blocks.len()>192 || !f.result.equals(String.new("usize")) ||
       !crate.native_tools.arm64() { return 0; }
    let input = f.parameters[0];
    let index = f.parameters[1];
    if (f.locals[input].flags & 3)!=1 || !f.locals[input].ty.equals(String.new("$core_vec<u8>")) ||
        (f.locals[index].flags & 3)!=0 || !f.locals[index].ty.equals(String.new("usize")) { return 0; }
    var tags: Array<u8> = [];
    var values: Array<usize> = [];
    while tags.len()<f.locals.len() {
        let local = f.locals[tags.len()];
        if (local.flags & 3)==2 || (!local.ty.equals(String.new("usize")) &&
           !local.ty.equals(String.new("u8")) && !((local.flags & 3)==1 &&
            local.ty.equals(String.new("$core_vec<u8>")))) { return 0; }
        tags.push(0);
        values.push(0);
    }
    tags[input] = 1;
    tags[index] = 2;
    let one: usize = 1;
    var n: usize = 0;
    var pc = f.entry+0;
    var fuel = f.blocks.len()+0;
    while fuel>0 {
        fuel -= 1;
        let b = f.blocks[pc];
        pc = b.next;
        if b.kind==2 {
            let r = b.target;
            if n==0 || r.kind!=1 || tags[r.slot]!=8 || values[r.slot]!=(one << n)-1 { return 0; }
            return n;
        }
        if b.kind==5 || b.kind==3 || (b.kind==6 && b.target.children.len()==0) { continue; }
        if b.kind!=7 || b.target.children.len()!=0 || b.args.len()==0 { return 0; }
        let dst = b.target.slot;
        let a = b.args[0];
        var tag: u8 = 0;
        var v: usize = 0;
        if b.op==1 && a.kind==3 && a.ty.equals(String.new("usize")) {
            v = a.bits as usize;
            tag = 3;
        } else if a.kind==1 || a.kind==2 {
            let x = tags[a.slot]+0;
            let u = values[a.slot]+0;
            v = u;
            if ((b.op==1 && a.kind==1) || (b.op==2 && a.kind==2)) && a.children.len()==0 {
                tag = x;
            } else if b.op==4 && direct(a,a.slot) && x==1 {
                tag = 1;
            } else if b.op==8 && direct(a,a.slot) && x==1 && b.args.len()==2 &&
                      m.views[b.slot] && method(functions[b.slot].name)==5 &&
                      b.args[1].kind==1 && tags[b.args[1].slot]==4 {
                tag = 5;
                v = values[b.args[1].slot];
            } else if b.op==2 && direct(a,a.slot) && x==5 {
                tag = 6;
            } else if b.op==7 && a.kind==1 && x==6 && b.name.equals(String.new("usize")) {
                if u==0 { tag = 8; v = 1; }
                else { tag = 7; }
            } else if b.op==6 && b.args.len()==2 && a.kind==1 && b.args[1].kind==1 &&
                      f.locals[dst].ty.equals(String.new("usize")) {
                let y = tags[b.args[1].slot];
                let w = values[b.args[1].slot];
                if b.name.equals(String.new("*")) && y==3 {
                    if x==2 && (w==2 || w==4 || w==8) && (n==0 || n==w) {
                        tag = 4;
                        v = 0;
                        n = w;
                    } else if x==7 && u<n && w==(one << (8*u)) {
                        tag = 8;
                        v = one << u;
                    }
                } else if b.name.equals(String.new("+")) {
                    if x==4 && u==0 && y==3 && w<n { tag = 4; v = w; }
                    else if x==8 && y==8 && (u & w)==0 { tag = 8; v = u | w; }
                }
            }
        }
        if tag==0 { return 0; }
        tags[dst] = tag;
        values[dst] = v;
    }
    return 0;
}

pub fn emit(var out: String, var m: Module, f: Builder, n: usize, name: String) {
    if m.explain {
        m.explanation.append_string(fmt2("PURO ~ T4 packed little-endian field, bytes=~\n",name,number(n)));
    }
    let data = id("%a",f.parameters[0]);
    let index = id("%a",f.parameters[1]);
    let ty = id("i",8*n);
    out.append_string(fmt1("  %field.lp = getelementptr { ptr, i64, i64 }, ptr ~, i32 0, i32 1\n  %field.len = load i64, ptr %field.lp\n",data));
    // Compare before multiplication. The fallback retains original fault sites.
    out.append_string(fmt2("  %field.count = udiv i64 %field.len, ~\n  %field.inside = icmp ult i64 ~, %field.count\n",number(n),index));
    out.append("  br i1 %field.inside, label %field.load, label %field.slow\nfield.load:\n");
    out.append_string(fmt3("  %field.base = load ptr, ptr ~\n  %field.offset = mul i64 ~, ~\n",data,index,number(n)));
    out.append_string(fmt1("  %field.ptr = getelementptr i8, ptr %field.base, i64 %field.offset\n  %field.raw = load ~, ptr %field.ptr, align 1\n",ty));
    if n==8 { out.append("  ret i64 %field.raw\n"); }
    else { out.append_string(fmt1("  %field.value = zext ~ %field.raw to i64\n  ret i64 %field.value\n",ty)); }
    out.append("field.slow:\n");
}
