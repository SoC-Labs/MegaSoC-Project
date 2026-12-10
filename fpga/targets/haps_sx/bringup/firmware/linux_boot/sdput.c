/*
 * sdput: write files into the FAT32 partition of the SD card through the SoC's own SD controller.
 * MegaSoC HAPS-SX build 69, 8 December 2026.  The bench PC has no card reader; this is how a new kernel and device
 * tree get onto the boot card.
 *
 * The host loads the payload into the DDR4 over the UART first and leaves a descriptor at 0x8400_0000 (sdput_run.py):
 * which files to create, where their bytes are, their CRC-32, and the CRC-32 of the files that are on the card already.
 * sdput then runs from the flash.  It never opens an existing file for writing.  Order, and it stops at the first
 * step that fails:
 *   0  descriptor and payload CRCs in the DDR4
 *   1  card initialisation; 16 scratch sectors written and read back one block at a time (the path FatFs will use)
 *   2  mount; every file named as "old" in the descriptor read back, size and CRC as expected (the card reads right)
 *   3  trial: a 64 KB file WRTEST.BIN written, closed, read back; then the old files checked again
 *   4  the new files written with 512-byte f_write calls, closed, read back, CRC compared
 *   5  the old files checked once more; directory listing; unmount
 * With bit 0 of the descriptor's flag word set, sdput stops after step 2: a dry run that writes only scratch sectors.
 * Every data transfer is one 512-byte block (CMD17 / CMD24 through the FIFO): the driver's single-block path, which
 * sdio_tests exercises in every board regression.  No multi-block command and no DMA.
 *
 * The host must send a byte every few seconds while this runs: the board's reset policy restarts the SoC after 215 s
 * of silence from the host, and a restart in the middle of a write is the one thing this tool must not meet.
 */
#include <sdiodrv.h>
#include "uart_stdout.h"
#include "system.h"
#include "cpu_asm_codes.h"
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include "ff.h"
#include "diskio.h"

#define DESC_ADDR   0x84000000UL
#define DESC_MAGIC  0x54555053u                 /* "SPUT" */
#define SCRATCH     0x1040u                     /* unallocated gap before the partition at sector 8192 */
#define CNT_HZ      20000000u

typedef struct { char name[16]; uint32_t addr, len, crc, pad; } newf_t;
typedef struct { char name[16]; uint32_t len, crc, pad0, pad1; } oldf_t;
typedef struct { uint32_t magic, nnew, nold, rsv; newf_t n[4]; oldf_t o[4]; uint32_t desc_crc; } desc_t;

static FATFS g_fs;
static FIL   g_fil;
static uint8_t g_sec[512];
static uint8_t g_sec2[512];
static uint32_t g_crc_tab[256];

static uint64_t cnt(void) { uint64_t v; __asm volatile("mrs %0, cntpct_el0" : "=r"(v)); return v; }
static uint32_t ms_since(uint64_t t0) { return (uint32_t)((cnt() - t0) / (CNT_HZ / 1000u)); }
static void crc_init(void) {
    for (uint32_t i = 0; i < 256; i++) { uint32_t c = i; for (int k = 0; k < 8; k++) c = (c >> 1) ^ (0xEDB88320u & (0u - (c & 1u))); g_crc_tab[i] = c; }
}
static uint32_t crc_upd(uint32_t c, const uint8_t *b, uint32_t n) { for (uint32_t i = 0; i < n; i++) c = g_crc_tab[(c ^ b[i]) & 0xFFu] ^ (c >> 8); return c; }
static uint32_t crc_mem(uintptr_t a, uint32_t n) { return ~crc_upd(0xFFFFFFFFu, (const uint8_t *)a, n); }

static void stop(const char *step, const char *what, int code) {
    printf("SDPUT STOP at step %s: %s (code %d). Nothing more is written.\n", step, what, code);
    TEST_FAIL();
    while (1) { }
}

