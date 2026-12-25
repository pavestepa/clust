// Darwin AArch64. Each kernel receives x0 = bytes and x1 = length.
// Only the two dynamic workspaces call libc. None call a reference kernel.
.text
.p2align 4
.globl _kv
_kv:
    sub sp, sp, #4096
    mov x2, sp
    mov x3, #128
Lzero:
    stp xzr, xzr, [x2], #16
    stp xzr, xzr, [x2], #16
    subs x3, x3, #1
    b.ne Lzero
    mov x2, #0
    mov x3, #0
    and x1, x1, #-4
    cbz x1, Lkv_done
Lkv_next:
    ldr w4, [x0, x2]
    and w5, w4, #4095
    ldrb w6, [sp, x5]
    add x7, x2, #1
    madd x3, x6, x7, x3
    tbnz w4, #17, Lkv_read
    tst w4, #0x10000
    lsr w6, w4, #24
    csel w6, w6, wzr, eq
    strb w6, [sp, x5]
Lkv_read:
    add x2, x2, #4
    cmp x2, x1
    b.lo Lkv_next
Lkv_done:
    mov x0, x3
    add sp, sp, #4096
    ret

.p2align 4
.globl _mq
_mq:
    mov x2, #0
    mov x3, #0
Lframe:
    add x4, x2, #2
    cmp x4, x1
    b.hi Lmq_done
    ldrh w5, [x0, x2]
    lsr w6, w5, #8
    add x7, x4, x6
    cmp x7, x1
    b.hi Lmq_done
    and w5, w5, #3
    cmp w5, #1
    b.ne Lskip
    add x8, x2, #1
    add x9, x6, #1
    madd x3, x8, x9, x3
    add x8, x0, x4
Lpayload:
    cmp x6, #16
    b.lo Lpayload_tail
    ld1 {v0.16b}, [x8], #16
    uaddlv h1, v0.16b
    umov w9, v1.h[0]
    add x3, x3, x9
    sub x6, x6, #16
    b Lpayload
Lpayload_tail:
    cbz x6, Lskip
Lbyte:
    ldrb w9, [x8], #1
    add x3, x3, x9
    subs x6, x6, #1
    b.ne Lbyte
Lskip:
    mov x2, x7
    b Lframe
Lmq_done:
    mov x0, x3
    ret

// Each 0xff lane becomes one nibble. Count trailing zeros to recover
// the first candidate in memory order. Stop searching a line on a hit.
.p2align 4
.globl _logs
_logs:
    add x1, x0, x1
    mov x2, #0
    mov w5, #0x5252
    movk w5, #0x524f, lsl #16
    movi v0.16b, #69
    movi v1.16b, #10
Lscan:
    sub x3, x1, x0
    cmp x3, #20
    b.lo Lscan_tail
    ldr q2, [x0]
    cmeq v2.16b, v2.16b, v0.16b
    shrn v3.8b, v2.8h, #4
    fmov x6, d3
    cbnz x6, Lcandidate
    add x0, x0, #16
    b Lscan
Lcandidate:
    rbit x6, x6
    clz x6, x6
    add x0, x0, x6, lsr #2
    add x0, x0, #1
    b Lcompare
Lscan_tail:
    cmp x3, #5
    b.lo Llog_done
    ldrb w4, [x0], #1
    cmp w4, #69
    b.ne Lscan
Lcompare:
    ldr w4, [x0]
    cmp w4, w5
    b.ne Lscan
    add x2, x2, #1
    add x0, x0, #4
Lnewline:
    sub x3, x1, x0
    cmp x3, #16
    b.lo Lnewline_tail
    ldr q2, [x0]
    cmeq v2.16b, v2.16b, v1.16b
    shrn v3.8b, v2.8h, #4
    fmov x6, d3
    cbnz x6, Lfound
    add x0, x0, #16
    b Lnewline
Lfound:
    rbit x6, x6
    clz x6, x6
    add x0, x0, x6, lsr #2
    add x0, x0, #1
    b Lscan
Lnewline_tail:
    cbz x3, Llog_done
    ldrb w4, [x0], #1
    cmp w4, #10
    b.ne Lnewline
    b Lscan
Llog_done:
    mov x0, x2
    ret

.p2align 4
.globl _world
_world:
    lsr x1, x1, #1
    cbz x1, Lempty
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    add x21, x0, x1
    mov x0, x20
    bl _malloc
    cbz x0, Lfail
    mov x1, x19
    mov x2, x20
    bl _memcpy
    mov x7, #32
Ltick:
    mov x3, #0
    and x4, x20, #-16
    cbz x4, Ltick_tail
Lmove:
    ldr q0, [x0, x3]
    ldr q1, [x21, x3]
    add v0.16b, v0.16b, v1.16b
    str q0, [x0, x3]
    add x3, x3, #16
    cmp x3, x4
    b.lo Lmove
Ltick_tail:
    cmp x3, x20
    b.hs Ltick_end
    ldrb w5, [x0, x3]
    ldrb w6, [x21, x3]
    add w5, w5, w6
    strb w5, [x0, x3]
    add x3, x3, #1
    b Ltick_tail
Ltick_end:
    subs x7, x7, #1
    b.ne Ltick
    mov x22, #0
    mov x3, #0
Lsum:
    ldrb w4, [x0, x3]
    add x3, x3, #1
    madd x22, x3, x4, x22
    cmp x3, x20
    b.lo Lsum
    bl _free
    mov x0, x22
    ldp x21, x22, [sp, #32]
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #48
    ret
Lempty:
    mov x0, #0
    ret

// The common harness validates all node and edge indices before calling us.
.p2align 4
.globl _graph
_graph:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    mov x19, x0
    ldr w0, [x19]
    mov x1, #9
    bl _calloc
    cbz x0, Lfail
    ldp w6, w7, [x19]
    add x1, x19, #8
    add x2, x19, #12
    add x2, x2, x6, lsl #2
    add x3, x0, x6, lsl #3
    mov x4, #1
    mov x5, #0
    mov x20, #0
    mov w11, #1
    str x7, [x0]
    strb w11, [x3, x7]
Lpop:
    ldr x7, [x0, x5, lsl #3]
    add x5, x5, #1
    add x9, x7, #1
    madd x20, x9, x5, x20
    add x12, x1, x7, lsl #2
    ldp w8, w9, [x12]
Ledge:
    cmp w8, w9
    b.hs Lnext
    ldr w10, [x2, x8, lsl #2]
    add x8, x8, #1
    ldrb w12, [x3, x10]
    cbnz w12, Ledge
    strb w11, [x3, x10]
    str x10, [x0, x4, lsl #3]
    add x4, x4, #1
    b Ledge
Lnext:
    cmp x5, x4
    b.lo Lpop
    bl _free
    mov x0, x20
    ldp x19, x20, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
Lfail:
    bl _abort
