/* ld2 - stage-2 fast loader for the MegaSoC HAPS-SX monitor ROM.
 *
 * The monitor ROM moves ~10 KB/s at 115200 (1000-byte blocks with a round trip each), 10 minutes for a 6 MB kernel.
 * This 1 KB program is loaded by the monitor at LD2_ADDR and started with 'g 80020000'; it then re-programs UART0
 * to a divisor the host chooses (20 = 1 Mbaud at the 20 MHz PCLK) and receives any number of images with a tiny
 * framed protocol, 80-100 KB/s, before restoring 115200 and jumping to the EL3 shim.
 *
 * Wire protocol (all little-endian; host side: haps_qspi.py 'linux2'):
 *   loader -> host  "ld2 ready\r\n"                      at 115200
 *   host -> loader  u32 bauddiv                           at 115200
 *   loader -> host  "ok\r\n", drains, switches UART0 to bauddiv; the host switches too
 *   repeated:  host -> loader  u32 magic "LD2!", u32 addr, u32 length, u32 flags
 *              flags = 0: 'length' raw bytes follow; loader stores them at addr and replies u32 sum (byte sum) and
 *                         u32 state (bit 3 = RX overrun seen during the block)
 *              flags = 1: 'go': loader restores 115200 (divisor 174), waits 200 ms (host switches too), branches to addr (no reply)
 * Runs at EL3 with the monitor's MMU state; turns on SMPEN and the instruction cache (the RX loop must handle a byte
 * every 10 us at 1 Mbaud; uncached fetches from DDR4 would not keep up). No stack.
 */
        .equ    UART0_BASE,   0x40005000
        .equ    LD2_MAGIC,    0x2132444c             /* "LD2!" */
        .equ    DIV_115200,   174

        .section .text
        .globl  _start
_start:
        msr     daifset, #0xf
        mrs     x0, s3_1_c15_c2_1                  /* CPUECTLR.SMPEN */
        orr     x0, x0, #(1 << 6)
        msr     s3_1_c15_c2_1, x0
        isb
        ic      iallu
        dsb     sy
        isb
        mrs     x0, sctlr_el3
        orr     x0, x0, #(1 << 12)                 /* I-cache on */
        msr     sctlr_el3, x0
        isb
        ldr     x7, =UART0_BASE
        adr     x0, s_ready
        bl      puts
        bl      rx32                               /* divisor */
        mov     w9, w0
        adr     x0, s_ok
        bl      puts
        bl      drain
        str     w9, [x7, #0x10]                    /* BAUDDIV */
        mov     w0, #(1 << 3)
        str     w0, [x7, #0x04]                    /* clear RX overrun */

frame:
        bl      rx32
        ldr     w1, =LD2_MAGIC
        cmp     w0, w1
        b.ne    frame                              /* resync on the next word */
        bl      rx32
        mov     w2, w0                             /* addr (32-bit) */
        bl      rx32
        mov     w3, w0                             /* length */
        bl      rx32
        cbnz    w0, go
        mov     w0, #(1 << 3)
        str     w0, [x7, #0x04]                    /* clear RX overrun before the block */
        mov     w5, #0
        cbz     w3, reply
1:      ldr     w6, [x7, #0x04]
        tbz     w6, #1, 1b                         /* RXBF */
        ldr     w6, [x7]
        strb    w6, [x2], #1
        add     w5, w5, w6
        subs    w3, w3, #1
        b.ne    1b
reply:  dsb     sy
        mov     w0, w5
        bl      tx32                               /* sum */
        ldr     w0, [x7, #0x04]
        bl      tx32                               /* STATE (bit 3 = overrun) */
        b       frame

go:     bl      drain
        mov     w0, #DIV_115200
        str     w0, [x7, #0x10]
        bl      drain
        mrs     x10, cntpct_el0                    /* + 200 ms: the host switches back to 115200 meanwhile */
        ldr     w11, =4000000
        add     x10, x10, x11
1:      mrs     x11, cntpct_el0
        cmp     x11, x10
        b.lo    1b
        mrs     x0, sctlr_el3
        bic     x0, x0, #(1 << 12)                 /* I-cache off again: hand over the state the monitor had */
        msr     sctlr_el3, x0
        isb
        ic      iallu
        dsb     sy
        isb
        br      x2

/* rx32: 4 bytes LE -> w0. Clobbers x10, x11. */
rx32:   mov     w0, #0
        mov     w11, #0
1:      ldr     w10, [x7, #0x04]
        tbz     w10, #1, 1b
        ldr     w10, [x7]
        lsl     w10, w10, w11
        orr     w0, w0, w10
        add     w11, w11, #8
        cmp     w11, #32
        b.ne    1b
        ret

/* tx32: w0 -> 4 bytes LE. Clobbers x10, x11. */
tx32:   mov     w11, #0
1:      ldr     w10, [x7, #0x04]
        tbnz    w10, #0, 1b
        lsr     w10, w0, w11
        and     w10, w10, #0xff
        str     w10, [x7]
        add     w11, w11, #8
        cmp     w11, #32
        b.ne    1b
        ret

/* puts: x0 string. Clobbers x10, x11. */
puts:
1:      ldrb    w10, [x0], #1
        cbz     w10, 3f
2:      ldr     w11, [x7, #0x04]
        tbnz    w11, #0, 2b
        str     w10, [x7]
        b       1b
3:      ret

/* drain: wait for TXBF clear, then ~5 ms (100000 counter ticks) so the last byte leaves the shift register. */
drain:
1:      ldr     w10, [x7, #0x04]
        tbnz    w10, #0, 1b
        mrs     x10, cntpct_el0
        ldr     w11, =100000
        add     x10, x10, x11
2:      mrs     x11, cntpct_el0
        cmp     x11, x10
        b.lo    2b
        ret

        .section .rodata
s_ready:  .asciz "ld2 ready\r\n"
s_ok:     .asciz "ok\r\n"
