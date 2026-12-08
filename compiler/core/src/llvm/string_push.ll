define internal void @clust.string.push(ptr %fault, ptr %self, i32 %code) {
entry:
  %buf = alloca [4 x i8]
  %ascii = icmp ult i32 %code, 128
  br i1 %ascii, label %one, label %multi
one:
  %a = trunc i32 %code to i8
  store i8 %a, ptr %buf
  br label %append
multi:
  %low = trunc i32 %code to i8
  %last_bits = and i8 %low, 63
  %last = or i8 %last_bits, -128
  %shift6 = lshr i32 %code, 6
  %b6 = trunc i32 %shift6 to i8
  %p1 = getelementptr i8, ptr %buf, i64 1
  %two_bytes = icmp ult i32 %code, 2048
  br i1 %two_bytes, label %two, label %long
two:
  %lead2 = or i8 %b6, -64
  store i8 %lead2, ptr %buf
  store i8 %last, ptr %p1
  br label %append
long:
  %p2 = getelementptr i8, ptr %buf, i64 2
  %mid_bits = and i8 %b6, 63
  %mid = or i8 %mid_bits, -128
  %shift12 = lshr i32 %code, 12
  %b12 = trunc i32 %shift12 to i8
  %three_bytes = icmp ult i32 %code, 65536
  br i1 %three_bytes, label %three, label %four
three:
  %lead3 = or i8 %b12, -32
  store i8 %lead3, ptr %buf
  store i8 %mid, ptr %p1
  store i8 %last, ptr %p2
  br label %append
four:
  %shift18 = lshr i32 %code, 18
  %b18 = trunc i32 %shift18 to i8
  %lead4 = or i8 %b18, -16
  %next_bits = and i8 %b12, 63
  %next = or i8 %next_bits, -128
  %p3 = getelementptr i8, ptr %buf, i64 3
  store i8 %lead4, ptr %buf
  store i8 %next, ptr %p1
  store i8 %mid, ptr %p2
  store i8 %last, ptr %p3
  br label %append
append:
  %count = phi i64 [1, %one], [2, %two], [3, %three], [4, %four]
  call void @clust.string.append(ptr %fault, ptr %self, ptr %buf, i64 %count)
  ret void
}
