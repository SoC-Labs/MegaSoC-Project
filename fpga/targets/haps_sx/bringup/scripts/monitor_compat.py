# monitor_compat.py, 30 Nov 2026 (MBT-69, item 3 of the ticket): the register sequences of the HAPS boot ROM monitor
# (megasoc_tech/software/src/bootloader_monitor/bootloader.c: qspi_cmd(), SPI_WAIT_BUSY(), jedec(), sr1(),
# flash_erase_4k(), flash_program(), xip_spi()) replayed against a QSPI controller, to show that the ROM that is in
# the bitstream needs no change. Checked: what the flash receives on its pins, what ends up in the flash memory and
# what the CPU reads back, with the monitor's "raw" write mapping (byte i of the data at bits 8*(i&3) of WRITE_DATA).
# Run for the FPGA copy of builds <= 67 and for the build 68 variant of the upstream controller; the two logs are compared.
import os
import cocotb
from cocotb.triggers import ClockCycles, RisingEdge, Timer
from ahb_qspi_tests import TB
from SST26VF064B import SPI_RESET

EN, RD, WR, ADDR = 1 << 8, 1 << 9, 1 << 10, 1 << 11
def NBYTES(n): return ((n - 1) & 0xF) << 16
def DUMMY(n): return (n & 0xF) << 12

class Pins:
    """Every transaction on the flash pins: clocks while nCS is low and the bits the controller drives on IO0."""
    def __init__(self, dut):
        self.dut, self.tx, self.cur = dut, [], None
        cocotb.start_soon(self._run())
    async def _run(self):
        d = self.dut
        while True:
            await RisingEdge(d.QSPI_SCLK)
            if int(d.QSPI_nCS.value) == 0:
                if self.cur is None: self.cur = []
                try: b = int(d.u_ahb_qspi_pads.u_top_ahb_qspi.QSPI_IO_o.value) & 1     # what the controller drives on IO0
                except ValueError: b = 0
                self.cur.append(b)
    def close(self):
        if self.cur is not None:
            bits = self.cur; by = [int("".join(str(x) for x in bits[i:i + 8]), 2) for i in range(0, len(bits) - len(bits) % 8, 8)]
            self.tx.append((len(bits), by)); self.cur = None

@cocotb.test()
async def monitor_compat(dut):
    tb = TB(dut); log = tb.log
    gap = int(os.environ.get("MON_GAP", "0"))          # HCLK cycles between register accesses (0 = as fast as the bus)
    await tb.cycle_reset(); await SPI_RESET(dut, tb)
    pins = Pins(dut)
    async def w(a, v):
        await tb.config_ahb_master.write(a, v)
        if gap: await ClockCycles(dut.HCLK, gap)
    async def r(a):
        v = int((await tb.config_ahb_master.read(a, 4))[0]['data'], 16)
        if gap: await ClockCycles(dut.HCLK, gap)
        return v
    async def mon_cmd(cmd, addr=0, wd=None, name=""):
        """qspi_cmd(): SPI_ADDR, WRITE_DATA raw, SPI_CMD without and with Enable, SPI_WAIT_BUSY, Enable off"""
        await w(0x0C, addr & 0x3FFFFF)
        if wd is not None:
            words = [0, 0, 0, 0]
            for i, b in enumerate(wd[:16]): words[i >> 2] |= b << (8 * (i & 3))
            for i in range(4): await w(0x20 + 4 * i, words[i])
        await w(0x08, cmd & ~EN); await w(0x08, cmd | EN)
        n = 0
        while (await r(0x04)) & 1 != 1:                 # while ((STATUS & Busy) != 1)
            n += 1; assert n < 20000, "%s: BUSY never rose - the monitor would hang here" % name
        n = 0
        while (await r(0x04)) & 1 != 0:                 # while ((STATUS & Busy) != 0)
            n += 1; assert n < 200000, "%s: BUSY never fell - the monitor would hang here" % name
        await w(0x08, cmd & ~EN)
        await ClockCycles(dut.HCLK, 40); pins.close()
        nclk, by = pins.tx[-1]
        log.info("MON %-14s %3d clocks, sent %s", name, nclk, " ".join("%02X" % b for b in by[:21]))
    async def wait_wip(name):
        for _ in range(4000):
            await mon_cmd(0x05 | RD | NBYTES(1), name="sr1")
            if not ((await r(0x10)) >> 24) & 1: return
        raise AssertionError(name + ": flash stays busy")

    await w(0x34, 4)                                     # CLK_DIV = 4, as the monitor sets it
    await mon_cmd(0x9F | RD | NBYTES(4), name="jedec")
    idw = await r(0x10); log.info("MON jedec READ_DATA[0]=%08X, monitor prints %06X", idw, idw & 0xFFFFFF)
    await mon_cmd(0x05 | RD | NBYTES(1), name="sr1")
    s1 = (await r(0x10)) >> 24; log.info("MON sr1=%02X", s1)
    await mon_cmd(0x06, name="wren"); await mon_cmd(0x98, name="unprotect(SST)")
    off = 0x3000
    data = [0x01, 0x23, 0x45, 0x67, 0x89, 0xAB, 0xCD, 0xEF, 0x10, 0x32, 0x54, 0x76, 0x98, 0xBA, 0xDC, 0xFE]
    await mon_cmd(0x06, name="wren"); await mon_cmd(0x20 | ADDR, off, name="erase 4K"); await wait_wip("erase")
    await mon_cmd(0x06, name="wren"); await mon_cmd(0x02 | WR | ADDR | NBYTES(16), off, data, name="program 16"); await wait_wip("program")
    await mon_cmd(0x06, name="wren"); await mon_cmd(0x01 | WR | NBYTES(2), 0, [0x00, 0x02], name="wrsr 2 bytes")
    await mon_cmd(0x06, name="wren"); await mon_cmd(0x31 | WR | NBYTES(1), 0, [0x02], name="31h 1 byte")
    mem = [int(dut.u_sst26vf064b.I0.memory[off + i].value) for i in range(16)]
    log.info("MON flash memory at %06X: %s", off, " ".join("%02X" % b for b in mem))
    assert mem == data, "the flash holds other bytes than the monitor sent: write mapping is not raw"
    # xip_spi(): AHB_CMD = 8 dummy clocks + 0Bh, CTRL = XIP; then the CPU reads the window
    await w(0x30, DUMMY(8) | 0x0B); await w(0x00, 1 << 8)
    words = []
    for i in range(4):
        d = await tb.data_ahb_master.read(off + 4 * i, 4); words.append(int(d[0]['data'], 16))
    want = [data[4 * i] | data[4 * i + 1] << 8 | data[4 * i + 2] << 16 | data[4 * i + 3] << 24 for i in range(4)]
    log.info("MON window words: %s (expected %s)", " ".join("%08X" % x for x in words), " ".join("%08X" % x for x in want))
    assert words == want, "the XIP window returns other words than programmed"
    log.info("MON RESULT gap=%d: write mapping raw, read-back correct, %d transactions", gap, len(pins.tx))
