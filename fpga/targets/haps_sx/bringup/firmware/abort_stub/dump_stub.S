// dump_stub.s, 27 Nov 2026. Diagnostic code appended to an existing flash image at 0x00413000.
// The image's "current EL, SPx, synchronous" vector is patched to branch here. Nothing else in the image moves.
// It saves the machine state of the interrupted code, runs the C diagnostics on a private stack, restores everything
// and continues in the image's own sync_abort_handler, so the test still ends with its normal abort line.
    .equ SAVE,   0x0080C000          // free SRAM above the heap (heap ends at 0x00808000)
    .equ PSTACK, 0x0080F800          // private stack, grows down
    .equ PSTACK_LO, 0x0080E000
    .equ MAGIC_LO, 0x4E45
    .section STUB, "ax"
    .global dump_entry
    .global run_site
    .global race_probe
    .global inval_line
    .global call_catch
    .global inval_all_i
    .balign 64
dump_entry:
    msr   tpidr_el3, x0
    msr   tpidr_el1, x1
    mov   x1, sp                       // on the private stack = an exception inside one of the diagnostics
    ldr   x0, =PSTACK_LO
    cmp   x1, x0
    b.lo  first
    ldr   x0, =PSTACK
    cmp   x1, x0
    b.ls  nested
first:
    ldr   x0, =SAVE
    stp   x2,  x3,  [x0, #0x10]
    stp   x4,  x5,  [x0, #0x20]
    stp   x6,  x7,  [x0, #0x30]
    stp   x8,  x9,  [x0, #0x40]
    stp   x10, x11, [x0, #0x50]
    stp   x12, x13, [x0, #0x60]
    stp   x14, x15, [x0, #0x70]
    stp   x16, x17, [x0, #0x80]
    stp   x18, x19, [x0, #0x90]
    stp   x20, x21, [x0, #0xA0]
    stp   x22, x23, [x0, #0xB0]
    stp   x24, x25, [x0, #0xC0]
    stp   x26, x27, [x0, #0xD0]
    stp   x28, x29, [x0, #0xE0]
    str   x30, [x0, #0xF0]
    mrs   x1, tpidr_el3
    str   x1, [x0, #0x00]
    mrs   x1, tpidr_el1
    str   x1, [x0, #0x08]
    mov   x1, sp
    str   x1, [x0, #0xF8]
    mrs   x1, cntpct_el0
    str   x1, [x0, #0x100]
    mrs   x1, elr_el3
    str   x1, [x0, #0x108]
    mrs   x1, esr_el3
    str   x1, [x0, #0x110]
    mrs   x1, far_el3
    str   x1, [x0, #0x118]
    mrs   x1, spsr_el3
    str   x1, [x0, #0x120]
    str   xzr, [x0, #0x128]
    str   xzr, [x0, #0x130]
    str   xzr, [x0, #0x140]
    ldr   x1, =PSTACK
    mov   sp, x1
    bl    dump_early
    bl    dump_report
restore_and_orig:
    ldr   x0, =SAVE
    ldr   x1, [x0, #0x108]
    msr   elr_el3, x1
    ldr   x1, [x0, #0x110]
    msr   esr_el3, x1
    ldr   x1, [x0, #0x118]
    msr   far_el3, x1
    ldr   x1, [x0, #0x120]
    msr   spsr_el3, x1
    ldr   x1, [x0, #0xF8]
    mov   sp, x1
    ldp   x2,  x3,  [x0, #0x10]
    ldp   x4,  x5,  [x0, #0x20]
    ldp   x6,  x7,  [x0, #0x30]
    ldp   x8,  x9,  [x0, #0x40]
    ldp   x10, x11, [x0, #0x50]
    ldp   x12, x13, [x0, #0x60]
    ldp   x14, x15, [x0, #0x70]
    ldp   x18, x19, [x0, #0x90]
    ldp   x20, x21, [x0, #0xA0]
    ldp   x22, x23, [x0, #0xB0]
    ldp   x24, x25, [x0, #0xC0]
    ldp   x26, x27, [x0, #0xD0]
    ldp   x28, x29, [x0, #0xE0]
    ldr   x30, [x0, #0xF0]
    ldr   x17, [x0, #0x88]
    ldr   x1,  [x0, #0x08]
    ldr   x16, =ORIG_HANDLER
    ldr   x0,  [x0, #0x00]
    br    x16                          // x16 is the only register not restored

nested:                                // an abort inside one of the diagnostics
    ldr   x0, =SAVE
    mrs   x1, elr_el3
    str   x1, [x0, #0x148]
    mrs   x1, esr_el3
    str   x1, [x0, #0x150]
    mrs   x1, far_el3
    str   x1, [x0, #0x158]
    ldr   x1, [x0, #0x140]
    add   x1, x1, #1
    str   x1, [x0, #0x140]
    ldr   x1, [x0, #0x130]             // resume pc of the diagnostic that was running
    ldr   x2, [x0, #0x138]             // its stack pointer
    cbz   x1, 1f
    mov   sp, x2
    br    x1
1:  b     restore_and_orig             // no diagnostic armed: give up, original handler

// uint64_t run_site(dev -> x19, x8 value, w9 value, w20 value, uint64_t out[2], entry address)
// Runs the image's own code from <entry> to the RET of sdio_send_op_cond on a frame of ours.
// out[0] = x8 afterwards, out[1] = 0; or on an abort out[0] = FAR, out[1] = ELR and the result is DEAD0000DEAD0000.
run_site:
    stp   x29, x30, [sp, #-0x70]!
    stp   x19, x20, [sp, #0x10]
    stp   x21, x22, [sp, #0x20]
    stp   x23, x24, [sp, #0x30]
    stp   x25, x26, [sp, #0x40]
    stp   x27, x28, [sp, #0x50]
    str   x4,  [sp, #0x60]
    ldr   x10, =SAVE
    adr   x11, 2f
    str   x11, [x10, #0x130]
    mov   x11, sp
    str   x11, [x10, #0x138]
    sub   sp, sp, #0x20                // the frame of sdio_send_op_cond
    adr   x11, 1f
    str   x11, [sp]                    // its saved x30
    stp   xzr, xzr, [sp, #0x10]        // its saved x20, x19
    mov   x19, x0
    mov   x8,  x1
    mov   x9,  x2
    mov   x20, x3
    mov   x21, x4
    br    x5
1:  str   x8,  [x21]
    str   xzr, [x21, #8]
    b     3f
2:  ldr   x21, [sp, #0x60]
    ldr   x10, =SAVE
    ldr   x11, [x10, #0x158]
    str   x11, [x21]
    ldr   x11, [x10, #0x148]
    str   x11, [x21, #8]
    ldr   x0,  =0xDEAD0000DEAD0000
3:  ldr   x10, =SAVE
    str   xzr, [x10, #0x130]
    ldp   x19, x20, [sp, #0x10]
    ldp   x21, x22, [sp, #0x20]
    ldp   x23, x24, [sp, #0x30]
    ldp   x25, x26, [sp, #0x40]
    ldp   x27, x28, [sp, #0x50]
    ldp   x29, x30, [sp], #0x70
    ret

// uint64_t call_catch(fn, arg0, arg1, uint64_t out[2]): calls fn(arg0, arg1) of the image. An abort inside it is caught:
// out[0] = FAR, out[1] = ELR and the result is DEAD0000DEAD0000. Otherwise out[0] = out[1] = 0.
call_catch:
    stp   x29, x30, [sp, #-0x70]!
    stp   x19, x20, [sp, #0x10]
    stp   x21, x22, [sp, #0x20]
    stp   x23, x24, [sp, #0x30]
    stp   x25, x26, [sp, #0x40]
    stp   x27, x28, [sp, #0x50]
    str   x3,  [sp, #0x60]
    ldr   x10, =SAVE
    adr   x11, 2f
    str   x11, [x10, #0x130]
    mov   x11, sp
    str   x11, [x10, #0x138]
    mov   x9,  x0
    mov   x0,  x1
    mov   x1,  x2
    blr   x9
    ldr   x3,  [sp, #0x60]
    stp   xzr, xzr, [x3]
    b     3f
2:  ldr   x3,  [sp, #0x60]
    ldr   x10, =SAVE
    ldr   x11, [x10, #0x158]
    str   x11, [x3]
    ldr   x11, [x10, #0x148]
    str   x11, [x3, #8]
    ldr   x0,  =0xDEAD0000DEAD0000
3:  ldr   x10, =SAVE
    str   xzr, [x10, #0x130]
    ldp   x19, x20, [sp, #0x10]
    ldp   x21, x22, [sp, #0x20]
    ldp   x23, x24, [sp, #0x30]
    ldp   x25, x26, [sp, #0x40]
    ldp   x27, x28, [sp, #0x50]
    ldp   x29, x30, [sp], #0x70
    ret

// void inval_all_i(void): drop the whole L1 instruction cache
inval_all_i:
    ic    iallu
    dsb   sy
    isb
    ret

// void inval_line(addr): drop one line from the L1 instruction cache and from the L1 data and L2 caches
inval_line:
    ic    ivau, x0
    dc    civac, x0
    dsb   sy
    isb
    ret
    .ltorg

// uint64_t race_probe(reg base, command value, uint64_t *t_after): command write, then the status read, as the first
// two instructions of a cache line. Result = that first status value.
    .balign 64
race_probe:
    str   w1, [x0]
    ldr   w3, [x0]
    mrs   x4, cntpct_el0
    str   x4, [x2]
    mov   x0, x3
    ret
    .balign 64
