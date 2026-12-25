// Standalone Darwin arm64 server for the canonical Todo HTTP/1.1 corpus.
// Only Darwin/libSystem entry points. No application, codec or scheduler library.
// One level-triggered read filter per connection. A blocked write suspends reads
// until its one-shot filter fires. There is no user-space thread per client.
//
// Connection (6144 bytes): fd, input size, output cursor, output remaining,
// consumed input, paused flag, padding, 5120 input bytes, header and body.
// Idle slots form a free list. The event loop is the only owner of the table.
// x19 connection, w20 kqueue, x21 next event, w22 remaining, w23 active,
// x24 next unused slot, w25 listener (-1 for pairs), x26 fd list, x27 free list.
.macro addr
    adrp $0, $1@PAGE
    add $0, $0, $1@PAGEOFF
.endmacro
.macro check
    tbnz w0, #31, Lfatal
.endmacro
.text
.p2align 2
.globl _main
_main:
    // The main loop exits via _exit. Reserve aligned syscall scratch.
    sub sp, sp, #64
    mov w0, #13                 // SIGPIPE
    mov x1, #1                  // SIG_IGN
    bl _signal
    bl _kqueue
    check
    mov w20, w0
    mov w23, #0
    addr x24, _todo_slots
    mov x27, #0
    mov w25, #-1
    addr x0, Lfds
    bl _getenv
    cbz x0, Llisten
    mov x26, x0
Lfd:
    mov w8, #0
    mov w9, #10
LfdDigit:
    ldrb w10, [x26], #1
    sub w11, w10, #48
    cmp w11, #9
    b.hi LfdEnd
    cmp w8, #0x100, lsl #12
    b.hs Lfatal
    madd w8, w8, w9, w11
    b LfdDigit
