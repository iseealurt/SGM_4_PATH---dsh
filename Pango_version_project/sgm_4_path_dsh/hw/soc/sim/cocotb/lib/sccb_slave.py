"""SCCB / I2C-style slave model (open-drain, MSB-first, ACK on 9th SCL).

Two layers:

* ``SccbSlaveModel`` -- pure Python, event driven, no cocotb dependency.
  Feed it the *resolved bus levels* (``scl_line``, ``sda_line``; 1 = released/
  high, 0 = driven low) whenever they change, via ``set_lines(scl, sda)``.
  It detects START (SDA falling while SCL high), STOP (SDA rising while SCL
  high), samples data on SCL rising edges MSB-first, drives ACK low from the
  falling edge after the 8th bit through the 9th SCL high, then releases.
  ``model.drive_low`` tells the board what the slave must do to SDA.

* ``SccbSlave`` -- cocotb wrapper: watches the ``scl``/``sda`` line signals and
  drives a ``drive_low`` signal (the slave's open-drain pull-down enable), e.g.

      assign sda_line = (sda_oe | slave_sda_low) ? 1'b0 : 1'b1;
      assign scl_line = scl_oe ? 1'b0 : 1'b1;          // soc_sccb_wr has no stretch

      slave = SccbSlave(dut.scl_line, dut.sda_line, dut.slave_sda_low,
                        addr=0x3C, ack=True)
      cocotb.start_soon(slave.run())
      ...
      assert slave.writes[0] == (0x3103, 0x11)

  If the DUT only exposes output enables, add those two-line assigns to a tiny
  top-level wrapper (see lib/README.md).  ``SccbSlave.attach(dut, "scl", "sda",
  "slave_sda_low")`` is a shortcut for attribute-name access.

ACK / NACK injection
--------------------
* ``ack=False`` (or ``slave.ack = False`` at run time): NACK every byte.
* ``nack_bytes = {0}``: NACK byte index 0 (address byte) of every transaction.
* ``nack_txns = {3}`` or ``slave.nack_next(n=1)``: NACK all bytes of selected
  upcoming transactions (use for retry/error-path tests).
* ``ack_fn = lambda txn_idx, byte_idx, byte: bool``: full custom control;
  called once per byte when its 8th bit has been sampled (byte index counts
  from the address byte in each START..STOP/START transaction).
* ``addr`` (7-bit, default 0x3C -> write address byte 0x78): the address byte
  is only ACKed if ``(byte & 0xFE) == (addr << 1)``.

Recorded state (after STOP or the next START, and also live per byte):
* ``transactions``: list of SccbTransaction(bytes=[...], acks=[...],
  stopped=bool, start_time_ns, end_time_ns) -- ``acks[i]`` is what the slave
  *decided* for byte i (True=ACK driven).
* ``ack_mismatches``: number of 9th clocks where the observed SDA level did
  not match the ACK decision (useful to catch bus contention).
* ``writes``: fully-ACKed 4-byte write transactions parsed as
  ``(register16, data8)`` (OV5640 SCCB: 0x78, addr_hi, addr_lo, data).
  ``attempted_writes``: same, including NACKed transactions.
* ``scl_rise_times_ns`` / ``scl_periods_ns``: SCL period measurement.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Callable, Iterable, Optional

import cocotb
from cocotb.triggers import First
from cocotb.utils import get_sim_time

__all__ = ["SccbTransaction", "SccbSlaveModel", "SccbSlave"]


@dataclass
class SccbTransaction:
    start_time_ns: float = 0.0
    end_time_ns: float = 0.0
    bytes: list[int] = field(default_factory=list)
    acks: list[bool] = field(default_factory=list)       # slave decisions per byte
    stopped: bool = False
    repeated_start: bool = False

    @property
    def addr_byte(self) -> Optional[int]:
        return self.bytes[0] if self.bytes else None

    @property
    def write_addr(self) -> Optional[int]:
        b = self.addr_byte
        return None if b is None else (b >> 1)

    @property
    def is_read(self) -> bool:
        return bool(self.bytes) and bool(self.bytes[0] & 1)

    def all_acked(self) -> bool:
        return bool(self.acks) and all(self.acks)

    def __repr__(self) -> str:
        return (f"SccbTransaction(bytes={[f'{b:02x}' for b in self.bytes]}, "
                f"acks={self.acks}, stopped={self.stopped})")


class SccbSlaveModel:
    """Open-drain SCCB slave state machine (pure Python)."""

    def __init__(self, addr: int = 0x3C, ack: bool = True):
        self.addr = int(addr) & 0x7F
        self.ack = bool(ack)
        self.nack_bytes: set[int] = set()
        self.nack_txns: set[int] = set()
        self._nack_range: tuple[int, int] = (0, 0)
        self.ack_fn: Optional[Callable[[int, int, int], bool]] = None
        self.ack_addr_check = True

        self.scl: Optional[int] = None
        self.sda: Optional[int] = None
        self.drive_low: bool = False
        self.in_transaction: bool = False

        self.transactions: list[SccbTransaction] = []
        self.writes: list[tuple[int, int]] = []
        self.attempted_writes: list[tuple[int, int]] = []
        self.ack_mismatches: int = 0
        self.scl_rise_times_ns: list[float] = []
        self.scl_periods_ns: list[float] = []
        self._last_scl_rise: Optional[float] = None

        # current transaction bit engine
        self._cur: Optional[SccbTransaction] = None
        self._txn_idx = 0
        self._byte_idx = 0
        self._bit_pos = 0            # 0..7 data bits sampled; 8 = after 8 bits (ACK pending); 9 = ACK sampled
        self._cur_byte = 0
        self._pending_ack = False
        self._addr_ok = False

    # ------------------------------------------------------------------ API
    def nack_next(self, n: int = 1) -> None:
        """NACK all bytes of the next ``n`` transactions (not one in progress)."""
        start = len(self.transactions) + (1 if self._cur is not None else 0)
        self._nack_range = (start, start + int(n))

    def clear_records(self) -> None:
        self.transactions.clear()
        self.writes.clear()
        self.attempted_writes.clear()
        self.scl_rise_times_ns.clear()
        self.scl_periods_ns.clear()
        self._last_scl_rise = None

    # ------------------------------------------------------------- helpers
    def _decide_ack(self, txn_idx: int, byte_idx: int, byte: int) -> bool:
        if not self.ack:
            return False
        if txn_idx in self.nack_txns:
            return False
        if byte_idx in self.nack_bytes:
            return False
        if self._nack_range[0] <= txn_idx < self._nack_range[1]:
            return False
        if self.ack_fn is not None:
            return bool(self.ack_fn(txn_idx, byte_idx, byte))
        if byte_idx == 0:
            if self.ack_addr_check:
                return (byte & 0xFE) == ((self.addr << 1) & 0xFE)
            return True
        return self._addr_ok

    def _finalize(self, time_ns: float, stopped: bool, repeated_start: bool = False) -> None:
        cur = self._cur
        if cur is None:
            return
        cur.end_time_ns = float(time_ns)
        cur.stopped = bool(stopped)
        cur.repeated_start = bool(repeated_start)
        self.transactions.append(cur)
        if (len(cur.bytes) == 4 and not cur.is_read
                and cur.bytes[0] == ((self.addr << 1) & 0xFE)
                and cur.bytes[0] == ((self.addr << 1) & 0xFF)):
            w = ((cur.bytes[1] << 8) | cur.bytes[2], cur.bytes[3])
            self.attempted_writes.append(w)
            if cur.all_acked():
                self.writes.append(w)
        self._cur = None
        self.in_transaction = False
        self.drive_low = False
        self._bit_pos = 0
        self._cur_byte = 0
        self._pending_ack = False
        self._byte_idx = 0

    def _on_start(self, time_ns: float) -> None:
        if self._cur is not None:
            self._finalize(time_ns, stopped=False, repeated_start=True)
        # index of the new transaction = number of finalized transactions
        self._txn_idx = self._next_txn_idx()
        self._cur = SccbTransaction(start_time_ns=float(time_ns))
        self.in_transaction = True
        self._byte_idx = 0
        self._bit_pos = 0
        self._cur_byte = 0
        self._pending_ack = False
        self._addr_ok = False

    def _next_txn_idx(self) -> int:
        # index that the next finalized transaction will get
        return len(self.transactions)

    def _on_stop(self, time_ns: float) -> None:
        if self._cur is not None:
            self._finalize(time_ns, stopped=True)

    def _on_scl_rise(self, sda: int, time_ns: float) -> None:
        if self._last_scl_rise is not None:
            self.scl_periods_ns.append(float(time_ns) - self._last_scl_rise)
        self._last_scl_rise = float(time_ns)
        self.scl_rise_times_ns.append(float(time_ns))
        if not self.in_transaction:
            return
        if self._bit_pos < 8:
            self._cur_byte = ((self._cur_byte << 1) | (sda & 1)) & 0xFF
            self._bit_pos += 1
            if self._bit_pos == 8:
                self._pending_ack = self._decide_ack(self._txn_idx, self._byte_idx, self._cur_byte)
        elif self._bit_pos == 8:
            # 9th clock: sample ACK slot
            expected = 0 if self._pending_ack else 1
            if (sda & 1) != expected:
                self.ack_mismatches += 1
            self._cur.bytes.append(self._cur_byte)
            self._cur.acks.append(self._pending_ack)
            if self._byte_idx == 0:
                self._addr_ok = self._pending_ack
            self._bit_pos = 9
        else:
            # unexpected extra clock while ACK slot already sampled: ignore
            pass

    def _on_scl_fall(self) -> None:
        if not self.in_transaction:
            return
        if self._bit_pos == 8:
            # after the 8th data bit: drive ACK low through the 9th clock
            self.drive_low = bool(self._pending_ack)
        elif self._bit_pos == 9:
            # after the 9th clock: release ACK and start next byte
            self.drive_low = False
            self._bit_pos = 0
            self._cur_byte = 0
            self._byte_idx += 1

    # --------------------------------------------------------------- update
    def set_lines(self, scl: int, sda: int, time_ns: float = 0.0) -> bool:
        """Feed resolved bus levels.  Returns True if ``drive_low`` changed."""
        scl = 1 if int(scl) else 0
        sda = 1 if int(sda) else 0
        if self.scl is None or self.sda is None:
            self.scl, self.sda = scl, sda
            return False
        old_scl, old_sda = self.scl, self.sda
        if scl == old_scl and sda == old_sda:
            return False
        was_low = self.drive_low
        # START / STOP are SDA transitions while SCL is high both before & after
        if old_scl == 1 and scl == 1 and sda != old_sda:
            if old_sda == 1 and sda == 0:
                self._on_start(time_ns)
            elif old_sda == 0 and sda == 1:
                self._on_stop(time_ns)
        # SCL edges (use the new SDA level)
        if old_scl == 0 and scl == 1:
            self._on_scl_rise(sda, time_ns)
        elif old_scl == 1 and scl == 0:
            self._on_scl_fall()
        self.scl, self.sda = scl, sda
        return self.drive_low != was_low

    # --------------------------------------------------------------- extras
    def scl_frequency_hz(self) -> Optional[float]:
        """SCL frequency from the median rise-to-rise period (robust to gaps)."""
        if not self.scl_periods_ns:
            return None
        sp = sorted(self.scl_periods_ns)
        mid = len(sp) // 2
        median = sp[mid] if len(sp) % 2 else 0.5 * (sp[mid - 1] + sp[mid])
        return 1e9 / median

    @property
    def txn_count(self) -> int:
        return len(self.transactions)


class SccbSlave:
    """cocotb adapter: watch scl/sda line signals, drive the slave pull-down."""

    def __init__(self, scl, sda, drive_low, *, addr: int = 0x3C, ack: bool = True,
                 model: Optional[SccbSlaveModel] = None):
        """
        scl, sda      : cocotb signals carrying the *resolved* bus levels
                        (1 = released/high, 0 = driven low).
        drive_low     : cocotb signal the TB lets us drive: 1 = slave pulls SDA low.
        """
        self._scl = scl
        self._sda = sda
        self._drive = drive_low
        self.model = model if model is not None else SccbSlaveModel(addr=addr, ack=ack)
        self._task = None

    @classmethod
    def attach(cls, dut, scl: str = "scl_line", sda: str = "sda_line",
               drive_low: str = "slave_sda_low", **kwargs) -> "SccbSlave":
        return cls(getattr(dut, scl), getattr(dut, sda), getattr(dut, drive_low), **kwargs)

    # convenience forwarding to the model
    @property
    def writes(self):
        return self.model.writes

    @property
    def transactions(self):
        return self.model.transactions

    @property
    def scl_periods_ns(self):
        return self.model.scl_periods_ns

    def _write_drive(self, low: bool) -> None:
        self._drive.value = 1 if low else 0

    def start(self):
        self._task = cocotb.start_soon(self.run())
        return self._task

    async def run(self) -> None:
        self._write_drive(False)
        self.model.set_lines(int(self._scl.value), int(self._sda.value),
                             float(get_sim_time(unit="ns")))
        while True:
            # cocotb 2.1: signal.value_change (Edge() is deprecated)
            await First(self._scl.value_change, self._sda.value_change)
            now = float(get_sim_time(unit="ns"))
            self.model.set_lines(int(self._scl.value), int(self._sda.value), now)
            self._write_drive(self.model.drive_low)


if __name__ == "__main__":
    print("sccb_slave: run selftest.py for the model self-test")
