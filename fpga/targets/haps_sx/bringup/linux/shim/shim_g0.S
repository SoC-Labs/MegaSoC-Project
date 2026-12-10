/* megasoc_el3_shim - boots a Linux arm64 Image on the MegaSoC HAPS-SX prototype.
 *
 * Loaded by the monitor ROM at 0x8000_0000 ('m' blocks) and entered with 'g 80000000':
 * EL3, AArch64, MMU on with the ROM's identity map, CPU caches off (C = I = 0), SMPEN = 0,
 * SP in the on-chip SRAM, UART0 (CMSDK, 0x4000_5000) configured by the monitor at 115200.
 *
 * What the Linux arm64 boot protocol needs from EL3 firmware, and what this does:
 *   - MMU and D-cache off at the entry level; image and DTB clean to the point of coherency
 *     (the monitor wrote them with the caches off, nothing is dirty) -> SCTLR_EL3.{M,C,I} = 0,
 *     TLBI ALLE3, I-cache and D-cache (set/way) invalidated;
 *   - CPUECTLR.SMPEN = 1 before any cache is enabled (Cortex-A53 TRM);
 *   - CNTFRQ_EL0 programmed: the system counter runs at the SoC clock, 20 MHz on the FPGA;
 *   - GIC-400: every interrupt left in Group 0, distributor and CPU interface off. The NIC-400 presents every
 *     access to the GIC as Secure (megaSoC has no TrustZone partitioning, MBT-68), so Linux drives the Secure
 *     view of the GIC itself. shim.S, the first version, put every interrupt in Group 1 and is not used;
 *   - SCR_EL3: NS = 1, RW = 1 (EL2 is AArch64), HCE = 1; no traps in CPTR_EL3 / MDCR_EL3;
 *   - ERET to EL2h with DAIF masked, x0 = DTB physical address, x1 = x2 = x3 = 0.
 *
 * Fixed load map (the host tool 'linux' command uses the same values):
 *   0x8000_0000  this shim          0x8080_0000  DTB          0x8100_0000  Image (2 MB aligned, text_offset 0)
 *
 * Build: make (see Makefile); shim_g0.bin is SHIM.BIN on the SD card.
 * No stack is used; the only memory touched is UART0 and the GIC.
 */

        .equ    DTB_ADDR,     0x80800000
        .equ    KERNEL_ADDR,  0x81000000
        .equ    CNTFRQ_HZ,    20000000
        .equ    GICD_BASE,    0x01101000
        .equ    GICC_BASE,    0x01102000
        .equ    UART0_BASE,   0x40005000
        .equ    IMAGE_MAGIC,  0x644d5241           /* "ARM\x64" at Image offset 0x38, little-endian word */
        .equ    FDT_MAGIC_LE, 0xedfe0dd0           /* 0xd00dfeed big-endian read as a little-endian word */

        .section .text
        .globl  _start
