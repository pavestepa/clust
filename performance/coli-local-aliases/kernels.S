// AArch64. x0 = seed, x1 = remaining rounds, x2 = second lane or scratch.
#if defined(__APPLE__)
#define KERNEL _kernel
#else
#define KERNEL kernel
#endif

.macro step_once
#if defined(local)
    eor x0, x0, x0, lsl #13
    eor x0, x0, x0, lsr #7
    eor x0, x0, x0, lsl #17
#elif defined(alternate)
    eor x0, x0, x2, lsl #11
    eor x2, x2, x1
    eor x2, x2, x0, lsr #3
#elif defined(forward)
    eor x0, x1, x0, ror #11
    ror x2, x0, #11
    eor x0, x2, x0, lsr #19
#else
#error Missing kernel selection
#endif
.endm

.text
.globl KERNEL
.p2align 5
KERNEL:
#if defined(alternate)
    mov x2, #101
    eor x2, x2, x0
#endif
    cbz x1, Ldone
    tst x1, #7
    b.eq Lblocks
Ltail:
    step_once
    subs x1, x1, #1
    b.eq Ldone
    tst x1, #7
    b.ne Ltail
.p2align 5
Lblocks:
#if defined(alternate) || defined(forward)
    .rept 7
    step_once
    sub x1, x1, #1
    .endr
    step_once
    subs x1, x1, #1
#else
    .rept 8
    step_once
    .endr
    subs x1, x1, #8
#endif
    b.ne Lblocks
Ldone:
#if defined(alternate)
    eor x0, x0, x2
#endif
    ret
