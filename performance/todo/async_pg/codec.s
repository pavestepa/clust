// Darwin AArch64. Input <= 1024 bytes. Output <= 2 * input + 64 bytes.
// x19 context, w20 kind, w21 id, w22 done, x23 end, x24 input, x25 output.
.macro address
    adrp $0, $1@PAGE
    add $0, $0, $1@PAGEOFF
.endmacro
.macro literal
    address x9, $0
    bl Lcopy
.endmacro
.text
.p2align 2
.globl _arm64_codec
_arm64_codec:
    stp x29, x30, [sp, #-80]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    sub sp, sp, #3200
    mov x19, x0
    mov w20, w1
    mov w21, w2
    mov w22, w3
    mov x24, sp
    add x23, x24, w4, uxtw
    add x26, x24, #1024
    mov x25, x26
    mov x1, x24
    mov w2, w4
    bl _read_input
    cbz w20, Ldecode
    cmp w20, #1
    b.eq Lrow
    cmp w20, #2
    b.ne Lerror
    literal Lnull
    b Lsuccess
Lerror:
    literal Lmissing
    b Lsuccess

Lrow:
    literal Lid
    // Store decimal digits in reverse order above the output buffer.
    add x9, sp, #3200
    mov w10, #10
    mov w11, #0
Ldigit:
    udiv w12, w21, w10
    msub w13, w12, w10, w21
    add w13, w13, #48
    strb w13, [x9, #-1]!
    add w11, w11, #1
    mov w21, w12
    cbnz w21, Ldigit
Lnumber:
    ldrb w13, [x9], #1
    strb w13, [x25], #1
    subs w11, w11, #1
    b.ne Lnumber
    literal Ltitle
Lencode:
    cmp x24, x23
    b.hs Ldone
    ldrb w9, [x24], #1
    cmp w9, #34
    b.eq Lescape
    cmp w9, #92
    b.eq Lescape
    cmp w9, #10
    b.ne Lput
    mov w9, #110
Lescape:
    mov w10, #92
    strb w10, [x25], #1
Lput:
    strb w9, [x25], #1
    b Lencode
Ldone:
    cbz w22, Lfalse
    literal Lyes
    b Lsuccess
Lfalse:
    literal Lno
    b Lsuccess
Lcopy:
    ldrb w10, [x9], #1
    cbz w10, Lcopied
    strb w10, [x25], #1
    b Lcopy
Lcopied:
    ret

Ldecode:
    sub x10, x23, x24
    cmp x10, #13
    b.lo Lbad
    ldrb w9, [x24, #2]
    cmp w9, #100
    b.ne Lstring
    mov w20, #2
    address x9, LtrueBody
    cmp x10, #13
    b.eq Lmatch
    cmp x10, #14
    b.ne Lbad
    mov w20, #3
    address x9, LfalseBody
    b Lmatch
Lstring:
    mov w20, #1
    address x9, LtitleBody
Lmatch:
    ldrb w10, [x9], #1
    cbz w10, Lmatched
    ldrb w11, [x24], #1
    cmp w10, w11
    b.ne Lbad
    b Lmatch
Lmatched:
    cmp w20, #1
    b.ne Lreturn
    ldrb w9, [x23, #-1]
    cmp w9, #125
    b.ne Lbad
    sub x23, x23, #2
    ldrb w9, [x23]
    cmp w9, #34
    b.ne Lbad
Lunquote:
    cmp x24, x23
    b.hs Lsuccess
    ldrb w9, [x24], #1
    cmp w9, #32
    b.lo Lbad
    cmp w9, #34
    b.eq Lbad
    cmp w9, #92
    b.ne Lraw
    cmp x24, x23
    b.hs Lbad
    ldrb w9, [x24], #1
    cmp w9, #92
    b.eq Lraw
    cmp w9, #34
    b.eq Lraw
    cmp w9, #110
    b.ne Lbad
    mov w9, #10
Lraw:
    strb w9, [x25], #1
    b Lunquote
Lsuccess:
    mov x0, x19
    mov x1, x26
    sub x2, x25, x26
    bl _write_output
    mov w20, #1
    b Lreturn
Lbad:
    mov w20, #0
Lreturn:
    mov w0, w20
    mov sp, x29
    ldp x19, x20, [sp, #16]
    ldp x21, x22, [sp, #32]
    ldp x23, x24, [sp, #48]
    ldp x25, x26, [sp, #64]
    ldp x29, x30, [sp], #80
    ret

.section __TEXT,__cstring,cstring_literals
Lid: .asciz "{\"id\":"
Ltitle: .asciz ",\"title\":\""
Lyes: .asciz "\",\"done\":true}"
Lno: .asciz "\",\"done\":false}"
Lnull: .asciz "null"
Lmissing: .asciz "{\"error\":true}"
LtrueBody: .asciz "{\"done\":true}"
LfalseBody: .asciz "{\"done\":false}"
LtitleBody: .asciz "{\"title\":\""