/* size and CRC-32 of a file on the card, read with 512-byte f_read calls. 0 = read without error */
static int file_crc(const char *name, uint32_t *len, uint32_t *crc) {
    FRESULT fr = f_open(&g_fil, name, FA_READ);
    UINT br; uint32_t c = 0xFFFFFFFFu, done = 0;
    if (fr != FR_OK) return 100 + (int)fr;
    *len = (uint32_t)f_size(&g_fil);
    while (done < *len) {
        fr = f_read(&g_fil, g_sec, 512u, &br);
        if (fr != FR_OK || br == 0) { f_close(&g_fil); return 200 + (int)fr; }
        c = crc_upd(c, g_sec, br); done += br;
    }
    f_close(&g_fil);
    *crc = ~c;
    return 0;
}
static void check_old(const desc_t *d, const char *step) {
    for (uint32_t i = 0; i < d->nold; i++) {
        uint32_t len = 0, crc = 0; uint64_t t0 = cnt();
        int r = file_crc(d->o[i].name, &len, &crc);
        printf("SDPUT   %-12s %8u bytes, crc %08x, %u ms: %s\n", d->o[i].name, (unsigned)len, (unsigned)crc, (unsigned)ms_since(t0),
               (r == 0 && len == d->o[i].len && crc == d->o[i].crc) ? "as expected" : "NOT AS EXPECTED");
        if (r != 0 || len != d->o[i].len || crc != d->o[i].crc) stop(step, d->o[i].name, r);
    }
}
static void put_file(const char *name, uintptr_t src, uint32_t len, uint32_t crc, const char *step) {
    FRESULT fr; UINT bw, br; uint32_t done = 0, c = 0xFFFFFFFFu, mark = 1u << 20; uint64_t t0 = cnt();
    fr = f_open(&g_fil, name, FA_CREATE_ALWAYS | FA_WRITE);
    if (fr != FR_OK) stop(step, "f_open for writing", (int)fr);
    while (done < len) {
        UINT want = (len - done >= 512u) ? 512u : (len - done);
        fr = f_write(&g_fil, (const void *)(src + done), want, &bw);
        if (fr != FR_OK || bw != want) { f_close(&g_fil); stop(step, "f_write", (int)fr); }
        done += bw;
        if (done >= mark) { printf("SDPUT   %s: %u KB written\n", name, (unsigned)(done >> 10)); mark += 1u << 20; }
    }
    fr = f_close(&g_fil);
    if (fr != FR_OK) stop(step, "f_close after writing", (int)fr);
    printf("SDPUT   %s: %u bytes written and closed in %u ms\n", name, (unsigned)len, (unsigned)ms_since(t0));
    t0 = cnt(); done = 0;
    fr = f_open(&g_fil, name, FA_READ);
    if (fr != FR_OK) stop(step, "f_open for the read back", (int)fr);
    if ((uint32_t)f_size(&g_fil) != len) { f_close(&g_fil); stop(step, "size after writing", (int)f_size(&g_fil)); }
    while (done < len) {
        fr = f_read(&g_fil, g_sec, 512u, &br);
        if (fr != FR_OK || br == 0) { f_close(&g_fil); stop(step, "f_read in the read back", (int)fr); }
        if (memcmp(g_sec, (const void *)(src + done), br) != 0) { f_close(&g_fil); stop(step, "read back differs from the payload", (int)(done >> 9)); }
        c = crc_upd(c, g_sec, br); done += br;
    }
    f_close(&g_fil);
    printf("SDPUT   %s: read back in %u ms, crc %08x: %s\n", name, (unsigned)ms_since(t0), (unsigned)~c, (~c == crc) ? "as expected" : "NOT AS EXPECTED");
    if (~c != crc) stop(step, "crc of the read back", 0);
}

