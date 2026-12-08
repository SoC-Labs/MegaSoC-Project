// warm_reset_load_tests.c - HAPS-SX build 69, 8 December 2026: warm resets in the middle of bus traffic.
//
// Build 69 put the reset controller of MegaSoC-Tech on the board. Its tests so far reset an idle SoC. This program
// asks for the reset while the DRAM port or the SD controller is busy, many times, and checks after every restart
// that nothing is stuck and nothing was lost.
//
// One iteration = one reset. The program runs from the flash; after the reset the boot ROM starts it again (the host
// script answers the monitor and sends 'n 6 1'). The state of the run is kept in the on-chip SRAM at 0x0080_C000, which
// neither the boot ROM nor the library uses, with a copy in the DRAM.
//
//   mode 0  IDLE_SW   software reset, nothing else running                       (the control: known to work)
//   mode 1  DRAM_SW   software reset written in the middle of a DRAM read/write loop; the loop goes on after the write
//   mode 2  DRAM_WD   watchdog reset at a random time during the same loop       (asynchronous to the program)
//   mode 3  SDRD_WD   watchdog reset during back-to-back 32-block DMA reads from the card into the DRAM
//   mode 4  SDWR_WD   watchdog reset during back-to-back 32-block DMA writes to the scratch sectors of the card
//
// After every reset, before anything is written:
//   cause     RESET_STATUS holds exactly the cause that was asked for
//   state     the state block in the SRAM has a good checksum and equals its copy in the DRAM
//   retain    1 MB of pattern in the DRAM, written once at the first start, reads back unchanged
//   path      4 MB of the DRAM written with a new pattern and read back (the port works after the reset)
//   sd        the card initialises, 16 reference sectors give the checksum of the first start; after an SD mode also
//             8 blocks written to the scratch sectors and read back
// A start with the power-on cause while an iteration was armed means the host had to reset the board: counted as a hang.
//
// Where the reset landed is read back as well, before the checks overwrite it:
//   DRAM modes  the number of 64-byte lines of the traffic area that the loop had changed in the DRAM
//   SDRD_WD     every read marks the first word of its 32 buffer blocks; "landed n" = blocks the DMA had overwritten
//   SDWR_WD     every write puts its sequence number into its 32 blocks; "new n" = blocks on the card with the last number
// A count strictly between the ends means that the reset came while that transfer or loop was under way.
//
// Build: -DWRL_ITERS=<resets> -DWRL_MODES=<bit mask of modes>. Only the scratch sectors 0x1040..0x105F are written.
#include "uart_stdout.h"
#include "system.h"
#include "sys_memory_map.h"
#include "system_level_functions.h"
#include "cpu_asm_codes.h"
#include "megasoc_resetctrl.h"
#include "CMSDK.h"
#include "sdiodrv.h"
#include <stdio.h>
#include <stdint.h>
#include <string.h>

#ifndef WRL_ITERS
#define WRL_ITERS   50u
#endif
#ifndef WRL_MODES
#define WRL_MODES   0x1Fu
#endif
#define NMODES      5u
#define MAGIC       0x57524C3Au                 // version 2 of the state block
#define ST_ADDR     0x0080C000UL                // state block: on-chip SRAM, free of the boot ROM and the library
#define STM_ADDR    0x87FF0000UL                // its copy in the DRAM
#define R1_BASE     0x88000000UL                // retained pattern, written once
#define R1_WORDS    (0x100000u / 8u)
#define R2_BASE     0x8A000000UL                // traffic and path-check area
#define R2_WORDS    (0x400000u / 8u)
#define SD_REF_CNT  16u                         // sectors 0..15: partition table and the gap behind it, never written
#define SD_SCRATCH  0x1040u                     // unallocated gap before the FAT32 partition at sector 8192
#define SD_BLKS     32u
#define CNT_HZ      20000000u                   // generic counter: 20 MHz on the HAPS-SX

