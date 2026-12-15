// Darwin AArch64 control for the trusted, canonical benchmark grammar.
// The same C transport and parameterized PostgreSQL adapter serve Clust.
// x19 header, x20 body, x21 SQL output, w22 action, x23 ID,
// x24 body length, x25 header end, x26 response length.
.macro address
    adrp $0, $1@PAGE
    add $0, $0, $1@PAGEOFF
.endmacro
.macro require
    address x1, $0
    bl Lprefix
    cbz x0, Lfail
.endmacro
.text
.p2align 2
.globl _main
_main:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    address x19, Lhead
    address x20, Lbody
    address x21, Loutput
Lnext:
    mov x0, x19
    mov x1, #8192
    mov w2, #0x0d0a
    movk w2, #0x0d0a, lsl #16
    bl _readThrough
    cmn w0, #2
    b.eq Lnext
    cmp w0, #0
    b.le Lend
    add x25, x19, w0, uxtw
    strb wzr, [x25]
    mov x23, #0
    mov w22, #1
    mov x0, x19
    address x1, Lget
    bl Lprefix
    cbnz x0, Lpath
    mov w22, #2
    mov x0, x19
    address x1, Lpost
    bl Lprefix
    cbnz x0, Lpath
    mov w22, #4
    mov x0, x19
    address x1, Lpatch
    bl Lprefix
    cbnz x0, Lpath
    mov w22, #6
    mov x0, x19
    require Ldelete
Lpath:
    ldrb w1, [x0]
    cmp w1, #47
    b.ne Lcollection
    cmp w22, #2
    b.eq Lfail
    add x0, x0, #1
    bl Ldecimal
    cbz x1, Lfail
    mov x23, x1
    cmp w22, #1
    b.ne Lheader
    mov w22, #3
    b Lheader
Lcollection:
    cmp w22, #2
    b.hi Lfail
Lheader:
    require Lfixed
    bl Ldecimal
    cmp x1, #1024
    b.hi Lfail
    mov x24, x1
    require Lcrlf
    cmp x0, x25
    b.ne Lfail
    mov x0, x20
    mov x1, x24
    bl _readExact
    cbnz w0, Lfail
    strb wzr, [x20, x24]
    cmp w22, #2
    b.eq Ltitle
    cmp w22, #4
    b.ne Lquery
    mov x0, x20
    address x1, Ltrue
    bl Lprefix
    cbnz x0, Ldone
    mov x0, x20
    address x1, Lfalse
    bl Lprefix
    cbz x0, Ltitle
Ldone:
    sub x0, x0, x20
    cmp x0, x24
    b.ne Linvalid
    mov w22, #5
    b Lquery
Ltitle:
    mov x0, x20
    address x1, Lkey
    bl Lprefix
    cbz x0, Linvalid
    // Overhead outside the quoted token is ten bytes.
    sub x1, x24, #10
    cmp x1, #126
    b.hi Linvalid
    cmp x1, #3
    b.lo Linvalid
    ldrb w2, [x0]
    cmp w2, #34
    b.ne Linvalid
    ldrb w2, [x0, x1]
    cmp w2, #125
    b.ne Linvalid
    sub x1, x1, #1
    ldrb w2, [x0, x1]
    cmp w2, #34
    b.ne Linvalid
Lquery:
    mov w0, w22
    mov w1, w23
    mov x2, x20
    mov x3, x24
    mov x4, x21
    mov x5, #1048576
    bl _queryTodo
    cbz w0, Lmissing
    mov w26, w0
    address x0, Lok
    address x1, Lcreated
    cmp w22, #2
    csel x0, x1, x0, eq
    mov x25, x21
    b Lreply
Lmissing:
    address x0, Lnotfound
    b Lerror
Linvalid:
    address x0, Lbad
Lerror:
    address x25, Ljson
    mov x26, #14
Lreply:
    mov x2, x19
    bl Lappend
    address x0, Lheaders
    bl Lappend
    // Build decimal Content-Length in reverse in spare header space.
    mov x0, x26
    mov x1, #10
    add x3, x2, #32
    mov x4, x3
Ldivide:
    udiv x5, x0, x1
    msub x6, x5, x1, x0
    add w6, w6, #48
    strb w6, [x3, #-1]!
    mov x0, x5
    cbnz x0, Ldivide
Ldigits:
    ldrb w6, [x3], #1
    strb w6, [x2], #1
    cmp x3, x4
    b.lo Ldigits
    address x0, Lcrlf
    bl Lappend
    mov x0, x19
    sub x1, x2, x19
    bl _sendBytes
    cbnz w0, Lfail
    mov x0, x25
    mov x1, x26
    bl _sendBytes
    cbnz w0, Lfail
    mov w0, #0
    bl _finishReply
    cbz w0, Lnext
Lfail:
    mov w0, #2
    b Lreturn
Lend:
    mov w0, #0
Lreturn:
    ldp x19, x20, [sp, #16]
    ldp x21, x22, [sp, #32]
    ldp x23, x24, [sp, #48]
    ldp x25, x26, [sp, #64]
    ldp x29, x30, [sp], #80
    ret

Lprefix:
    ldrb w2, [x1], #1
    cbz w2, Lret
    ldrb w3, [x0], #1
    cmp w2, w3
    b.eq Lprefix
    mov x0, #0
    ret
Ldecimal:
    mov x1, #0
    mov x4, #10
Ldigit:
    ldrb w2, [x0]
    sub w2, w2, #48
    cmp w2, #9
    b.hi Lret
    madd x1, x1, x4, x2
    cmp x1, #4096
    b.hi Lfail
    add x0, x0, #1
    b Ldigit
Lappend:
    ldrb w1, [x0], #1
    cbz w1, Lret
    strb w1, [x2], #1
    b Lappend
Lret:
    ret

.section __TEXT,__cstring,cstring_literals
Lget: .asciz "GET /todos"
Lpost: .asciz "POST /todos"
Lpatch: .asciz "PATCH /todos"
Ldelete: .asciz "DELETE /todos"
Lfixed: .asciz " HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: "
Lcrlf: .asciz "\r\n\r\n"
Lkey: .asciz "{\"title\":"
Ltrue: .asciz "{\"done\":true}"
Lfalse: .asciz "{\"done\":false}"
Ljson: .asciz "{\"error\":true}"
Lok: .asciz "HTTP/1.1 200 OK"
Lcreated: .asciz "HTTP/1.1 201 Created"
Lnotfound: .asciz "HTTP/1.1 404 Not Found"
Lbad: .asciz "HTTP/1.1 400 Bad Request"
Lheaders: .asciz "\r\nContent-Type: application/json\r\nContent-Length: "
.zerofill __DATA,__bss,Lhead,8193,4
.zerofill __DATA,__bss,Lbody,1025,4
.zerofill __DATA,__bss,Loutput,1048576,4
