// Darwin arm64. Trusted canonical replay only. Buffered stdin, contiguous replies with optional 16 KiB batching.
// x19 header, x20 body, x21 response cursor, x22 row table, x23 high ID,
// x24 method, x25 ID, x26 body length, x27 row, x28 scratch.
.macro addr
    adrp $0, $1@PAGE
    add $0, $0, $1@PAGEOFF
.endmacro
.macro literal
    addr x0, $0
    bl Lappend
.endmacro
.macro expect
    addr x1, $0
    bl Lprefix
    cbz x0, Lbad
.endmacro
.text
.p2align 2
.globl _main
_main:
    stp x29, x30, [sp, #-96]!
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    addr x19, Lhead
    addr x20, Lbody
    addr x22, Lrows
    mov x23, #0
    addr x0, Lenv
    bl _getenv
    addr x1, Lbatch
    str x0, [x1]
    mov x14, #0
    mov x15, #0
Lnext:
    mov x28, #0
    mov w24, #0
Lread:
    bl Lbyte
    tbnz w0, #31, Lend
    strb w0, [x19, x28]
    add x28, x28, #1
    orr w24, w0, w24, lsl #8
    mov w1, #0x0d0a
    movk w1, #0x0d0a, lsl #16
    cmp w24, w1
    b.eq Lmethod
    cmp x28, #8192
    b.lo Lread
    b Lbad
Lmethod:
    strb wzr, [x19, x28]
    mov x0, x19
    mov x24, #1
    addr x1, Lget
    bl Lprefix
    cbnz x0, Lpath
    mov x0, x19
    mov x24, #2
    addr x1, Lpost
    bl Lprefix
    cbnz x0, Lpath
    mov x0, x19
    mov x24, #3
    addr x1, Lpatch
    bl Lprefix
    cbnz x0, Lpath
    mov x0, x19
    mov x24, #4
    expect Ldelete
Lpath:
    expect Ltodos
    mov x25, #0
    ldrb w1, [x0]
    cmp w1, #47
    b.ne Lheader
    add x0, x0, #1
    bl Ldecimal
    cbz x1, Lbad
    mov x25, x1
Lheader:
    expect Lfixed
    bl Ldecimal
    mov x26, x1
    cmp x26, #1024
    b.hi Lbad
    expect Lcrlf
    sub x0, x0, x19
    cmp x0, x28
    b.ne Lbad
    mov x28, #0
    cbz x26, Ldispatch
Lpayload:
    bl Lbyte
    tbnz w0, #31, Lbad
    strb w0, [x20, x28]
    add x28, x28, #1
    cmp x28, x26
    b.lo Lpayload
Ldispatch:
    strb wzr, [x20, x26]
    addr x21, Lout
    add x21, x21, #256
    cbnz x25, Lone
    cmp x24, #1
    b.eq Llist
    cmp x24, #2
    b.ne Lmissing
    cmp x23, #4096
    b.hs Lconflict
    add x25, x23, #1
    add x27, x22, x23, lsl #7
    b Ltitle
Lone:
    cmp x25, x23
    b.hi Lmissing
    sub x1, x25, #1
    add x27, x22, x1, lsl #7
    ldrb w1, [x27]
    cbz w1, Lmissing
    cmp x24, #1
    b.eq Lshow
    cmp x24, #4
    b.eq Lremove
    cmp x24, #3
    b.ne Lmissing
    mov x0, x20
    addr x1, Ltrue
    bl Lprefix
    mov w2, #1
    cbnz x0, Lflag
    mov x0, x20
    addr x1, Lfalse
    bl Lprefix
    mov w2, #0
    cbz x0, Ltitle
Lflag:
    sub x0, x0, x20
    cmp x0, x26
    b.ne Linvalid
    strb w2, [x27, #1]
    b Lshow
Ltitle:
    mov x0, x20
    addr x1, Lkey
    bl Lprefix
    cbz x0, Linvalid
    sub x1, x26, #10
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
    sub x3, x1, #1
    ldrb w2, [x0, x3]
    cmp w2, #34
    b.ne Linvalid
    strb w1, [x27]
    add x2, x27, #2
    bl Lcopy
    cmp x24, #2
    b.ne Lshow
    mov x23, x25
Lshow:
    bl Lrecord
    cmp x24, #2
    b.ne Lok
    addr x0, Lcreated
    b Lreply
Lremove:
    strb wzr, [x27]
    literal Lnull
    b Lok
Llist:
    mov w0, #91
    strb w0, [x21], #1
    mov x25, #0
    mov x28, #0
Lscan:
    cmp x25, x23
    b.hs Ldone
    add x27, x22, x25, lsl #7
    add x25, x25, #1
    ldrb w0, [x27]
    cbz w0, Lscan
    cbz x28, Lfirst
    mov w0, #44
    strb w0, [x21], #1
Lfirst:
    bl Lrecord
    mov x28, #1
    b Lscan
Ldone:
    mov w0, #93
    strb w0, [x21], #1
Lok:
    addr x0, Lsuccess
    b Lreply
Lmissing:
    literal Lerror
    addr x0, Lnotfound
    b Lreply
Lconflict:
    literal Lerror
    addr x0, Lfull
    b Lreply
Linvalid:
    literal Lerror
    addr x0, Lfailure
Lreply:
    addr x28, Lout
    add x28, x28, #256
    sub x26, x21, x28
    mov x21, x19
    bl Lappend
    literal Lheaders
    mov x0, x26
    bl Lnumber
    literal Lcrlf
    // Prepend the small header without moving the serialized payload.
    sub x1, x21, x19
    sub x27, x28, x1
    add x26, x26, x1
    mov x2, x27
    mov x0, x19
    bl Lcopy
    addr x9, Lbatch
    ldr x10, [x9]
    cbz x10, Lsend
Lbuffer:
    addr x9, Lused
    ldr x10, [x9]
    mov x11, #16384
    sub x11, x11, x10
    cmp x26, x11
    csel x11, x26, x11, lo
    mov x0, x27
    mov x1, x11
    addr x2, Lbuffered
    add x2, x2, x10
    bl Lcopy
    add x27, x27, x11
    sub x26, x26, x11
    add x10, x10, x11
    str x10, [x9]
    cmp x10, #16384
    b.lo Lnext
    bl Ldrain
    cbnz x26, Lbuffer
    b Lnext
Lsend:
    mov x1, x27
    mov x2, x26
    bl Lwrite
    b Lnext
Ldrain:
    addr x9, Lused
    ldr x2, [x9]
    str xzr, [x9]
    addr x1, Lbuffered
    cbz x2, Lcopied
Lwrite:
    stp x14, x15, [sp, #-32]!
    stp x29, x30, [sp, #16]
    mov x29, sp
Lmore:
    stp x1, x2, [sp, #-16]!
    mov w0, #1
    bl _write
    ldp x1, x2, [sp], #16
    cmp x0, #0
    b.le Lfailed
    add x1, x1, x0
    subs x2, x2, x0
    b.ne Lmore
    ldp x29, x30, [sp, #16]
    ldp x14, x15, [sp], #32
    ret
Lfailed:
    ldp x29, x30, [sp, #16]
    ldp x14, x15, [sp], #32
    b Lbad
Lbyte:
    cmp x14, x15
    b.lo Lhave
    stp x29, x30, [sp, #-16]!
    mov w0, #0
    addr x1, Linput
    mov x2, #16384
    bl _read
    ldp x29, x30, [sp], #16
    cmp x0, #0
    b.lt Lbad
    b.eq Leof
    addr x14, Linput
    add x15, x14, x0
Lhave:
    ldrb w0, [x14], #1
    ret
Leof:
    mov w0, #-1
    ret
Lbad:
    mov w0, #2
    b Lreturn
Lend:
    bl Ldrain
    mov w0, #0
Lreturn:
    ldp x19, x20, [sp, #16]
    ldp x21, x22, [sp, #32]
    ldp x23, x24, [sp, #48]
    ldp x25, x26, [sp, #64]
    ldp x27, x28, [sp, #80]
    ldp x29, x30, [sp], #96
    ret

Lrecord:
    stp x29, x30, [sp, #-16]!
    literal Lid
    mov x0, x25
    bl Lnumber
    literal Lname
    add x0, x27, #2
    ldrb w1, [x27]
    mov x2, x21
    bl Lcopy
    mov x21, x2
    ldrb w1, [x27, #1]
    addr x0, Lyes
    addr x2, Lno
    cmp w1, #0
    csel x0, x0, x2, ne
    bl Lappend
    ldp x29, x30, [sp], #16
    ret
Lcopy:
    cmp x1, #16
    b.lo Ltail
    ldr q0, [x0], #16
    str q0, [x2], #16
    sub x1, x1, #16
    b Lcopy
Ltail:
    cbz x1, Lcopied
    ldrb w3, [x0], #1
    strb w3, [x2], #1
    sub x1, x1, #1
    b Ltail
Lcopied:
    ret
Lappend:
    ldrb w1, [x0], #1
    cbz w1, Lcopied
    strb w1, [x21], #1
    b Lappend
Lprefix:
    ldrb w2, [x1], #1
    cbz w2, Lcopied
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
    b.hi Lcopied
    madd x1, x1, x4, x2
    cmp x1, #4096
    b.hi Lbad
    add x0, x0, #1
    b Ldigit
Lnumber:
    mov x1, #10
    add x2, x21, #16
    mov x3, x2
Ldiv:
    udiv x4, x0, x1
    msub x5, x4, x1, x0
    add w5, w5, #48
    strb w5, [x2, #-1]!
    mov x0, x4
    cbnz x0, Ldiv
Lreverse:
    ldrb w5, [x2], #1
    strb w5, [x21], #1
    cmp x2, x3
    b.lo Lreverse
    ret

.section __TEXT,__cstring,cstring_literals
Lenv: .asciz "TODO_BATCH"
Lget: .asciz "GET "
Lpost: .asciz "POST "
Lpatch: .asciz "PATCH "
Ldelete: .asciz "DELETE "
Ltodos: .asciz "/todos"
Lfixed: .asciz " HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: "
Lcrlf: .asciz "\r\n\r\n"
Lkey: .asciz "{\"title\":"
Ltrue: .asciz "{\"done\":true}"
Lfalse: .asciz "{\"done\":false}"
Lid: .asciz "{\"id\":"
Lname: .asciz ",\"title\":"
Lyes: .asciz ",\"done\":true}"
Lno: .asciz ",\"done\":false}"
Lnull: .asciz "null"
Lerror: .asciz "{\"error\":true}"
Lsuccess: .asciz "HTTP/1.1 200 OK"
Lcreated: .asciz "HTTP/1.1 201 Created"
Lnotfound: .asciz "HTTP/1.1 404 Not Found"
Lfull: .asciz "HTTP/1.1 409 Conflict"
Lfailure: .asciz "HTTP/1.1 400 Bad Request"
Lheaders: .asciz "\r\nContent-Type: application/json\r\nContent-Length: "
.zerofill __DATA,__bss,Lhead,8193,4
.zerofill __DATA,__bss,Lbody,1025,4
.zerofill __DATA,__bss,Lout,700000,4
.zerofill __DATA,__bss,Lrows,524288,4
.zerofill __DATA,__bss,Linput,16384,4
.zerofill __DATA,__bss,Lbuffered,16384,4
.zerofill __DATA,__bss,Lbatch,8,3
.zerofill __DATA,__bss,Lused,8,3
