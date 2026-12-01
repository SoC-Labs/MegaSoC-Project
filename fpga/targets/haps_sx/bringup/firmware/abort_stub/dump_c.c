// dump_c.c v3, 27 Nov 2026. C part of the diagnostic stub (see dump_stub.S). No RW or ZI data: everything lives at
// fixed SRAM addresses above the heap. Console output goes through the image's own c_print(), whose buffer holds 160
// characters and is not bounds-checked: every line printed here stays below 130 characters.
#include <stdint.h>
typedef int (*print_t)(const char *, ...);
#define P        ((print_t)C_PRINT_ADDR)
#define SAVE     ((volatile uint64_t *)0x0080C000UL)
#define RES      ((volatile uint64_t *)0x0080C200UL)
#define SCRB     0x0080D000UL
#define DEAD     0xDEAD0000DEAD0000UL
#define BUSY     0x00106000u            /* SDIO_CMDBUSY | SDIO_DMA | SDIO_CARDBUSY, the driver's phase-1 mask */
#define SDIO_BASE 0x01010000UL
extern uint64_t run_site(uint64_t dev, uint64_t x8v, uint64_t w9v, uint64_t w20v, volatile uint64_t *out, uint64_t entry);
extern uint64_t call_catch(uint64_t fn, uint64_t a0, uint64_t a1, volatile uint64_t *out);
extern uint64_t race_probe(uint64_t base, uint64_t cmd, uint64_t *t_after);
extern void     inval_line(uint64_t addr);
extern void     inval_all_i(void);
static inline uint64_t cnt(void) { uint64_t v; __asm volatile("mrs %0, cntpct_el0" : "=r"(v)); return v; }
#define RD32(a)  (*(volatile uint32_t *)(a))
#define RD64(a)  (*(volatile uint64_t *)(a))
#define SRAMPTR(r) ((r) >= 0x00800000UL && (r) < 0x0080FFF8UL && !((r) & 7))

/* Runs before anything is printed, so that the instruction cache still holds what the failing code used. */
__attribute__((section(".text.a_early"), noinline)) void dump_early(void)
{
  volatile uint64_t *fdev = (volatile uint64_t *)SCRB;
  volatile uint32_t *fa = (volatile uint32_t *)(SCRB + 0x100), *fb = (volatile uint32_t *)(SCRB + 0x200);
  uint64_t base = SDIO_BASE, dev = 0, r, t; uint32_t s;
  int i;
  for (i = 0; i < 96; i++) RES[i] = 0;
  r = SAVE[19]; if (SRAMPTR(r) && RD64(r) == SDIO_BASE) dev = r;                    /* inside the driver */
  if (!dev) { r = SAVE[25]; if (SRAMPTR(r) && RD64(r) == SDIO_BASE) dev = r; }      /* inside sdio_init() */
  RES[1] = dev;
  RES[2] = cnt(); RES[3] = RD32(base); RES[4] = RD32(base + 4); RES[5] = cnt();     /* the controller as it was left */
  for (i = 0; i < 8; i++) fdev[i] = 0;
  fdev[0] = (uint64_t)fa; fa[0] = 0; fa[1] = 0xAAAA0001u; fb[0] = 0; fb[1] = 0xBBBB0002u;
  for (i = 0; i < 8; i++)        /* E2: enter at the return address, x8 = decoy */
    RES[8 + 3 * i] = run_site((uint64_t)fdev, (uint64_t)fb, 0, 0xAAAA0001u, &RES[9 + 3 * i], SITE + 0x10);
  for (i = 0; i < 16; i++)       /* E1: from the line start, through the call and the return */
    RES[32 + 3 * i] = run_site((uint64_t)fdev, (uint64_t)fa, 0, 0xAAAA0001u, &RES[33 + 3 * i], SITE);
  do { s = RD32(base); t = cnt(); } while ((s & BUSY) && (t - RES[2]) < 40000000UL);   /* how long it stayed busy */
  RES[6] = t - RES[2]; RES[7] = s; RES[80] = RD32(base + 4);
}