int main(void) {
    const desc_t *d = (const desc_t *)DESC_ADDR;
    FRESULT fr; DIR dir; FILINFO fi; DWORD nclst = 0; FATFS *pfs; UINT n;
    uint64_t t_all;

    UartStdOutInit();
    printf("\nsdput v1: write files to the SD card through the SoC (8 Dec 2026)\n");
    t_all = cnt();
    crc_init();

    /* ---- step 0: descriptor and payload ---- */
    if (d->magic != DESC_MAGIC || d->nnew > 4u || d->nold > 4u) stop("0", "no descriptor at 0x84000000", (int)d->magic);
    if (crc_mem(DESC_ADDR, sizeof(desc_t) - 4u) != d->desc_crc) stop("0", "descriptor crc", 0);
    for (uint32_t i = 0; i < d->nnew; i++) {
        uint32_t c = crc_mem(d->n[i].addr, d->n[i].len);
        printf("SDPUT 0 payload %-12s %8u bytes at %08x, crc %08x: %s\n", d->n[i].name, (unsigned)d->n[i].len, (unsigned)d->n[i].addr, (unsigned)c,
               c == d->n[i].crc ? "as expected" : "NOT AS EXPECTED");
        if (c != d->n[i].crc) stop("0", "payload crc in the DDR4", (int)i);
    }

    /* ---- step 1: card, raw single-block write and read on scratch sectors ---- */
    if (disk_initialize(0) & (STA_NOINIT | STA_NODISK)) stop("1", "card initialisation", 0);
    for (uint32_t s = 0; s < 16u; s++) {
        for (uint32_t i = 0; i < 512u; i++) g_sec[i] = (uint8_t)(0x69u + s * 37u + i * 11u + (i >> 5));
        if (disk_write(0, g_sec, SCRATCH + s, 1) != RES_OK) stop("1", "single-block write to a scratch sector", (int)s);
    }
    for (uint32_t s = 0; s < 16u; s++) {
        memset(g_sec2, 0xEE, 512u);
        if (disk_read(0, g_sec2, SCRATCH + s, 1) != RES_OK) stop("1", "single-block read of a scratch sector", (int)s);
        for (uint32_t i = 0; i < 512u; i++) if (g_sec2[i] != (uint8_t)(0x69u + s * 37u + i * 11u + (i >> 5))) stop("1", "scratch sector read back differs", (int)s);
    }
    printf("SDPUT 1 card initialised; 16 scratch sectors written and read back one block at a time: good\n");

    /* ---- step 2: mount, the files that are on the card ---- */
    fr = f_mount(&g_fs, "", 1);
    if (fr != FR_OK) stop("2", "f_mount", (int)fr);
    printf("SDPUT 2 volume mounted, fs_type %u, %u sectors per cluster; files on the card:\n", (unsigned)g_fs.fs_type, (unsigned)g_fs.csize);
    check_old(d, "2");
    fr = f_getfree("", &nclst, &pfs);
    if (fr != FR_OK) stop("2", "f_getfree", (int)fr);
    printf("SDPUT 2 free space: %u clusters = %u MB\n", (unsigned)nclst, (unsigned)(((uint64_t)nclst * g_fs.csize) >> 11));
    if (d->rsv & 1u) {                                  /* check only: the dry run of this tool */
        f_mount(0, "", 0);
        printf("SDPUT DONE (check only): no file was created or changed, %u s\n", (unsigned)(ms_since(t_all) / 1000u));
        TEST_PASS();
        while (1) { }
    }

    /* ---- step 3: trial file ---- */
    {
        const uintptr_t tb = 0x83000000UL; const uint32_t tl = 64u * 1024u;
        uint8_t *p = (uint8_t *)tb;
        for (uint32_t i = 0; i < tl; i++) p[i] = (uint8_t)(i * 7u + (i >> 9) * 3u + 0x5Au);
        printf("SDPUT 3 trial file WRTEST.BIN, 64 KB:\n");
        put_file("WRTEST.BIN", tb, tl, crc_mem(tb, tl), "3");
        printf("SDPUT 3 the files that were on the card, after the trial:\n");
        check_old(d, "3");
    }

    /* ---- step 4: the new files ---- */
    for (uint32_t i = 0; i < d->nnew; i++) {
        printf("SDPUT 4 new file %s:\n", d->n[i].name);
        put_file(d->n[i].name, d->n[i].addr, d->n[i].len, d->n[i].crc, "4");
    }

    /* ---- step 5: everything once more, directory, unmount ---- */
    printf("SDPUT 5 the files that were on the card, after all writes:\n");
    check_old(d, "5");
    for (uint32_t i = 0; i < d->nnew; i++) {
        uint32_t len = 0, crc = 0; int r = file_crc(d->n[i].name, &len, &crc);
        printf("SDPUT   %-12s %8u bytes, crc %08x: %s\n", d->n[i].name, (unsigned)len, (unsigned)crc, (r == 0 && len == d->n[i].len && crc == d->n[i].crc) ? "as expected" : "NOT AS EXPECTED");
        if (r != 0 || len != d->n[i].len || crc != d->n[i].crc) stop("5", d->n[i].name, r);
    }
    fr = f_opendir(&dir, "/");
    if (fr != FR_OK) stop("5", "f_opendir", (int)fr);
    printf("SDPUT 5 directory of the card:\n");
    for (n = 0; n < 64u; n++) {
        fr = f_readdir(&dir, &fi);
        if (fr != FR_OK || fi.fname[0] == 0) break;
        printf("SDPUT   %-13s %9u %s\n", fi.fname, (unsigned)fi.fsize, (fi.fattrib & AM_DIR) ? "<dir>" : "");
    }
    f_closedir(&dir);
    fr = f_getfree("", &nclst, &pfs);
    printf("SDPUT 5 free space now: %u clusters = %u MB\n", (unsigned)nclst, (unsigned)(((uint64_t)nclst * g_fs.csize) >> 11));
    f_mount(0, "", 0);
    printf("SDPUT DONE: %u new files on the card, old files unchanged, %u s\n", (unsigned)d->nnew, (unsigned)(ms_since(t_all) / 1000u));
    TEST_PASS();
    while (1) { }
}
