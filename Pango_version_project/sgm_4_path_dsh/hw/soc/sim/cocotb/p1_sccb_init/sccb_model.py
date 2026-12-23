"""Local SCCB slave model for P1-01 (cocotb 2.1.0, iverilog 12.0).

The model is attached to the open-drain pins of soc_sccb_wr / soc_ov5640_init:
`scl_oe`/`sda_oe` (1 = master pulls the line low) and `sda_in` (the wired-AND
line value seen by the master).

  scl line = 0 if scl_oe else 1
  sda line = 0 if (sda_oe or slave pulls low) else 1

All master outputs only change on the rising edge of the 100 MHz clk, so the
model samples the pins on every falling edge of clk, where they are stable.
`slave pulls low` is asserted for the whole 9th clock period when the slave
acknowledges a byte (ACK = SDA low during the 9th SCL high).  `ack_fn` can
inject NACKs per transaction / per byte:

    ack_fn(tx_id, byte_idx, byte, rx_so_far) -> True (ACK) / False (NACK)

The model records, per transaction: received bytes, the SDA level sampled at
the 9th clock of each byte (0 = ACK, 1 = NACK), whether the master had released
its SDA driver at that clock (open-drain direction check) and the times of all
SCL rising/falling edges (for the SCL frequency check).

This file is deliberately self-contained inside p1_sccb_init/: the shared
cocotb/lib (A1) did not exist when this test was written, so nothing outside
this directory is required.
"""

from __future__ import annotations

import cocotb
from cocotb.triggers import FallingEdge
from cocotb.utils import get_sim_time


def sim_ns() -> int:
    """Current simulation time in integer nanoseconds."""
    return int(get_sim_time(unit="ns"))


class SccbSlave:
    def __init__(self, dut, ack_fn=None):
        self.dut = dut
        self.ack_fn = ack_fn if ack_fn is not None else (lambda tx, bi, byte, rx: True)
        self.transactions: list[dict] = []
        self.events: list[tuple] = []
        self.tx_count = 0
        self.master_drove_high = 0   # samples where sda_oe=1 but the line was not 0
        self._ack_low = 0

    def set_ack_fn(self, ack_fn):
        self.ack_fn = ack_fn if ack_fn is not None else (lambda tx, bi, byte, rx: True)

    async def run(self):
        dut = self.dut
        dut.sda_in.value = 1          # idle: both sides released, pull-up -> 1
        prev_scl = 1
        prev_sda = 1
        started = False
        bit_i = 0
        shift = 0
        rx: list[int] = []
        acks: list[int] = []
        ack_master_oe: list[bool] = []
        rises: list[int] = []
        falls: list[int] = []
        ack_low = 0
        pending_byte = 0
        tx_id = -1
        start_ns = 0
        while True:
            await FallingEdge(dut.clk)
            scl_oe = int(dut.scl_oe.value)
            sda_oe = int(dut.sda_oe.value)
            scl = 0 if scl_oe else 1
            sda = 0 if (sda_oe or ack_low) else 1
            dut.sda_in.value = sda
            t = sim_ns()
            if sda_oe and sda != 0:
                self.master_drove_high += 1

            # ---- SCL edges (sampled while a transaction is active) ----
            if started:
                if prev_scl == 0 and scl == 1:
                    rises.append(t)
                    if bit_i < 8:
                        shift = ((shift << 1) | sda) & 0xFF
                        bit_i += 1
                    else:  # 9th clock: ACK bit
                        acks.append(sda)
                        ack_master_oe.append(sda_oe == 0)
                        bit_i = 9
                elif prev_scl == 1 and scl == 0:
                    falls.append(t)
                    if bit_i == 8:
                        # 8 data bits done: decide whether to pull SDA low for the ACK clock
                        pending_byte = shift & 0xFF
                        allow = bool(self.ack_fn(tx_id, len(rx), pending_byte, list(rx)))
                        ack_low = 1 if allow else 0
                    elif bit_i == 9:
                        rx.append(pending_byte)
                        shift = 0
                        bit_i = 0
                        ack_low = 0

            # ---- START / STOP conditions (SDA edge while SCL is high) ----
            if prev_scl == 1 and scl == 1:
                if prev_sda == 1 and sda == 0 and not started:
                    started = True
                    bit_i = 0
                    shift = 0
                    rx = []
                    acks = []
                    ack_master_oe = []
                    rises = []
                    falls = []
                    ack_low = 0
                    tx_id = self.tx_count
                    self.tx_count += 1
                    start_ns = t
                    self.events.append(("START", t, tx_id))
                elif prev_sda == 0 and sda == 1 and started:
                    started = False
                    self.events.append(("STOP", t, tx_id))
                    self.transactions.append({
                        "id": tx_id,
                        "bytes": list(rx),
                        "acks": list(acks),
                        "ack_master_released": list(ack_master_oe),
                        "rises": list(rises),
                        "falls": list(falls),
                        "start_ns": start_ns,
                        "stop_ns": t,
                    })
            prev_scl = scl
            prev_sda = sda


def scl_metrics(tx: dict):
    """Extract the 36 bit clocks from a recorded transaction.

    Raw pin-level events of one SCCB write:
      rises: 36 data/ACK bit clocks + 1 SCL rise that sets up the STOP condition
      falls: 1 SCL fall belonging to START + 36 bit-clock falls
    Returns (bit_rises, periods(35), highs(36), lows_between_bits(35)).
    """
    rises = tx["rises"]
    falls = tx["falls"]
    bit_rises = rises[:36]
    bit_falls = falls[1:37]
    periods = [b - a for a, b in zip(bit_rises, bit_rises[1:])]
    highs = [f - r for r, f in zip(bit_rises, bit_falls)]
    lows = [r - f for f, r in zip(bit_falls[:-1], bit_rises[1:])]
    return bit_rises, periods, highs, lows


class Checker:
    """Prints one `CHECK <name> PASS/FAIL` line per verification point."""

    def __init__(self, log):
        self.log = log
        self.failed: list[str] = []
        self.n_pass = 0

    def __call__(self, name: str, cond, detail="") -> bool:
        ok = bool(cond)
        if ok:
            self.n_pass += 1
            self.log.info(f"CHECK {name} PASS")
        else:
            self.failed.append(name)
            self.log.error(f"CHECK {name} FAIL {detail}")
        return ok

    def finish(self):
        if self.failed:
            raise AssertionError(f"{len(self.failed)} CHECK(s) FAILED: {', '.join(self.failed)}")
        self.log.info(f"ALL {self.n_pass} CHECKS PASSED")