static void battery(const char *name, int n, int cold, uint64_t dev, uint64_t x8v, uint64_t w9v, uint64_t w20v,
                    uint64_t entry, uint64_t want_x8, int have_want_w0, uint32_t want_w0)
{
  volatile uint64_t *out = &RES[84];
  uint64_t r, fr = 0, fo0 = 0, fo1 = 0;
  int i, ok = 0, bad = 0, nest = 0, first = -1;
  for (i = 0; i < n; i++) {
    if (cold) inval_line(SITE);
    if (cold == 2) inval_all_i();
    r = run_site(dev, x8v, w9v, w20v, out, entry);
    if (r == DEAD) { nest++; if (first < 0) { first = i; fr = r; fo0 = out[0]; fo1 = out[1]; } }
    else if (out[0] != want_x8 || (have_want_w0 && (uint32_t)r != want_w0)) { bad++; if (first < 0) { first = i; fr = r; fo0 = out[0]; fo1 = out[1]; } }
    else ok++;
  }
  P("#T %s: n=%d ok=%d wrong=%d abort=%d\n", name, n, ok, bad, nest);
  if (first >= 0) P("#T   first at %d: w0=%lX x8/FAR=%lX ELR=%lX ESR=%lX\n", first, fr, fo0, fo1, SAVE[42]);
}

/* The image's own sdio_send_op_cond(dev, arg) on the real controller and card: CMD55, then ACMD41. */
static void calls(const char *name, int n, int cold, uint64_t dev, uint64_t arg)
{
  volatile uint64_t *out = &RES[90];
  uint64_t r, t0, t, tmin = ~0UL, tmax = 0, tsum = 0, w0a = 0, w0b = 0, ffar = 0, felr = 0, fesr = 0, a;
  int i, ok = 0, nest = 0, na = 0, nb = 0, nother = 0, first = -1;
  for (i = 0; i < n; i++) {
    if (cold == 1 || cold == 3) inval_line(SITE);
    if (cold == 2) for (a = (SOC & ~63UL) - 0x40; a < SOC + 0x500; a += 64) inval_line(a);
    if (cold >= 2) inval_all_i();
    t0 = cnt();
    r = call_catch(SOC, dev, arg, out);
    t = cnt() - t0;
    if (r == DEAD) { nest++; if (first < 0) { first = i; ffar = out[0]; felr = out[1]; fesr = SAVE[42]; } continue; }
    ok++; tsum += t; if (t < tmin) tmin = t; if (t > tmax) tmax = t;
    if (!na || r == w0a) { w0a = r; na++; } else if (!nb || r == w0b) { w0b = r; nb++; } else nother++;
  }
  P("#F %s: n=%d returned=%d abort=%d ticks min %ld avg %ld max %ld\n", name, n, ok, nest, (long)tmin, (long)(ok ? tsum / (uint64_t)ok : 0), (long)tmax);
  P("#F   results %08lX x%d, %08lX x%d, other x%d\n", w0a, na, w0b, nb, nother);
  if (first >= 0) P("#F   first abort at call %d: ELR=%lX FAR=%lX ESR=%lX\n", first, felr, ffar, fesr);
}

static void race(const char *name, uint64_t base, int cold, uint32_t cmd)
{
  uint64_t t0, t1 = 0, t, tb = 0, tc = 0; uint32_t s0, s = 0; int seen;
  t0 = cnt();
  do { s = RD32(base); } while ((s & BUSY) && (cnt() - t0) < 2000000UL);     /* idle first */
  RD32(base + 4) = 0;
  if (cold) inval_line((uint64_t)&race_probe);
  t0 = cnt();
  s0 = (uint32_t)race_probe(base, cmd, &t1);
  seen = (s0 & BUSY) != 0;
  do {
    s = RD32(base); t = cnt();
    if (!seen && (s & BUSY)) { seen = 1; tb = t - t1; }
    if (seen && !(s & BUSY)) { tc = t - t1; break; }
  } while ((t - t1) < 400000UL);
  P("#R %s cmd=%04lX: s0=%08lX %s call %ld ticks, busy +%ld, idle +%ld, last=%08lX\n", name, (unsigned long)cmd, (unsigned long)s0,
    (s0 & BUSY) ? "BUSY" : "NOT-BUSY", (long)(t1 - t0), (long)tb, (long)tc, (unsigned long)s);
}

static uint64_t ccsidr(uint64_t sel)
{
  uint64_t v;
  __asm volatile("msr csselr_el1, %1\n isb\n mrs %0, ccsidr_el1" : "=&r"(v) : "r"(sel));
  return v;
}