LfdEnd:
    cmp w8, #3
    b.lo Lfatal
    mov w0, w8
    bl Lattach
    ldrb w8, [x26, #-1]
    cmp w8, #44
    b.eq Lfd
    cbnz w8, Lfatal
    b Lpoll

// Optional standalone TCP mode. Bind only to loopback and report the chosen port.
Llisten:
    addr x0, Ltcp
    bl _getenv
    cbz x0, Lfatal
    ldrb w8, [x0]
    cmp w8, #49
    b.ne Lfatal
    mov w0, #2
    mov w1, #1
    mov w2, #0
    bl _socket
    check
    mov w25, w0
    addr x1, Llocal
    mov w2, #16
    bl _bind
    check
    mov w0, w25
    mov w1, #128
    bl _listen
    check
    mov w0, w25
    bl Lnonblock
    mov w0, w25
    mov w1, #-1
    mov w2, #1
    mov x3, #0
    bl Lfilter
    mov w8, #16
    str w8, [sp, #16]
    mov w0, w25
    mov x1, sp
    add x2, sp, #16
    bl _getsockname
    check
    ldrh w0, [sp, #2]
    rev16 w0, w0
    add x1, sp, #32
    bl Ldigits
    mov w8, #10
    strb w8, [x1], #1
    add x2, sp, #32
    sub x2, x1, x2
    add x1, sp, #32
    mov w0, #1
    bl _write
    check
    b Lpoll
Laccept:
    mov w0, w25
    mov x1, #0
    mov x2, #0
    bl _accept
    tbnz w0, #31, LioError
    mov w26, w0
    mov w8, #1
    str w8, [sp]
    mov w1, #6                  // IPPROTO_TCP
    mov w2, #1                  // TCP_NODELAY
    mov x3, sp
    mov w4, #4
    bl _setsockopt
    check
    mov w0, w26
    bl Lattach
    b Lnext

Lpoll:
    addr x21, _todo_events
    mov w0, w20
    mov x1, #0
    mov w2, #0
    mov x3, x21
    mov w4, #128
    mov x5, #0
    bl _kevent
    tbnz w0, #31, LpollError
    mov w22, w0
Lnext:
    cbz w22, Lpoll
    sub w22, w22, #1
    ldrh w8, [x21, #10]
    tbnz w8, #14, Lfatal        // EV_ERROR
    ldr x19, [x21, #24]
    add x21, x21, #32
    cbz x19, Laccept
    ldr w8, [x19, #16]
    cbnz w8, Lwrite
Lread:
    ldr w0, [x19]
    ldr w8, [x19, #4]
    add x1, x19, #32
    add x1, x1, x8
    mov w2, #5120
    sub w2, w2, w8
    cbz w2, Linvalid
    bl _read
    tbnz w0, #31, LioError
    cbz w0, Leof
    ldr w8, [x19, #4]
    add w8, w8, w0
    str w8, [x19, #4]
Lparse:
    bl Lrequest
    cbz w0, Lnext
    tbnz w0, #31, Linvalid
Lwrite:
    ldr w0, [x19]
    ldr x1, [x19, #8]
    ldr w2, [x19, #16]
    bl _write
    tbnz w0, #31, LwriteError
    cbz w0, Linvalid
    ldr x1, [x19, #8]
    add x1, x1, x0
    str x1, [x19, #8]
    ldr w2, [x19, #16]
    subs w2, w2, w0
    str w2, [x19, #16]
    b.ne Lwrite
    ldr w8, [x19, #24]
    cbz w8, Lconsume
    str wzr, [x19, #24]
    mov w1, #-1
    mov w2, #4                  // EV_ENABLE
    bl LclientFilter
Lconsume:
    ldr w8, [x19, #4]
    ldr w9, [x19, #20]
    subs w8, w8, w9
    str w8, [x19, #4]
    b.eq Lnext
    // A pipelined suffix can overlap its destination. Copy forward.
    add x10, x19, #32
    add x11, x10, x9
Lshift:
    ldrb w12, [x11], #1
    strb w12, [x10], #1
    subs w8, w8, #1
    b.ne Lshift
    b Lparse

LwriteError:
    bl ___error
    ldr w0, [x0]
    cmp w0, #4                  // EINTR
    b.eq Lwrite
    cmp w0, #35                 // EAGAIN
    b.ne Linvalid
    ldr w8, [x19, #24]
    cbnz w8, LarmWrite
    mov w8, #1
    str w8, [x19, #24]
    mov w1, #-1
    mov w2, #8                  // EV_DISABLE
    bl LclientFilter
LarmWrite:
    mov w1, #-2
    mov w2, #17                 // EV_ADD | EV_ONESHOT
    bl LclientFilter
    b Lnext
LpollError:
    bl ___error
    ldr w0, [x0]
    cmp w0, #4
    b.eq Lpoll
    b Lfatal
LioError:
    bl ___error
    ldr w0, [x0]
    cmp w0, #4
    b.eq Lnext
    cmp w0, #35
    b.eq Lnext
    cbz x19, Lfatal
Linvalid:
    tbnz w25, #31, Lfatal
    b Lclose
Leof:
    ldr w8, [x19, #4]
    cbnz w8, Linvalid
Lclose:
    ldr w0, [x19]
    bl _close
    check
    str x27, [x19]
    mov x27, x19
    subs w23, w23, #1
    b.ne Lnext
    tbz w25, #31, Lnext
    addr x8, _todo_live
    ldr w8, [x8]
    cbnz w8, Lfatal
    mov w0, #0
    bl __exit
Lfatal:
    mov w0, #1
    bl __exit

// Register an owned stream. The event table holds only stable slot addresses.
Lattach:
    stp x29, x30, [sp, #-16]!
    cbz x27, Lnew
    mov x19, x27
    ldr x27, [x27]
    b Lsetup
Lnew:
    cmp w23, #2048
    b.hs Lfatal
    mov x19, x24
    mov x8, #6144
    add x24, x24, x8
Lsetup:
    add w23, w23, #1
    stp xzr, xzr, [x19]
    stp xzr, xzr, [x19, #16]
    str w0, [x19]
    bl Lnonblock
    mov w1, #-1
    mov w2, #1
    bl LclientFilter
    ldp x29, x30, [sp], #16
    ret
Lnonblock:
    sub sp, sp, #32
    str x30, [sp, #16]
    // Darwin places the variadic ioctl argument on the stack.
    mov w8, #1
    str w8, [sp, #24]
    add x8, sp, #24
    str x8, [sp]
    mov w1, #0x667e
    movk w1, #0x8004, lsl #16
    bl _ioctl
    check
    ldr x30, [sp, #16]
    add sp, sp, #32
    ret
LclientFilter:
    ldr w0, [x19]
    mov x3, x19
Lfilter:
    stp x29, x30, [sp, #-48]!
    stp x0, xzr, [sp, #16]
    strh w1, [sp, #24]
    strh w2, [sp, #26]
    stp xzr, x3, [sp, #32]
    mov w0, w20
    add x1, sp, #16
    mov w2, #1
    mov x3, #0
    mov w4, #0
    mov x5, #0
    bl _kevent
    check
    ldp x29, x30, [sp], #48
    ret

// Parse the canonical request incrementally. An incomplete prefix, decimal
// field or payload leaves the entire frame intact for the next read.
// x20 method, x21 id, x22 row, x23 length, x24 limit, x25 status line,
// x26 response body start, x27 response body end, x28 request body start.
.macro expect
    addr x1, $0
    bl Lprefix
.endmacro
.macro append
    addr x0, $0
    bl Lcopy
.endmacro
Lrequest:
    stp x29, x30, [sp, #-96]!
    stp x20, x21, [sp, #16]
    stp x22, x23, [sp, #32]
    stp x24, x25, [sp, #48]
    stp x26, x27, [sp, #64]
    str x28, [sp, #80]
    add x0, x19, #32
    ldr w24, [x19, #4]
    add x24, x24, x0
    ldrb w8, [x0]
    cmp w8, #71
    b.eq Lget
    cmp w8, #68
    b.eq Ldelete
    cmp w8, #80
    b.ne Lbad
    add x8, x0, #1
    cmp x8, x24
    b.hs Lincomplete
    ldrb w8, [x8]
    cmp w8, #79
    b.eq Lpost
    mov w20, #3
    expect LpatchText
    b Lpath
Lget:
    mov w20, #1
    expect LgetText
    b Lpath
Ldelete:
    mov w20, #4
    expect LdeleteText
    b Lpath
Lpost:
    mov w20, #2
    expect LpostText
Lpath:
    bl Ldecimal
    cbz w1, Lbad
    mov w21, w1
    expect Lheader
    bl Ldecimal
    cmp w1, #1024
    b.hi Lbad
    mov w23, w1
    expect LendHead
    mov x28, x0
    add x8, x0, x23
    cmp x8, x24
    b.hi Lincomplete
    mov x24, x8
    sub x8, x8, x19
    sub x8, x8, #32
    str w8, [x19, #20]
    addr x22, _todo_rows
    mov x8, #520
    madd x22, x21, x8, x22
    addr x25, Lok
    add x26, x19, #4096
    add x26, x26, #1280
    mov x1, x26
    ldr w9, [x22]
    cmp w20, #2
    b.eq Lcreate
    cbz w9, Lmissing
    cmp w20, #3
    b.eq Lpatch
    cbnz w23, Lbad
    cmp w20, #1
    b.eq Lrow
    str wzr, [x22]
    addr x8, _todo_live
    ldr w9, [x8]
    sub w9, w9, #1
    str w9, [x8]
    append Lnull
    b Lreply
Lmissing:
    addr x25, LnotFound
    append LerrorBody
    b Lreply
Lcreate:
    cbnz w9, Lbad
    addr x25, Lcreated
    b Ltitle
Lpatch:
    cmp w23, #13
    b.lo Lbad
    ldrb w8, [x28, #2]
    cmp w8, #100
    b.ne Ltitle
    cmp w23, #13
    b.ne LsetFalse
    expect LtrueBody
    mov w8, #1
    b Lflag
LsetFalse:
    cmp w23, #14
    b.ne Lbad
    expect LfalseBody
    mov w8, #0
Lflag:
    str w8, [x22, #4]
    mov x1, x26
    b Lrow
Ltitle:
    // Keep validated canonical escapes. Count decoded bytes separately.
    cmp w23, #13
    b.lo Lbad
    cmp w23, #524
    b.hi Lbad
    expect LtitleBody
    ldrh w8, [x24, #-2]
    mov w9, #0x7d22
    cmp w8, w9
    b.ne Lbad
    sub x24, x24, #2
    mov x8, x0
    mov w10, #0
Lvalidate:
    cmp x8, x24
    b.hs Lvalidated
    add w10, w10, #1
    cmp w10, #256
    b.hi Lbad
    ldrb w9, [x8], #1
    cmp w9, #32
    b.lo Lbad
    cmp w9, #34
    b.eq Lbad
    cmp w9, #92
    b.ne Lvalidate
    cmp x8, x24
    b.hs Lbad
    ldrb w9, [x8], #1
    cmp w9, #34
    b.eq Lvalidate
    cmp w9, #92
    b.eq Lvalidate
    cmp w9, #110
    b.eq Lvalidate
    b Lbad
Lvalidated:
    sub x2, x24, x0
    str w2, [x22]
    add x1, x22, #8
    bl Lbytes
    cmp w20, #2
    b.ne Lupdated
    str wzr, [x22, #4]
    addr x8, _todo_live
    ldr w9, [x8]
    add w9, w9, #1
    str w9, [x8]
Lupdated:
    mov x1, x26
Lrow:
    append Lid
    mov w0, w21
    bl Ldigits
    append LtitleField
    add x0, x22, #8
    ldr w2, [x22]
    bl Lbytes
    ldr w8, [x22, #4]
    cbz w8, Lfalse
    append Lyes
    b Lreply
Lfalse:
    append Lno
Lreply:
    // Format the header backwards from the body without moving the body.
    mov x27, x1
    sub w0, w27, w26
    sub x1, x26, #4
    mov w8, #0x0a0d
    movk w8, #0x0a0d, lsl #16
    str w8, [x1]
    mov w9, #10
Llength:
    udiv w8, w0, w9
    msub w10, w8, w9, w0
    add w10, w10, #48
    strb w10, [x1, #-1]!
    mov w0, w8
    cbnz w0, Llength
    // Each header is length-prefixed. The length excludes the prefix byte.
    ldrb w2, [x25], #1
    sub x1, x1, x2
    str x1, [x19, #8]
    sub x8, x27, x1
    str w8, [x19, #16]
    mov x0, x25
    bl Lbytes
    mov w0, #1
    b Lreturn
Lincomplete:
    mov w0, #0
    b Lreturn
Lbad:
    mov w0, #-1
Lreturn:
    ldp x20, x21, [sp, #16]
    ldp x22, x23, [sp, #32]
    ldp x24, x25, [sp, #48]
    ldp x26, x27, [sp, #64]
    ldr x28, [sp, #80]
    ldp x29, x30, [sp], #96
    ret

Lprefix:
    ldrb w8, [x1], #1
    cbz w8, Lmatched
    cmp x0, x24
    b.hs Lincomplete
    ldrb w9, [x0], #1
    cmp w8, w9
    b.ne Lbad
    b Lprefix
Lmatched:
    ret

// Decimal fields are bounded to 65535 before indexing or pointer arithmetic.
Ldecimal:
    mov x9, x0
    mov w1, #0
    mov w10, #10
Lmore:
    cmp x0, x24
    b.hs Lincomplete
    ldrb w8, [x0]
    sub w8, w8, #48
    cmp w8, #9
    b.hi Lstop
    madd w1, w1, w10, w8
    lsr w8, w1, #16
    cbnz w8, Lbad
    add x0, x0, #1
    b Lmore
Lstop:
    cmp x0, x9
    b.eq Lbad
    ret

Ldigits:
    sub sp, sp, #16
    add x8, sp, #16
    mov w9, #10
Ldivide:
    udiv w10, w0, w9
    msub w11, w10, w9, w0
    add w11, w11, #48
    strb w11, [x8, #-1]!
    mov w0, w10
    cbnz w0, Ldivide
    add x10, sp, #16
Lprint:
    ldrb w11, [x8], #1
    strb w11, [x1], #1
    cmp x8, x10
    b.lo Lprint
    add sp, sp, #16
    ret
Lcopy:
    ldrb w8, [x0], #1
    cbz w8, Lcopied
    strb w8, [x1], #1
    b Lcopy
Lbytes:
    cmp x2, #16
    b.lo Ltail
    ldr q0, [x0], #16
    str q0, [x1], #16
    sub x2, x2, #16
    b Lbytes
Ltail:
    cbz x2, Lcopied
    ldrb w8, [x0], #1
    strb w8, [x1], #1
    sub x2, x2, #1
    b Ltail
Lcopied:
    ret

.section __TEXT,__cstring,cstring_literals
Lfds: .asciz "TODO_PAIR_FDS"
Ltcp: .asciz "TODO_ARM64_TCP"
LgetText: .asciz "GET /todos/"
LpostText: .asciz "POST /todos/"
LpatchText: .asciz "PATCH /todos/"
LdeleteText: .asciz "DELETE /todos/"
Lheader: .asciz " HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: "
LendHead: .asciz "\r\n\r\n"
LtitleBody: .asciz "{\"title\":\""
LtrueBody: .asciz "{\"done\":true}"
LfalseBody: .asciz "{\"done\":false}"
Lid: .asciz "{\"id\":"
LtitleField: .asciz ",\"title\":\""
Lyes: .asciz "\",\"done\":true}"
Lno: .asciz "\",\"done\":false}"
Lnull: .asciz "null"
LerrorBody: .asciz "{\"error\":true}"

.const
Llocal: .byte 16, 2, 0, 0, 127, 0, 0, 1
        .quad 0
Lok: .byte LokEnd-Lok-1
    .ascii "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: "
LokEnd:
Lcreated: .byte LcreatedEnd-Lcreated-1
    .ascii "HTTP/1.1 201 Created\r\nContent-Type: application/json\r\nContent-Length: "
LcreatedEnd:
LnotFound: .byte LnotFoundEnd-LnotFound-1
    .ascii "HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: "
LnotFoundEnd:

.zerofill __DATA,__bss,_todo_slots,12582912,6
.zerofill __DATA,__bss,_todo_rows,34078720,6
.zerofill __DATA,__bss,_todo_events,4096,4
.zerofill __DATA,__bss,_todo_live,4,2
