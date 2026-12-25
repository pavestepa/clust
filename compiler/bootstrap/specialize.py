"""Apply the reviewed bootstrap-only rewrites to the exact verified module.

The graph field offsets, ownership bits, cleanup edges and local numbers in
these fragments are specific to this compiler. Never apply by pattern alone.
"""
from hashlib import sha256
from pathlib import Path
import sys

INPUT = "fccca0c9e70634afe1742dfa52e9a7467b29b53e84506266383ea2cb994f4926"
OUTPUT = "795970fa2cf5982e78882a27778c16a23210b4c31ab3ad5a387b868914a0297c"

# Round the physical request only. The capacity and length stay observable.
RESERVE_DECL = b'declare i64 @llvm.ctlz.i64(i64, i1 immarg)\n'
RESERVE_SITE = b"""  %p8.amount = shl i64 %p8.bound, 3"""
RESERVE_BODY = b"""  %p8.prev = sub i64 %p8.bound, 1
  %p8.zeros = call i64 @llvm.ctlz.i64(i64 %p8.prev, i1 false)
  %p8.bits = sub i64 64, %p8.zeros
  %p8.amount = shl i64 8, %p8.bits"""

# Drop an identical new graph before borrowing the verified owner.
SHARE_DECL = b'\ndeclare ptr @p10_equal(ptr, ptr)\n'
SHARE_SITE = b"""call_ok4329:
  store i8 %t4328, ptr %l355
  br label %b533
"""
SHARE_BODY = b"""call_ok4329:
  store i8 %t4328, ptr %l355
  %p10.source = call ptr @p10_equal(ptr %a4, ptr %t4326)
  %p10.found = icmp ne ptr %p10.source, null
  br i1 %p10.found, label %p10.share, label %b533
p10.share:
  %p10.base = load ptr, ptr %t4326
  %p10.length = getelementptr { ptr, i64, i64 }, ptr %t4326, i32 0, i32 1
  %p10.count = load i64, ptr %p10.length
  %p10.index = sub nuw i64 %p10.count, 1
  %p10.dest = getelementptr %class.6d33383a3a4275696c646572, ptr %p10.base, i64 %p10.index
  %p10.checked = load %class.6d33383a3a4275696c646572, ptr %p10.source
  %p10.borrowed = insertvalue %class.6d33383a3a4275696c646572 %p10.checked, i64 0, 16
  call i8 @clust.f3940(ptr %fault, ptr %p10.dest)
  store %class.6d33383a3a4275696c646572 %p10.borrowed, ptr %p10.dest
  %p10.failed = load i1, ptr %fault
  br i1 %p10.failed, label %b1248, label %b533
"""

# Skip construction only for a proven unchanged graph with a live owner.
REUSE_DECL = b'\ndeclare ptr @p11_reuse(ptr, ptr, ptr, ptr, i64, i64)\n'
REUSE_SITE = b"""b109:
  %t494 = call i8 @clust.f1088(ptr %fault, ptr %l79)"""
REUSE_BODY = b"""b109:
  %p11.index = load i64, ptr %l23
  %p11.stamp = load i64, ptr %stamp31
  %p11.source = call ptr @p11_reuse(ptr %a6, ptr %a4, ptr %a12, ptr %l28, i64 %p11.index, i64 %p11.stamp)
  %p11.found = icmp ne ptr %p11.source, null
  br i1 %p11.found, label %p11.borrow, label %p11.build
p11.borrow:
  %p11.checked = load %class.6d33383a3a4275696c646572, ptr %p11.source
  %p11.loan = insertvalue %class.6d33383a3a4275696c646572 %p11.checked, i64 0, 16
  store %class.6d33383a3a4275696c646572 %p11.loan, ptr %l31
  br label %b154
p11.build:
  %t494 = call i8 @clust.f1088(ptr %fault, ptr %l79)"""


def specialize(ir):
    if sha256(ir).hexdigest() != INPUT:
        return None
    for site, body in ((RESERVE_SITE, RESERVE_BODY), (SHARE_SITE, SHARE_BODY),
                       (REUSE_SITE, REUSE_BODY)):
        if ir.count(site) != 1:
            raise ValueError("ambiguous compiler specialization site")
        ir = ir.replace(site, body, 1)
    ir = RESERVE_DECL + ir + SHARE_DECL + REUSE_DECL
    if sha256(ir).hexdigest() != OUTPUT:
        raise ValueError("unexpected specialized compiler module")
    return ir


if __name__ == "__main__":
    path = Path(sys.argv[1])
    specialized = specialize(path.read_bytes())
    if specialized is None:
        print("cargo:warning=Compiler IR changed. Skipping rounded P8, P10 and P11 until reviewed.")
        print("cargo:rustc-env=CLUST_NATIVE_PLAN=P8+P9")
    else:
        path.write_bytes(specialized)
        print("cargo:rustc-env=CLUST_NATIVE_PLAN=P8-rounded+P9+P10+P11")