static void sysregs(const char *when)
{
  uint64_t v;
  __asm volatile("mrs %0, isr_el1" : "=r"(v));          P("#%s: ISR_EL1=%lX", when, v);
  __asm volatile("mrs %0, S3_1_C15_C2_2" : "=r"(v));    P(" CPUMERRSR=%lX", v);
  __asm volatile("mrs %0, S3_1_C15_C2_3" : "=r"(v));    P(" L2MERRSR=%lX", v);
  __asm volatile("mrs %0, daif" : "=r"(v));             P(" DAIF=%lX\n", v);
}

void dump_report(void)
{
  volatile uint64_t *fdev = (volatile uint64_t *)SCRB, *fdev2 = (volatile uint64_t *)(SCRB + 0x40);
  volatile uint32_t *fa = (volatile uint32_t *)(SCRB + 0x100);
  uint64_t v, sp = SAVE[31], x19 = SAVE[19], base = SDIO_BASE, dev = RES[1], t0, t1, r; uint32_t s;
  volatile uint64_t *out = &RES[88];
  int i, ctrl = ((SAVE[34] >> 26) & 0x3F) == 0x3C;       /* BRK = the control image; anything else = a real exception */
  P("\n#DUMP v3 site=%lX cnt=%016lX elr=%016lX esr=%08lX\n", (unsigned long)SITE, SAVE[32], SAVE[33], SAVE[34]);
  P("#far=%016lX spsr=%08lX %s\n", SAVE[35], SAVE[36], ctrl ? "(control: BRK after the first ACMD41)" : "(REAL EXCEPTION)");
  for (i = 0; i < 28; i += 4)
    P("#x%02d=%016lX x%02d=%016lX x%02d=%016lX x%02d=%016lX\n", i, SAVE[i], i + 1, SAVE[i + 1], i + 2, SAVE[i + 2], i + 3, SAVE[i + 3]);
  P("#x28=%016lX x29=%016lX x30=%016lX  sp=%016lX\n", SAVE[28], SAVE[29], SAVE[30], sp);
  P("#x8-x11=%lX (1312D00 = x8 is the callee's deadline)  cnt-x11=%ld ticks\n", SAVE[8] - SAVE[11], (long)(SAVE[32] - SAVE[11]));
  for (i = 0; i < 8; i++)
    P("#E2.%d w0=%lX x8=%lX st=%lX%s\n", i, RES[8 + 3 * i], RES[9 + 3 * i], RES[10 + 3 * i],
      (RES[8 + 3 * i] == 0xAAAA0001u) ? " executed" : (RES[8 + 3 * i] == 0xBBBB0002u) ? " NO-EFFECT" : " ?");
  for (i = 0; i < 16; i++)
    P("#E1.%d w0=%lX x8=%lX st=%lX%s\n", i, RES[32 + 3 * i], RES[33 + 3 * i], RES[34 + 3 * i],
      (RES[32 + 3 * i] == 0xAAAA0001u) ? " ok" : (RES[32 + 3 * i] == DEAD) ? " ABORT-AGAIN" : " ?");
  P("#dev=%lX [x19]=%lX\n", dev, SRAMPTR(x19) ? RD64(x19) : 0xBADUL);
  P("#ctl when taken: status=%08lX resp=%08lX, read took %ld ticks, %ld after the exception\n", RES[3], RES[4], (long)(RES[5] - RES[2]), (long)(RES[2] - SAVE[32]));
  P("#ctl idle %ld ticks later: status=%08lX resp=%08lX\n", (long)RES[6], RES[7], RES[80]);
  if (SRAMPTR(x19) && x19 < 0x0080FF00UL)
    for (i = 0; i < 8; i += 4)
      P("#[x19]+%02X: %016lX %016lX %016lX %016lX\n", i * 8, RD64(x19 + i * 8), RD64(x19 + i * 8 + 8), RD64(x19 + i * 8 + 16), RD64(x19 + i * 8 + 24));
  if (sp >= 0x00804100UL && sp <= 0x00805F00UL && !(sp & 7))
    for (i = -16; i < 24; i += 4)
      P("#stk %lX: %016lX %016lX %016lX %016lX\n", sp + i * 8, RD64(sp + i * 8), RD64(sp + i * 8 + 8), RD64(sp + i * 8 + 16), RD64(sp + i * 8 + 24));
  for (i = 0; i < 16; i += 8)
    P("#code %lX (data-side read): %08lX %08lX %08lX %08lX %08lX %08lX %08lX %08lX\n", (unsigned long)(SITE + i * 4),
      (unsigned long)RD32(SITE + i * 4), (unsigned long)RD32(SITE + i * 4 + 4), (unsigned long)RD32(SITE + i * 4 + 8), (unsigned long)RD32(SITE + i * 4 + 12),
      (unsigned long)RD32(SITE + i * 4 + 16), (unsigned long)RD32(SITE + i * 4 + 20), (unsigned long)RD32(SITE + i * 4 + 24), (unsigned long)RD32(SITE + i * 4 + 28));
  __asm volatile("mrs %0, sctlr_el3" : "=r"(v));        P("#SCTLR_EL3=%lX", v);
  __asm volatile("mrs %0, scr_el3" : "=r"(v));          P(" SCR_EL3=%lX", v);
  __asm volatile("mrs %0, S3_1_C15_C2_1" : "=r"(v));    P(" CPUECTLR=%lX", v);
  __asm volatile("mrs %0, S3_1_C15_C2_0" : "=r"(v));    P(" CPUACTLR=%lX", v);
  __asm volatile("mrs %0, S3_1_C11_C0_2" : "=r"(v));    P(" L2CTLR=%lX", v);
  __asm volatile("mrs %0, midr_el1" : "=r"(v));         P(" MIDR=%lX\n", v);
  __asm volatile("mrs %0, ctr_el0" : "=r"(v));
  P("#CTR=%lX CCSIDR L1D=%lX L1I=%lX L2=%lX\n", v, ccsidr(0), ccsidr(1), ccsidr(2));
  sysregs("before the batteries");
  for (i = 0; i < 8; i++) fdev[i] = 0;
  fdev[0] = (uint64_t)fa; fa[0] = 0; fa[1] = 0xAAAA0001u;
  for (i = 0; i < 8; i++) fdev2[i] = 0;
  fdev2[0] = base;
  __asm volatile("msr daifclr, #4\n isb");               /* SError unmasked, as in the test itself */
  battery("warm, RAM device", 2000, 0, (uint64_t)fdev, (uint64_t)fa, 0, 0xAAAA0001u, SITE, (uint64_t)fa, 1, 0xAAAA0001u);
  battery("cold line, RAM device", 2000, 1, (uint64_t)fdev, (uint64_t)fa, 0, 0xAAAA0001u, SITE, (uint64_t)fa, 1, 0xAAAA0001u);
  battery("cold line + I-cache flushed, RAM device", 1000, 2, (uint64_t)fdev, (uint64_t)fa, 0, 0xAAAA0001u, SITE, (uint64_t)fa, 1, 0xAAAA0001u);
  battery("cold line, real controller, null command", 1000, 1, (uint64_t)fdev2, base, 0x8080, 0, SITE, base, 0, 0);
  if (dev) {
    calls("warm", ctrl ? 3000 : 500, 0, dev, 0);
    if (ctrl) {
      calls("site line cold", 1500, 1, dev, 0);
      calls("site line cold + I-cache flushed", 1500, 3, dev, 0);
      calls("driver code cold", 500, 2, dev, 0);
    }
  }
  if (ctrl) {
    for (i = 0; i < 6; i++) {                            /* the real sequence with a real command, CMD55 */
      int cold = (i >= 2);
      t0 = cnt(); do { s = RD32(base); } while ((s & BUSY) && (cnt() - t0) < 2000000UL);
      if (cold) inval_line(SITE);
      t0 = cnt();
      r = run_site((uint64_t)fdev2, base, 0x8177, 0, out, SITE);
      t1 = cnt(); s = RD32(base);
      P("#C55 %s %d: %ld ticks, w0=%lX x8=%lX st=%lX, status after=%08lX %s\n", cold ? "cold" : "warm", i, (long)(t1 - t0), r, out[0], out[1],
        (unsigned long)s, (s & BUSY) ? "STILL-BUSY" : "idle");
    }
    for (i = 0; i < 2; i++) race("warm", base, 0, 0x8177);
    for (i = 0; i < 4; i++) race("cold", base, 1, 0x8177);
  }
  __asm volatile("msr daifset, #4\n isb");
  sysregs("after the batteries");
  P("#exceptions inside the diagnostics: %ld, last ELR=%lX ESR=%lX FAR=%lX\n#DUMP end\n", SAVE[40], SAVE[41], SAVE[42], SAVE[43]);
}
