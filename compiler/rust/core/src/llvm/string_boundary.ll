; A valid UTF-8 string can be split at the end or before a leading byte.
define internal i1 @clust.str.boundary(ptr %data, i64 %length, i64 %index) {
entry:
  %inside = icmp ult i64 %index, %length
  br i1 %inside, label %check, label %end
end:
  %equal = icmp eq i64 %index, %length
  ret i1 %equal
check:
  %address = getelementptr i8, ptr %data, i64 %index
  %byte = load i8, ptr %address
  %prefix = and i8 %byte, -64
  %valid = icmp ne i8 %prefix, -128
  ret i1 %valid
}