_start:
        msr     daifset, #0xf

        adr     x0, s_banner
        bl      uart_puts

        /* ---- sanity: the two images must be where the host put them ---- */
        ldr     x1, =KERNEL_ADDR
        ldr     w2, [x1, #0x38]
        ldr     w3, =IMAGE_MAGIC
        cmp     w2, w3
        b.ne    bad_kernel
        ldr     x1, =DTB_ADDR
        ldr     w2, [x1]
        ldr     w3, =FDT_MAGIC_LE
        cmp     w2, w3
        b.ne    bad_dtb

        /* ---- 1. MMU and caches off at EL3 (identity map: PC stays valid) ---- */
        mrs     x0, sctlr_el3
        bic     x0, x0, #(1 << 0)                  /* M */
        bic     x0, x0, #(1 << 2)                  /* C */
        bic     x0, x0, #(1 << 12)                 /* I */
        msr     sctlr_el3, x0
        isb
        tlbi    alle3
        dsb     sy
        isb

        /* ---- 2. invalidate the caches (nothing is dirty: the caches were never on) ---- */
        ic      iallu
        dsb     sy
        isb
        bl      dcache_inval_all

        /* ---- 3. SMPEN ---- */
        mrs     x0, s3_1_c15_c2_1                  /* CPUECTLR_EL1 */
        orr     x0, x0, #(1 << 6)
        msr     s3_1_c15_c2_1, x0
        isb

        /* ---- 4. generic timer frequency ---- */
        ldr     x0, =CNTFRQ_HZ
        msr     cntfrq_el0, x0
        msr     cntvoff_el2, xzr

        /* ---- 5. GIC-400: everything Group 0, nothing enabled. On this build the GIC handles the OS's accesses as
         *         secure (nsprobe2/3, 2 Nov 2026), so the OS must own the secure view: Linux's GICv2 driver then works
         *         unchanged (IAR/EOIR/DIR, priorities, PMR all in the secure view; GICC_CTLR=201 keeps FIQEn clear so
         *         every interrupt arrives as an IRQ at EL1). ---- */
        ldr     x1, =GICD_BASE
        str     wzr, [x1]                          /* GICD_CTLR: off */
        ldr     w2, [x1, #4]                       /* GICD_TYPER */
        and     w2, w2, #0x1f                      /* ITLinesNumber */
        add     w2, w2, #1                         /* words of 32 interrupts */
        add     x4, x1, #0x80                      /* GICD_IGROUPR0 */
1:      str     wzr, [x4], #4                      /* every interrupt -> Group 0 (reset value, made explicit) */
        subs    w2, w2, #1
        b.ne    1b
        ldr     x1, =GICC_BASE
        str     wzr, [x1]                          /* GICC_CTLR: off until Linux enables it */
        dsb     sy

        /* ---- 6. EL3 configuration for a 64-bit non-secure EL2 ---- */
        mov     x0, #0x531                         /* NS | RES1[5:4] | HCE | RW */
        msr     scr_el3, x0
        msr     cptr_el3, xzr                      /* no FP/SIMD/trace traps */
        msr     mdcr_el3, xzr
        mov     x0, #0x73
        msr     actlr_el3, x0                      /* EL2 may write CPUACTLR/CPUECTLR/L2CTLR/L2ECTLR/L2ACTLR */
        ldr     x0, =0x30c50830                    /* SCTLR_EL2: RES1 bits only, MMU and caches off, little-endian */
        msr     sctlr_el2, x0
        mov     x0, #(1 << 31)                     /* HCR_EL2.RW: EL1 is AArch64 (Linux sets the rest) */
        msr     hcr_el2, x0
        isb

        adr     x0, s_jump
        bl      uart_puts

        /* ---- 7. ERET to the kernel ---- */
        mov     x0, #0x3c9                         /* EL2h, DAIF masked */
        msr     spsr_el3, x0
        ldr     x0, =KERNEL_ADDR
        msr     elr_el3, x0
        ldr     x0, =DTB_ADDR
        mov     x1, xzr
        mov     x2, xzr
        mov     x3, xzr
        dsb     sy
        isb
        eret

bad_kernel:
        adr     x0, s_bad_kernel
        bl      uart_puts
        b       halt
bad_dtb:
        adr     x0, s_bad_dtb
        bl      uart_puts
halt:   wfe
        b       halt

/* uart_puts: x0 = NUL-terminated string; polls TXBF (STATE bit 0). Clobbers x1-x3. */
uart_puts:
        ldr     x1, =UART0_BASE
1:      ldrb    w2, [x0], #1
        cbz     w2, 3f
2:      ldr     w3, [x1, #4]
        tbnz    w3, #0, 2b
        str     w2, [x1]
        b       1b
3:      ret

/* dcache_inval_all: invalidate every data/unified cache level by set/way (dc isw), no clean.
 * Standard CLIDR/CCSIDR walk. Clobbers x0-x11. */
dcache_inval_all:
        mrs     x0, clidr_el1
        and     w3, w0, #0x07000000
        lsr     w3, w3, #23                        /* LoC * 2 */
        cbz     w3, 5f
        mov     w10, #0                            /* level * 2 */
1:      add     w2, w10, w10, lsr #1               /* 3 * level */
        lsr     w1, w0, w2
        and     w1, w1, #7                         /* cache type at this level */
        cmp     w1, #2
        b.lt    4f                                 /* no data/unified cache here */
        msr     csselr_el1, x10
        isb
        mrs     x1, ccsidr_el1
        and     w2, w1, #7
        add     w2, w2, #4                         /* log2(line size) */
        ubfx    w4, w1, #3, #10                    /* ways - 1 */
        clz     w5, w4                             /* way shift */
        ubfx    w7, w1, #13, #15                   /* sets - 1 */
2:      mov     w9, w4
3:      lsl     w6, w9, w5
        orr     w11, w10, w6
        lsl     w6, w7, w2
        orr     w11, w11, w6
        dc      isw, x11
        subs    w9, w9, #1
        b.ge    3b
        subs    w7, w7, #1
        b.ge    2b
4:      add     w10, w10, #2
        cmp     w3, w10
        b.gt    1b
5:      dsb     sy
        isb
        ret

        .section .rodata
s_banner:     .asciz "\r\nmegasoc_el3_shim v1-g0 (GIC left in Group 0 for the secure-view OS): Image 81000000, DTB 80800000\r\n"
s_jump:       .asciz "shim: SMPEN, CNTFRQ 20 MHz, GIC-400 all Group 0 and off, SCR_EL3 NS/RW/HCE -> ERET EL2\r\n\r\n"
s_bad_kernel: .asciz "shim: no arm64 Image magic at 81000038 - load the kernel first\r\n"
s_bad_dtb:    .asciz "shim: no DTB magic at 80800000 - load the device tree first\r\n"