typedef struct {
    uint32_t magic, iter, mode, armed, expect, seed, phase, done, r2key;
    uint32_t n_done[NMODES], n_hang[NMODES], n_mid[NMODES];
    uint32_t err_cause, err_state, err_ret, err_path, err_sd, err_noreset;
    uint32_t sd_ref, sd_ok, sum;
} state_t;

static const char * const MODE_NAME[NMODES] = { "IDLE_SW", "DRAM_SW", "DRAM_WD", "SDRD_WD", "SDWR_WD" };
static SDIO    *SDIO_S   = (SDIO *)SYS_SDIO_BASE;
static SDIODRV *SDIO_DRV = NULL;
static uint8_t * const TX = (uint8_t *)0x80100000u;
static uint8_t * const RX = (uint8_t *)0x80200000u;
static state_t  S;                              // working copy; the kept copies are at ST_ADDR and STM_ADDR

static uint64_t cnt(void) { uint64_t v; __asm volatile("mrs %0, cntpct_el0" : "=r"(v)); return v; }
static void dsb(void) { __asm volatile("dsb sy" ::: "memory"); }
static void clean(uintptr_t a, uint32_t len) {          // write the cache lines out, keep them
    for (uintptr_t p = a & ~63UL; p < a + len; p += 64u) __asm volatile("dc cvac, %0" : : "r"(p) : "memory");
    dsb();
}
static void clean_inval(uintptr_t a, uint32_t len) {    // write out and drop: the next read comes from the memory
    for (uintptr_t p = a & ~63UL; p < a + len; p += 64u) __asm volatile("dc civac, %0" : : "r"(p) : "memory");
    dsb();
}
static uint32_t lcg(uint32_t *s) { *s = *s * 1664525u + 1013904223u; return *s >> 4; }
static uint64_t pat1(uint32_t i) { uint64_t x = 0x5EED0069C0DE0000ULL ^ ((uint64_t)i * 0x9E3779B97F4A7C15ULL); return x ^ (x >> 29); }
static uint64_t pat2(uint32_t i, uint32_t k) { uint64_t x = ((uint64_t)k << 40) ^ ((uint64_t)i * 0xD6E8FEB86659FD93ULL); return x ^ (x >> 31) ^ 0xA5A5A5A5u; }

static uint32_t st_sum(const state_t *s) {
    const uint32_t *w = (const uint32_t *)s; uint32_t x = 0x1234ABCDu;
    for (uint32_t i = 0; i < (sizeof(state_t) / 4u) - 1u; i++) x = (x << 1 | x >> 31) ^ w[i];
    return x;
}
static void st_save(void) {
    S.sum = st_sum(&S);
    memcpy((void *)ST_ADDR, &S, sizeof(S));  clean(ST_ADDR, sizeof(S));
    memcpy((void *)STM_ADDR, &S, sizeof(S)); clean(STM_ADDR, sizeof(S));
}

