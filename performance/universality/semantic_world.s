// Darwin ARM64 reference for the same 32-step closed form as S6.
// x0 = position copy, x1 = velocity bytes, x2 = number of entities.
.text
.p2align 4
.globl _clust_advance
_clust_advance:
    mov x10, x1
    mov x1, x2
    mov x2, x10
    mov x3, #0
    mov x4, #0
    and x5, x1, #-16
    cbz x5, Ltail
    adr x6, Lweights
    ldr q0, [x6]
    movi v1.16b, #1
    movi v2.16b, #16
Lblock:
    add x6, x3, #256
    cmp x6, x5
    csel x6, x6, x5, lo
    add x7, x3, #1
    mov v3.16b, v0.16b
    movi v4.4s, #0
    movi v5.4s, #0
Lstep:
    ldr q6, [x2, x3]
    ldr q7, [x0, x3]
    add x3, x3, #16
    shl v6.16b, v6.16b, #5
    add v6.16b, v6.16b, v7.16b
    udot v4.4s, v6.16b, v1.16b
    udot v5.4s, v6.16b, v3.16b
    add v3.16b, v3.16b, v2.16b
    cmp x3, x6
    b.lo Lstep
    addv s4, v4.4s
    addv s5, v5.4s
    fmov w8, s4
    fmov w9, s5
    madd x4, x7, x8, x4
    add x4, x4, x9
    cmp x3, x5
    b.lo Lblock
Ltail:
    cmp x3, x1
    b.hs Ldone
    ldrb w6, [x0, x3]
    ldrb w7, [x2, x3]
    add x3, x3, #1
    add w6, w6, w7, lsl #5
    and x6, x6, #255
    madd x4, x6, x3, x4
    b Ltail
Ldone:
    mov x0, x4
    ret
.p2align 4
Lweights:
    .byte 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
