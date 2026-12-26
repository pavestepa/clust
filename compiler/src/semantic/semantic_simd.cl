// Reuse the checked reduction's complete-prefix proof. If at least one
// vector fits, the final unaligned vector [n-16,n) lies entirely inside
// the same immutable input. Mask the already consumed prefix. Never use
// a speculative out-of-bounds load, even if its lanes would be discarded.
use core.string.String;

pub fn remainder(var out: String, separate: bool) {
    if separate {
        out.append("v.rest:\n  %v.base = phi i64 [%v.sum, %v.body]\n  %v.full = icmp eq i64 %v.limit, %sum.n\n");
        out.append("  br i1 %v.full, label %sum.end, label %v.mask\nv.mask:\n");
    } else {
        out.append("v.rest:\n  %v.base = phi i64 [0, %sum.init], [%v.sum, %v.body]\n  %v.full = icmp eq i64 %v.limit, %sum.n\n");
        out.append("  br i1 %v.full, label %sum.end, label %v.choose\nv.choose:\n  br i1 %v.any, label %v.mask, label %v.tail\nv.mask:\n");
    }
    out.append("  %v.start = sub i64 %sum.n, 16\n  %v.lastptr = getelementptr i8, ptr %sum.data, i64 %v.start\n  %v.bytes = load <16 x i8>, ptr %v.lastptr, align 1\n");
    out.append("  %v.rem = and i64 %sum.n, 15\n  %v.len = trunc i64 %v.rem to i8\n  %v.first = insertelement <16 x i8> poison, i8 %v.len, i32 0\n");
    out.append("  %v.lengths = shufflevector <16 x i8> %v.first, <16 x i8> poison, <16 x i32> zeroinitializer\n");
    out.append("  %v.used = icmp ugt <16 x i8> %v.lengths, <i8 15, i8 14, i8 13, i8 12, i8 11, i8 10, i8 9, i8 8, i8 7, i8 6, i8 5, i8 4, i8 3, i8 2, i8 1, i8 0>\n");
    out.append("  %v.masked = select <16 x i1> %v.used, <16 x i8> %v.bytes, <16 x i8> zeroinitializer\n  %v.lanes = zext <16 x i8> %v.masked to <16 x i16>\n");
    out.append("  %v.partial = call i16 @llvm.vector.reduce.add.v16i16(<16 x i16> %v.lanes)\n  %v.extra = zext i16 %v.partial to i64\n  %v.whole = add i64 %v.base, %v.extra\n  br label %sum.end\n");
    if separate {
        out.append("v.tail:\n  %v.j = phi i64 [0, %sum.init], [%v.inc, %v.tail]\n  %v.c = phi i64 [0, %sum.init], [%v.r, %v.tail]\n");
    } else {
        out.append("v.tail:\n  %v.j = phi i64 [0, %v.choose], [%v.inc, %v.tail]\n  %v.c = phi i64 [0, %v.choose], [%v.r, %v.tail]\n");
    }
    out.append("  %v.p = getelementptr i8, ptr %sum.data, i64 %v.j\n  %v.b = load i8, ptr %v.p\n  %v.y = zext i8 %v.b to i64\n  %v.r = add i64 %v.c, %v.y\n");
    out.append("  %v.inc = add i64 %v.j, 1\n  %v.end = icmp eq i64 %v.inc, %sum.n\n  br i1 %v.end, label %sum.end, label %v.tail\nsum.end:\n");
    out.append("  %sum.r = phi i64 [%v.base, %v.rest], [%v.whole, %v.mask], [%v.r, %v.tail]\n");
}
