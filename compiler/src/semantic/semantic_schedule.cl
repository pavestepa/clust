// Lower the schedule chosen by ARCO after the recurrence proof.
use core.string.String;
use crate.ir_module.Module;
use crate.ir_text.number;

// A caret in a trusted template denotes a schedule-private LLVM name.
// Only template text is interpreted. Operands, types, literals and original
// MIR labels pass through unchanged. Preserve the first schedule's spelling.
pub class Code {
    pub text: String;
    prefix: String;
    new(pre: usize, count: usize) {
        self.text = String.new("");
        var prefix = String.new("");
        if count>1 {
            prefix.append("region");
            prefix.append_string(number(pre));
            prefix.append(".");
        }
        self.prefix = prefix;
    }

    fn part(var self, pattern: str, offset: usize): usize {
        var i = offset;
        while i<str_byte_len(pattern) {
            let c = str_byte_at(pattern,i);
            i += 1;
            if c==126 { break; }
            if c==94 { self.text.append_string(self.prefix); }
            else { crate.diagnostic.append_scalar(self.text,c as u32); }
        }
        return i;
    }

    pub fn append(var self, pattern: str) { self.part(pattern,0); }

    pub fn one(var self, pattern: str, a: String) {
        let i = self.part(pattern,0);
        self.text.append_string(a);
        self.part(pattern,i);
    }

    pub fn two(var self, pattern: str, a: String, b: String) {
        var i = self.part(pattern,0);
        self.text.append_string(a);
        i = self.part(pattern,i);
        self.text.append_string(b);
        self.part(pattern,i);
    }

    pub fn three(var self, pattern: str, a: String, b: String, c: String) {
        var i = self.part(pattern,0);
        self.text.append_string(a);
        i = self.part(pattern,i);
        self.text.append_string(b);
        i = self.part(pattern,i);
        self.text.append_string(c);
        self.part(pattern,i);
    }
}

// Within a tile, byte weights run from zero to B-1. Evaluate
// (base+1)*sum(y) + sum(k*y), then restart the weights. The last
// incomplete vector is handled by the same scalar loop as S1.
pub fn dot(var out: Code, var m: Module, block: usize) {
    m.declare(String.new("declare <4 x i32> @llvm.aarch64.neon.udot.v4i32.v16i8(<4 x i32>, <16 x i8>, <16 x i8>)"));
    m.declare(String.new("declare i32 @llvm.vector.reduce.add.v4i32(<4 x i32>)"));
    out.append("  %^sd.rounded = and i64 %^sf.n, -16\n");
    out.append("  br label %^sf.test\n");
    out.append("^sf.test:\n");
    out.append("  %^sf.i = phi i64 [0, %^sf.enter], [%^sd.next, %^sd.commit]\n");
    out.append("  %^sf.a = phi i64 [0, %^sf.enter], [%^sd.total2, %^sd.commit]\n");
    out.append("  %^sd.remain = sub i64 %^sd.rounded, %^sf.i\n");
    out.one("  %^sd.small = icmp ult i64 %^sd.remain, ~\n",number(block));
    out.one("  %^sd.size = select i1 %^sd.small, i64 %^sd.remain, i64 ~\n",number(block));
    out.append("  %^sd.end = add i64 %^sf.i, %^sd.size\n");
    out.append("  %^sd.done = icmp eq i64 %^sf.i, %^sd.rounded\n");
    out.append("  br i1 %^sd.done, label %^sf.tail, label %^sd.inner\n");
    out.append("^sd.inner:\n");
    out.append("  %^sd.i = phi i64 [%^sf.i, %^sf.test], [%^sd.next, %^sd.inner]\n");
    out.append("  %^sd.idx = phi <16 x i8> [<i8 0, i8 1, i8 2, i8 3, i8 4, i8 5, i8 6, i8 7, i8 8, i8 9, i8 10, i8 11, i8 12, i8 13, i8 14, i8 15>, %^sf.test], [%^sd.idx2, %^sd.inner]\n");
    out.append("  %^sd.s = phi <4 x i32> [zeroinitializer, %^sf.test], [%^sd.s2, %^sd.inner]\n");
    out.append("  %^sd.t = phi <4 x i32> [zeroinitializer, %^sf.test], [%^sd.t2, %^sd.inner]\n");
    out.append("  %^sd.xp = getelementptr i8, ptr %^sf.x, i64 %^sd.i\n");
    out.append("  %^sd.vp = getelementptr i8, ptr %^sf.v, i64 %^sd.i\n");
    out.append("  %^sd.p = load <16 x i8>, ptr %^sd.xp, align 1\n");
    out.append("  %^sd.q = load <16 x i8>, ptr %^sd.vp, align 1\n");
    out.append("  %^sd.delta = mul <16 x i8> %^sd.q, %^sf.splat\n");
    out.append("  %^sd.y = add <16 x i8> %^sd.p, %^sd.delta\n");
    out.append("  %^sd.s2 = call <4 x i32> @llvm.aarch64.neon.udot.v4i32.v16i8(<4 x i32> %^sd.s, <16 x i8> %^sd.y, <16 x i8> <i8 1, i8 1, i8 1, i8 1, i8 1, i8 1, i8 1, i8 1, i8 1, i8 1, i8 1, i8 1, i8 1, i8 1, i8 1, i8 1>)\n");
    out.append("  %^sd.t2 = call <4 x i32> @llvm.aarch64.neon.udot.v4i32.v16i8(<4 x i32> %^sd.t, <16 x i8> %^sd.y, <16 x i8> %^sd.idx)\n");
    out.append("  %^sd.idx2 = add <16 x i8> %^sd.idx, <i8 16, i8 16, i8 16, i8 16, i8 16, i8 16, i8 16, i8 16, i8 16, i8 16, i8 16, i8 16, i8 16, i8 16, i8 16, i8 16>\n");
    out.append("  %^sd.next = add i64 %^sd.i, 16\n");
    out.append("  %^sd.last = icmp eq i64 %^sd.next, %^sd.end\n");
    out.append("  br i1 %^sd.last, label %^sd.commit, label %^sd.inner\n");
    out.append("^sd.commit:\n");
    out.append("  %^sd.sm = call i32 @llvm.vector.reduce.add.v4i32(<4 x i32> %^sd.s2)\n");
    out.append("  %^sd.tm = call i32 @llvm.vector.reduce.add.v4i32(<4 x i32> %^sd.t2)\n");
    out.append("  %^sd.s64 = zext i32 %^sd.sm to i64\n");
    out.append("  %^sd.t64 = zext i32 %^sd.tm to i64\n");
    out.append("  %^sd.weight = add i64 %^sf.i, 1\n");
    out.append("  %^sd.coarse = mul i64 %^sd.weight, %^sd.s64\n");
    out.append("  %^sd.part = add i64 %^sd.coarse, %^sd.t64\n");
    out.append("  %^sd.total2 = add i64 %^sf.a, %^sd.part\n");
    out.append("  br label %^sf.test\n");
    out.append("^sf.tail:\n");
}
