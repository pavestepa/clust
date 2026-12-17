; A negative length marks an owned buffer. Its first word stores capacity.
; A nonnegative length describes immutable static bytes.
define internal void @clust.string.append(ptr %fault, ptr %self, ptr %src, i64 %count) {
entry:
  %empty = icmp eq i64 %count, 0
  br i1 %empty, label %done, label %read
read:
  %old = load { ptr, i64 }, ptr %self
  %data = extractvalue { ptr, i64 } %old, 0
  %tag = extractvalue { ptr, i64 } %old, 1
  %owned = icmp slt i64 %tag, 0
  %len = and i64 %tag, 9223372036854775807
  %end = add i64 %len, %count
  %too_large = icmp ugt i64 %end, 9223372036854775799
  br i1 %too_large, label %fail, label %capacity
capacity:
  br i1 %owned, label %header, label %allocate
header:
  %base = getelementptr i8, ptr %data, i64 -8
  %cap = load i64, ptr %base
  %fits = icmp ule i64 %end, %cap
  br i1 %fits, label %write, label %allocate
allocate:
  %previous = phi ptr [null, %capacity], [%base, %header]
  %previous_cap = phi i64 [0, %capacity], [%cap, %header]
  %twice = shl i64 %previous_cap, 1
  %large = icmp ugt i64 %twice, %end
  %legal = icmp ule i64 %twice, 9223372036854775799
  %grow = and i1 %large, %legal
  %chosen = select i1 %grow, i64 %twice, i64 %end
  %small = icmp ult i64 %chosen, 16
  %newcap = select i1 %small, i64 16, i64 %chosen
  %bytes = add i64 %newcap, 8
  %same = icmp eq ptr %src, %data
  %fix = and i1 %same, %owned
  %new = call ptr @realloc(ptr %previous, i64 %bytes)
  %null = icmp eq ptr %new, null
  br i1 %null, label %fail, label %grown
grown:
  store i64 %newcap, ptr %new
  %payload = getelementptr i8, ptr %new, i64 8
  %source = select i1 %fix, ptr %payload, ptr %src
  br i1 %owned, label %write, label %prefix
prefix:
  call void @llvm.memcpy.p0.p0.i64(ptr %payload, ptr %data, i64 %len, i1 false)
  br label %write
write:
  %dst = phi ptr [%data, %header], [%payload, %grown], [%payload, %prefix]
  %input = phi ptr [%src, %header], [%source, %grown], [%source, %prefix]
  %tail = getelementptr i8, ptr %dst, i64 %len
  call void @llvm.memmove.p0.p0.i64(ptr %tail, ptr %input, i64 %count, i1 false)
  %mark = or i64 %end, -9223372036854775808
  %partial = insertvalue { ptr, i64 } zeroinitializer, ptr %dst, 0
  %result = insertvalue { ptr, i64 } %partial, i64 %mark, 1
  store { ptr, i64 } %result, ptr %self
  br label %done
fail:
  store i1 true, ptr %fault
  br label %done
done:
  ret void
}