static uint32_t r1_check(int show) {
    volatile uint64_t *p = (volatile uint64_t *)R1_BASE; uint32_t bad = 0;
    for (uint32_t i = 0; i < R1_WORDS; i++) {
        uint64_t v = p[i];
        if (v != pat1(i)) { if (show && bad < 3u) printf("  retain: %08lx = %016lx, expected %016lx\n", (unsigned long)(R1_BASE + 8u * i), (unsigned long)v, (unsigned long)pat1(i)); bad++; }
    }
    return bad;
}
static uint32_t r2_check(uint32_t k) {
    volatile uint64_t *p = (volatile uint64_t *)R2_BASE; uint32_t bad = 0;
    for (uint32_t i = 0; i < R2_WORDS; i++) p[i] = pat2(i, k);
    clean_inval(R2_BASE, R2_WORDS * 8u);
    for (uint32_t i = 0; i < R2_WORDS; i++) {
        uint64_t v = p[i];
        if (v != pat2(i, k)) { if (bad < 3u) printf("  path: %08lx = %016lx, expected %016lx\n", (unsigned long)(R2_BASE + 8u * i), (unsigned long)v, (unsigned long)pat2(i, k)); bad++; }
    }
    return bad;
}
static uint32_t crc_buf(const uint8_t *b, uint32_t n) {
    uint32_t c = 0xFFFFFFFFu;
    for (uint32_t i = 0; i < n; i++) { c ^= b[i]; for (int k = 0; k < 8; k++) c = (c >> 1) ^ (0xEDB88320u & (0u - (c & 1u))); }
    return ~c;
}
// 0 = good. *crc = checksum of the 16 reference sectors
static int sd_ref(uint32_t *crc) {
    memset(RX, 0xEE, SD_REF_CNT * 512u); clean_inval((uintptr_t)RX, SD_REF_CNT * 512u);
    if (sdio_read(SDIO_DRV, 0u, SD_REF_CNT, (char *)RX) != 0) return 1;
    *crc = crc_buf(RX, SD_REF_CNT * 512u);
    return 0;
}
// 0 = good, 1 write error, 2 read error, 3 mismatch
static int sd_wr_rd(uint32_t count, uint32_t seed) {
    uint32_t len = count * 512u;
    for (uint32_t i = 0; i < len; i++) TX[i] = (uint8_t)(seed * 31u + i * 7u + (i >> 9));
    memset(RX, 0xEE, len); clean_inval((uintptr_t)RX, len);
    if (sdio_write(SDIO_DRV, SD_SCRATCH, count, (char *)TX) != 0) return 1;
    if (sdio_read(SDIO_DRV, SD_SCRATCH, count, (char *)RX) != 0) return 2;
    for (uint32_t i = 0; i < len; i++) if (RX[i] != TX[i]) return 3;
    return 0;
}

static void wdog_arm(uint32_t load) {           // reset on the second expiry: 2 * load clocks of 20 MHz from here
    CMSDK_WDOG->WDOGCONTROL = 0x0;
    CMSDK_WDOG->WDOGINTCLR  = 1;
    CMSDK_WDOG->WDOGLOAD    = load;
    CMSDK_WDOG->WDOGCONTROL = CMSDK_WDOG_CONTROL_INTEN_Msk | CMSDK_WDOG_CONTROL_RESEN_Msk;
}

// Runs one mode. Returns only if no reset came within 5 s.
static void run_mode(uint32_t mode, uint32_t phase) {
    volatile uint64_t *p = (volatile uint64_t *)R2_BASE;
    uint64_t t_end = cnt() + 5u * (uint64_t)CNT_HZ;
    if (mode == 0u) {
        MEGASOC_RESETCTRL->RESET_REQ = RESET_REQ_SWRESET_Msk;
        while (cnt() < t_end) { }
    } else if (mode == 1u) {
        uint32_t k = 6000u + phase % 50000u;                    // the write lands after k line accesses (the area has 65536 lines)
        for (uint32_t i = 0; cnt() < t_end; i++) {
            uint32_t j = (i * 8u) % R2_WORDS;                   // 64 bytes on: a new cache line every access
            p[j] = p[j] + i;
            if (i == k) MEGASOC_RESETCTRL->RESET_REQ = RESET_REQ_SWRESET_Msk;
        }
    } else if (mode == 2u) {
        wdog_arm(20000u + phase % 500000u);                     // reset 2 to 52 ms from here
        for (uint32_t i = 0; cnt() < t_end; i++) { uint32_t j = (i * 8u) % R2_WORDS; p[j] = p[j] + i; }
    } else if (mode == 3u) {
        wdog_arm(20000u + phase % 1000000u);                    // reset 2 to 102 ms from here
        for (uint32_t n = 1; cnt() < t_end; n++) {
            for (uint32_t b = 0; b < SD_BLKS; b++) *(volatile uint32_t *)(RX + b * 512u) = 0xEEEE0000u | (n & 0xFFFFu);
            clean_inval((uintptr_t)RX, SD_BLKS * 512u);
            (void)sdio_read(SDIO_DRV, SD_SCRATCH, SD_BLKS, (char *)RX);
        }
    } else {
        for (uint32_t i = 0; i < SD_BLKS * 512u; i++) TX[i] = (uint8_t)(phase + i * 13u);
        wdog_arm(20000u + phase % 1000000u);
        for (uint32_t n = 1; cnt() < t_end; n++) {
            for (uint32_t b = 0; b < SD_BLKS; b++) *(volatile uint32_t *)(TX + b * 512u) = 0x5EC00000u | (n & 0xFFFFFu);
            (void)sdio_write(SDIO_DRV, SD_SCRATCH, SD_BLKS, (char *)TX);
        }
    }
    CMSDK_WDOG->WDOGCONTROL = 0x0;
}

