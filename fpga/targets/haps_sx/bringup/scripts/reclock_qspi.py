#!/usr/bin/env python3
"""reclock_qspi.py <sl_ahb_qspi checkout> <FPGA clock divider file> <output dir>

Makes the FPGA variant of the upstream SoC Labs QSPI controller (MBT-69, 30 Nov 2026).

Upstream clocks qspi_controller and two registers of qspi_controller_mux from QSPI_SCLK_i, a clock that
qspi_clock_div derives from HCLK with a run-time divider and uses on both edges. On the HAPS-SX that derived clock could
not be constrained or routed reliably (September 2026, haps_top.xdc history), so the FPGA build keeps SCLK as a
registered level in the HCLK domain plus two one-cycle enables:

    QSPI_SCLK_RISE_EN   high in the HCLK cycle whose edge takes SCLK from 0 to 1
    QSPI_SCLK_FALL_EN   high in the HCLK cycle whose edge takes SCLK from 1 to 0

Every block that upstream clocks on posedge (negedge) QSPI_SCLK_i is clocked on HCLK here and holds its registers
unless the rise (fall) enable is high. Nothing else changes: no expression, no state, no reset value. The transform is
done with exact text edits that are checked, so a later upstream version that no longer fits fails here, loudly.

Files written:  qspi_controller.sv, qspi_controller_mux.v, top_ahb_qspi.v (converted), qspi_clock_div.v (the FPGA divider,
                copied). All other files of the controller are used unmodified from the checkout.
"""
import re, sys, os, hashlib, subprocess

def strip_comment_spans(t):
    """list of (start, end) spans of // comments, so searches can skip them"""
    return [(m.start(), m.end()) for m in re.finditer(r'//[^\n]*', t)]

def find_code(t, pattern, start):
    spans = strip_comment_spans(t)
    for m in re.finditer(pattern, t[start:]):
        s = start + m.start()
        if not any(a <= s < b for a, b in spans):
            return s, start + m.end()
    raise SystemExit("pattern %r not found after offset %d" % (pattern, start))

def convert(text, clock_name, expect_async, expect_noreset, name):
    """clock_name: QSPI_SCLK_i or QSPI_SCLK. Returns the converted text and the per-kind counts."""
    out = text
    n_async = n_noreset = 0
    # 1. blocks with the asynchronous reset: hold branch inserted in front of the first 'else' after the reset branch
    hdr = re.compile(r'always\s*@\s*\(\s*(posedge|negedge)\s+' + clock_name + r'\s+or\s+negedge\s+HRESETn\s*\)')
    pos = 0
    while True:
        m = hdr.search(out, pos)
        if not m: break
        en = "QSPI_SCLK_RISE_EN" if m.group(1) == "posedge" else "QSPI_SCLK_FALL_EN"
        new_hdr = "always @(posedge HCLK or negedge HRESETn)"
        out = out[:m.start()] + new_hdr + out[m.end():]
        p = m.start() + len(new_hdr)
        r0, r1 = find_code(out, r'if\s*\(\s*[~!]\s*HRESETn\s*\)', p)
        gap = re.sub(r'//[^\n]*', '', out[p:r0])
        assert re.fullmatch(r'\s*(begin)?\s*', gap), "%s: reset test is not the first statement of the block: %r" % (name, gap[:60])
        e0, e1 = find_code(out, r'\belse\b', r1)
        branch = re.sub(r'//[^\n]*', '', out[r1:e0])
        assert not re.search(r'\b(if|case|always)\b', branch), "%s: the reset branch is not plain assignments" % name
        ins = "else if (~%s) begin end /* FPGA: upstream clocks this block on the %s edge of %s */ else" % (en, "rising" if m.group(1) == "posedge" else "falling", clock_name)
        out = out[:e0] + ins + out[e1:]
        pos = e0 + len(ins)
        n_async += 1
    # 2. blocks without reset: the whole body under the enable
    hdr2 = re.compile(r'always\s*@\s*\(\s*(posedge|negedge)\s+' + clock_name + r'\s*\)\s*begin')
    pos = 0
    while True:
        m = hdr2.search(out, pos)
        if not m: break
        en = "QSPI_SCLK_RISE_EN" if m.group(1) == "posedge" else "QSPI_SCLK_FALL_EN"
        new = "always @(posedge HCLK) if (%s) begin /* FPGA: upstream clocks this block on the %s edge of %s */" % (en, "rising" if m.group(1) == "posedge" else "falling", clock_name)
        out = out[:m.start()] + new + out[m.end():]
        pos = m.start() + len(new)
        n_noreset += 1
    assert (n_async, n_noreset) == (expect_async, expect_noreset), "%s: converted %d + %d blocks, expected %d + %d" % (name, n_async, n_noreset, expect_async, expect_noreset)
    left = [l for l in re.sub(r'//[^\n]*', '', out).split('\n') if re.search(r'(posedge|negedge)\s+' + clock_name + r'\b', l)]
    assert not left, "%s: clock still used as a clock: %s" % (name, left[:2])
    return out

