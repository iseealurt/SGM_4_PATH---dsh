"""Cross-check: sccb_slave.SccbSlave model against real hw/soc/rtl/soc_sccb_wr.sv.

Uses sccb_wrap.sv (TICK_DIV=4, 100 MHz clock -> tick 40 ns, bit 160 ns, SCL 6.25 MHz).
Checks a good transaction (4 bytes {0x78, addr_hi, addr_lo, data}, all ACKed,
dut.nack=0), a NACKed transaction (dut.nack=1), and the parsed write list.
"""

from __future__ import annotations

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

from sccb_slave import SccbSlave


async def _txn(dut, slave, addr: int, data: int, timeout_cycles: int = 5000):
    await FallingEdge(dut.clk)
    dut.addr.value = addr
    dut.data.value = data
    dut.start.value = 1
    await FallingEdge(dut.clk)
    dut.start.value = 0
    for i in range(timeout_cycles):
        await RisingEdge(dut.clk)
        await Timer(1, unit="ns")
        if int(dut.done.value) == 1:
            return int(dut.nack.value)
    raise AssertionError(f"SCCB transaction timeout addr=0x{addr:04x} data=0x{data:02x}")


@cocotb.test()
async def test_sccb_slave_matches_rtl(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.rst_n.value = 0
    dut.start.value = 0
    dut.addr.value = 0
    dut.data.value = 0
    dut.slave_sda_low.value = 0
    for _ in range(5):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1
    for _ in range(3):
        await RisingEdge(dut.clk)

    slave = SccbSlave(dut.scl_line, dut.sda_line, dut.slave_sda_low, addr=0x3C, ack=True)
    cocotb.start_soon(slave.run())
    await RisingEdge(dut.clk)

    # 1) good transactions
    assert await _txn(dut, slave, 0x3103, 0x11) == 0
    assert await _txn(dut, slave, 0x3008, 0x82) == 0
    await Timer(400, unit="ns")
    assert len(slave.transactions) == 2, slave.transactions
    for t, exp in zip(slave.transactions, ([0x78, 0x31, 0x03, 0x11], [0x78, 0x30, 0x08, 0x82])):
        assert t.bytes == exp, (t.bytes, exp)
        assert t.acks == [True] * 4, t.acks
        assert t.stopped is True
    assert slave.writes == [(0x3103, 0x11), (0x3008, 0x82)], slave.writes
    assert slave.model.ack_mismatches == 0
    # TICK_DIV=4 @100MHz -> tick 40ns, 4 ticks/bit -> SCL period 160 ns = 6.25 MHz
    assert slave.scl_periods_ns.count(160.0) >= 30, sorted(set(slave.scl_periods_ns))
    assert abs(slave.model.scl_frequency_hz() - 6_250_000.0) < 1.0  # median ignores idle gaps

    # 2) NACK injection: from this transaction on the slave does not ACK
    slave.model.ack = False
    assert await _txn(dut, slave, 0x5000, 0x5A) == 1, "DUT must report nack=1 when slave NACKs"
    await Timer(400, unit="ns")
    t = slave.transactions[-1]
    assert t.bytes == [0x78, 0x50, 0x00, 0x5A], t.bytes
    assert t.acks == [False, False, False, False], t.acks
    assert slave.model.attempted_writes[-1] == (0x5000, 0x5A)
    assert (0x5000, 0x5A) not in slave.writes and len(slave.writes) == 2

    # 3) ACK again -> works, dut.nack returns 0
    slave.model.ack = True
    assert await _txn(dut, slave, 0x300A, 0x04) == 0
    await Timer(400, unit="ns")
    assert slave.writes[-1] == (0x300A, 0x04)
    assert len(slave.transactions) == 4
    cocotb.log.info("sccb_slave vs RTL: 4 transactions matched (good/NACK/good), SCL=%.2f MHz",
                    slave.model.scl_frequency_hz() / 1e6)