static void summary(void) {
    uint32_t hangs = 0, total = 0;
    printf("WRL SUMMARY: %u resets asked for\n", (unsigned)S.iter);
    for (uint32_t m = 0; m < NMODES; m++) {
        if (!((WRL_MODES >> m) & 1u)) continue;
        printf("WRL   mode %u %s: %u came back by themselves, %u needed a board reset; reset seen in mid-traffic %u\n", (unsigned)m, MODE_NAME[m], (unsigned)S.n_done[m], (unsigned)S.n_hang[m], (unsigned)S.n_mid[m]);
        hangs += S.n_hang[m]; total += S.n_done[m];
    }
    printf("WRL   errors: cause %u, state %u, retained words %u, path words %u, sd %u, no reset %u\n",
           (unsigned)S.err_cause, (unsigned)S.err_state, (unsigned)S.err_ret, (unsigned)S.err_path, (unsigned)S.err_sd, (unsigned)S.err_noreset);
    printf("Total warm resets under load = %u, hangs = %u, errors = %u\n", (unsigned)total, (unsigned)hangs,
           (unsigned)(S.err_cause + S.err_state + S.err_ret + S.err_path + S.err_sd + S.err_noreset));
}

int main(void) {
    uint32_t cause, e_ret, e_path, e_sd = 0, crc = 0, prev_mode;
    uint64_t t0, t1, t2, t3, t4, t5;
    const state_t *kept = (const state_t *)ST_ADDR;
    int after_reset, hang = 0, r;

    UartStdOutInit();
    cause = MEGASOC_RESETCTRL->RESET_STATUS & RESET_STATUS_ALL_Msk;
    after_reset = (kept->magic == MAGIC) && (kept->armed == 1u) && (kept->done == 0u);

    if (!after_reset) {
        // ---------------- first start ----------------
        volatile uint64_t *p = (volatile uint64_t *)R1_BASE;
        printf("MegaSoC warm reset under load (build 69): %u resets, modes %02x\n", (unsigned)WRL_ITERS, (unsigned)WRL_MODES);
        printf("entry RESET_STATUS = %02x\n", (unsigned)cause);
        memset(&S, 0, sizeof(S)); S.magic = MAGIC; S.seed = 0xC0FFEE69u ^ (uint32_t)cnt();
        for (uint32_t i = 0; i < R1_WORDS; i++) p[i] = pat1(i);
        clean_inval(R1_BASE, R1_WORDS * 8u);
        // the checker must see one wrong word
        e_ret = r1_check(0);
        p[12345] ^= 0x0000000100000000ULL; clean_inval(R1_BASE + 8u * 12345u, 8u);
        r = (int)r1_check(0);
        p[12345] ^= 0x0000000100000000ULL; clean_inval(R1_BASE + 8u * 12345u, 8u);
        printf("retained pattern written: %u bad words; with one bit flipped the check counts %d; restored: %u\n", (unsigned)e_ret, r, (unsigned)r1_check(0));
        if (e_ret != 0u || r != 1 || r1_check(0) != 0u) { printf("ERROR: the retention check does not work\n"); TEST_FAIL(); while (1) { } }
        t0 = cnt(); (void)r1_check(0); t1 = cnt();
        if (r2_check(0xFFFFu) != 0u) { printf("ERROR: the DRAM path check fails before any reset\n"); TEST_FAIL(); while (1) { } }
        t2 = cnt(); S.r2key = 0xFFFFu;
        printf("timing: retention check %u ms, path check %u ms\n", (unsigned)((t1 - t0) / (CNT_HZ / 1000u)), (unsigned)((t2 - t1) / (CNT_HZ / 1000u)));
        if (WRL_MODES & 0x18u) {
            t0 = cnt();
            SDIO_DRV = sdio_init(SDIO_S);
            t1 = cnt();
            if (SDIO_DRV == NULL || sd_ref(&crc) != 0) { printf("ERROR: SD card not usable before any reset\n"); TEST_FAIL(); while (1) { } }
            S.sd_ref = crc; S.sd_ok = 1u;
            r = sd_wr_rd(8u, 0x69u);
            printf("sd: reference checksum %08x, 8-block write and read back: %s\n", (unsigned)crc, r == 0 ? "good" : "BAD");
            if (r != 0) { TEST_FAIL(); while (1) { } }
            for (uint32_t i = 0; i < SD_BLKS * 512u; i++) TX[i] = (uint8_t)(i * 13u);
            t2 = cnt(); r = sdio_write(SDIO_DRV, SD_SCRATCH, SD_BLKS, (char *)TX);
            t3 = cnt(); r |= sdio_write(SDIO_DRV, SD_SCRATCH, SD_BLKS, (char *)TX);
            t4 = cnt(); clean_inval((uintptr_t)RX, SD_BLKS * 512u); r |= sdio_read(SDIO_DRV, SD_SCRATCH, SD_BLKS, (char *)RX);
            t5 = cnt();
            printf("timing: sd init %u ms; 32-block write %u ms and %u ms; 32-block read %u ms%s\n", (unsigned)((t1 - t0) / (CNT_HZ / 1000u)),
                   (unsigned)((t3 - t2) / (CNT_HZ / 1000u)), (unsigned)((t4 - t3) / (CNT_HZ / 1000u)), (unsigned)((t5 - t4) / (CNT_HZ / 1000u)), r ? " (ERROR)" : "");
        }
        MEGASOC_RESETCTRL->RESET_STATUS = RESET_STATUS_ALL_Msk;
        prev_mode = 99u;
    } else {
        // ---------------- a start after a reset of this run ----------------
        uint32_t e_state = 0, e_cause = 0;
        if (st_sum(kept) != kept->sum) e_state++;
        if (memcmp((const void *)ST_ADDR, (const void *)STM_ADDR, sizeof(state_t)) != 0) e_state++;
        memcpy(&S, kept, sizeof(S));
        prev_mode = S.mode;
        if (cause & RESET_STATUS_POR_Msk) { hang = 1; if (S.mode < NMODES) S.n_hang[S.mode]++; }
        else { if (cause != S.expect) e_cause++; if (S.mode < NMODES) S.n_done[S.mode]++; }
        MEGASOC_RESETCTRL->RESET_STATUS = RESET_STATUS_ALL_Msk;
        uint32_t ev = 0, ev2 = 0; const char *evn = "";
        t0 = cnt();
        // where did the reset land? Read it before the checks overwrite the evidence.
        if (prev_mode == 1u || prev_mode == 2u) {
            volatile uint64_t *q = (volatile uint64_t *)R2_BASE;
            for (uint32_t j = 0; j < R2_WORDS; j += 8u) if (q[j] != pat2(j, S.r2key)) ev++;
            evn = "lines changed"; ev2 = (prev_mode == 1u) ? 6000u + S.phase % 50000u : 0u;
            if (ev > 0u && ev < R2_WORDS / 8u) S.n_mid[prev_mode]++;
        } else if (prev_mode == 3u) {
            for (uint32_t b = 0; b < SD_BLKS; b++) if ((*(volatile uint32_t *)(RX + b * 512u) >> 16) != 0xEEEEu) ev++;
            evn = "blocks landed";
            if (ev > 0u && ev < SD_BLKS) S.n_mid[3]++;
        }
        e_ret  = r1_check(1);
        e_path = r2_check(S.iter); S.r2key = S.iter;
        t1 = cnt();
        if (WRL_MODES & 0x18u) {
            SDIO_DRV = sdio_init(SDIO_S);
            if (SDIO_DRV == NULL) e_sd++;
            else {
                if (sd_ref(&crc) != 0 || crc != S.sd_ref) e_sd++;
                if (prev_mode == 4u) {
                    uint32_t top = 0;
                    clean_inval((uintptr_t)RX, SD_BLKS * 512u);
                    if (sdio_read(SDIO_DRV, SD_SCRATCH, SD_BLKS, (char *)RX) != 0) e_sd++;
                    for (uint32_t b = 0; b < SD_BLKS; b++) { uint32_t w = *(volatile uint32_t *)(RX + b * 512u); if ((w >> 20) == 0x5ECu && (w & 0xFFFFFu) > top) top = w & 0xFFFFFu; }
                    for (uint32_t b = 0; b < SD_BLKS; b++) { uint32_t w = *(volatile uint32_t *)(RX + b * 512u); if ((w >> 20) == 0x5ECu && (w & 0xFFFFFu) == top) ev++; }
                    evn = "blocks of the last write"; ev2 = top;
                    if (ev > 0u && ev < SD_BLKS) S.n_mid[4]++;
                }
                if (prev_mode >= 3u && sd_wr_rd(8u, S.iter) != 0) e_sd++;
            }
        }
        t2 = cnt();
        S.err_state += e_state; S.err_cause += e_cause; S.err_ret += e_ret; S.err_path += e_path; S.err_sd += e_sd;
        printf("WRL %3u m%u %s ph %7u cause %02x%s: state %u retain %u path %u sd %u | %s %u (%u) | dram %u ms sd %u ms\n", (unsigned)S.iter, (unsigned)prev_mode,
               prev_mode < NMODES ? MODE_NAME[prev_mode] : "?", (unsigned)S.phase, (unsigned)cause, hang ? " BOARD RESET (hang)" : (e_cause ? " WRONG CAUSE" : ""),
               (unsigned)e_state, (unsigned)e_ret, (unsigned)e_path, (unsigned)e_sd, evn, (unsigned)ev, (unsigned)ev2,
               (unsigned)((t1 - t0) / (CNT_HZ / 1000u)), (unsigned)((t2 - t1) / (CNT_HZ / 1000u)));
    }

    for (;;) {
        uint32_t m;
        if (S.iter >= WRL_ITERS) {
            S.done = 1u; S.armed = 0u; st_save();
            summary();
            if ((S.err_cause + S.err_state + S.err_ret + S.err_path + S.err_sd + S.err_noreset) == 0u &&
                (S.n_hang[0] + S.n_hang[1] + S.n_hang[2] + S.n_hang[3] + S.n_hang[4]) == 0u) { TEST_PASS(); } else { TEST_FAIL(); }
            while (1) { }
        }
        // next mode: the enabled modes in turn; SD modes only with a working card
        m = (prev_mode >= NMODES) ? 0u : (prev_mode + 1u) % NMODES;
        for (uint32_t t = 0; t < NMODES; t++, m = (m + 1u) % NMODES) {
            if (!((WRL_MODES >> m) & 1u)) continue;
            if (m >= 3u && SDIO_DRV == NULL) continue;
            break;
        }
        S.mode = m; S.phase = lcg(&S.seed); S.expect = (m <= 1u) ? RESET_STATUS_SWRESET_Msk : RESET_STATUS_WDOG_Msk;
        S.iter++; S.armed = 1u;
        st_save();
        run_mode(m, S.phase);
        // still here: no reset came
        S.err_noreset++; prev_mode = m;
        printf("WRL %3u m%u %s ph %7u: NO RESET within 5 s, RESET_STATUS %02x\n", (unsigned)S.iter, (unsigned)m, MODE_NAME[m], (unsigned)S.phase,
               (unsigned)(MEGASOC_RESETCTRL->RESET_STATUS & RESET_STATUS_ALL_Msk));
    }
}