def edit(text, old, new, name, count=1):
    assert text.count(old) == count, "%s: expected %d x %r, found %d" % (name, count, old[:70], text.count(old))
    return text.replace(old, new)

def main():
    src, divider, outdir = sys.argv[1:4]
    L = os.path.join(src, "logical")
    rev = subprocess.run(["git", "-C", src, "rev-parse", "--short", "HEAD"], stdout=subprocess.PIPE, universal_newlines=True).stdout.strip()
    banner = ("// FPGA VARIANT, GENERATED - do not edit. Made by reclock_qspi.py from SoC-Labs sl_ahb_qspi %s, file %%s (md5 %%s).\n"
              "// Only the clocking differs from upstream: QSPI_SCLK_i is a level, and each block that upstream clocks on an\n"
              "// edge of it is clocked on HCLK and enabled by QSPI_SCLK_RISE_EN or QSPI_SCLK_FALL_EN.\n" % rev)
    os.makedirs(outdir, exist_ok=True)
    report = []
    # ---- qspi_controller.sv
    rel = "qspi_controller/logical/qspi_controller.sv"; t = open(os.path.join(L, rel)).read(); md = hashlib.md5(t.encode()).hexdigest()[:8]
    t2 = convert(t, "QSPI_SCLK_i", 9, 1, rel)
    t2 = edit(t2, "    input  wire         QSPI_SCLK_i,\n",
              "    input  wire         QSPI_SCLK_i,         // FPGA: the SCLK level, not a clock\n"
              "    input  wire         QSPI_SCLK_RISE_EN,   // FPGA: enable for the blocks upstream clocks on the rising edge\n"
              "    input  wire         QSPI_SCLK_FALL_EN,   // FPGA: enable for the blocks upstream clocks on the falling edge\n", rel)
    open(os.path.join(outdir, "qspi_controller.sv"), "w").write(banner % (rel, md) + t2); report.append((rel, md, "9 blocks with reset, 1 without"))
    # ---- qspi_controller_mux.v
    rel = "qspi_controller/logical/qspi_controller_mux.v"; t = open(os.path.join(L, rel)).read(); md = hashlib.md5(t.encode()).hexdigest()[:8]
    t2 = convert(t, "QSPI_SCLK", 2, 0, rel)
    m = re.search(r'module\s+qspi_controller_mux\s*\(', t2); assert m, rel
    t2 = t2[:m.end()] + "\n    input  wire         HCLK,                // FPGA: the clock of this module\n    input  wire         QSPI_SCLK_RISE_EN,   // FPGA: enable for the rising edge of SCLK" + t2[m.end():]
    open(os.path.join(outdir, "qspi_controller_mux.v"), "w").write(banner % (rel, md) + t2); report.append((rel, md, "2 blocks with reset"))
    # ---- top_ahb_qspi.v: wire the two enables
    rel = "top_ahb_qspi/logical/top_ahb_qspi.v"; t = open(os.path.join(L, rel)).read(); md = hashlib.md5(t.encode()).hexdigest()[:8]
    t2 = t
    m = re.search(r'qspi_controller_mux\s+u_qspi_controller_mux\s*\(', t2); assert m, "mux instance"
    t2 = t2[:m.end()] + "\n    .HCLK(HCLK),\n    .QSPI_SCLK_RISE_EN(QSPI_SCLK_RISE_EN)," + t2[m.end():]
    m = re.search(r'qspi_clock_div\s+u_qspi_clock_div\s*\(', t2); assert m, "divider instance"
    t2 = t2[:m.end()] + "\n    .QSPI_SCLK_RISE_EN(QSPI_SCLK_RISE_EN),\n    .QSPI_SCLK_FALL_EN(QSPI_SCLK_FALL_EN)," + t2[m.end():]
    m = re.search(r'qspi_controller\s+u_qspi_controller\s*\(', t2); assert m, "controller instance"
    t2 = t2[:m.end()] + "\n    .QSPI_SCLK_RISE_EN(QSPI_SCLK_RISE_EN),\n    .QSPI_SCLK_FALL_EN(QSPI_SCLK_FALL_EN)," + t2[m.end():]
    m = re.search(r'qspi_controller_mux\s+u_qspi_controller_mux', t2)
    t2 = t2[:m.start()] + "wire QSPI_SCLK_RISE_EN;   // FPGA: see qspi_clock_div.v\nwire QSPI_SCLK_FALL_EN;\n\n" + t2[m.start():]
    open(os.path.join(outdir, "top_ahb_qspi.v"), "w").write(banner % (rel, md) + t2); report.append((rel, md, "two enables wired to divider, controller and mux"))
    # ---- the FPGA divider, as it is
    d = open(divider).read()
    assert "QSPI_SCLK_RISE_EN" in d and "QSPI_SCLK_FALL_EN" in d
    open(os.path.join(outdir, "qspi_clock_div.v"), "w").write(d); report.append(("qspi_clock_div.v (FPGA divider, copied)", hashlib.md5(d.encode()).hexdigest()[:8], "level + two enables"))
    print("sl_ahb_qspi", rev)
    for r in report: print("  %-52s upstream md5 %s  %s" % r)

if __name__ == "__main__":
    main()
