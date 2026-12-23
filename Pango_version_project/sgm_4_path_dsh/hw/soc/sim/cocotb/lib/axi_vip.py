"""AXI4 / AXI-Lite VIP factories for cocotb tests (cocotbext-axi 0.1.28).

Verified in this repo for **256-bit data / 32-bit strobe / 30-bit address /
8-bit ID AXI4** under cocotb 2.1.0 + Icarus 12.0 (see p0_smoke/run.log):
cocotbext-axi's bus/width handling is parameterised, so the stock ``AxiRam``
and ``AxiMaster`` work unchanged at 256 bits.  No fallback memory model is
needed; ``p0_smoke`` proves both directions.

Factories (all return the cocotbext-axi object; reset is active-low by default
because SoC reset nets are ``rst_n``):

    from axi_vip import attach_axi_ram, attach_axi_master, attach_axil_master
    ram  = attach_axi_ram(dut, dut.clk, "m_axi", reset=dut.rst_n)      # DUT is master
    host = attach_axi_master(dut, dut.clk, "s_axi", reset=dut.rst_n)   # DUT is slave
    axil = attach_axil_master(dut, dut.clk, "s_axil", reset=dut.rst_n) # DUT is AXI-Lite slave

    await host.write(0x100, bytes(64))                # 256-bit beats, big-endian bytes
    data = await host.read(0x100, 64)                 # bytearray(64)
    await axil.write(0x00, (0xDEADBEEF).to_bytes(4, 'little'))
    u32  = int.from_bytes(await axil.read(0x00, 4), 'little')

    # memory attached to a DUT master port (AxiRam): byte-addressed memory
    raw = ram.read(0x0010_0000, 256)                  # 8 beats starting at PSEUDO slot 1
    ram.write(0x0084_B000, mask_bytes)                # preload CORR_L mask plane
    ram.hexdump(...) exists too; see AxiRam API (read/write/read_dword/...).

``AxiRam`` handles INCR/WRAP/FIXED, WSTRB byte enables, 4 KiB checks, ID echo
and OKAY responses, and logs each burst.  It asserts on illegal burst params
(0 < 2**awsize <= 32 bytes, 4 KiB boundary) -- useful as a protocol checker.
It has no error injection/back-pressure; tests that need SLVERR/DECERR or
random ready must add their own slave BFM or wrap the signals.

Explicit wiring: if DUT ports don't follow the ``<prefix>_awid`` convention,
pass ``mapping={canonical_signal_name: dut_attribute_name, ...}`` to any
factory, e.g. ``make_axi_bus(dut, mapping={"awid": "aw_id", "awaddr": "aw_addr", ...})``
(canonical channel names: awid awaddr awlen awsize awburst awvalid awready,
wdata wstrb wlast wvalid wready, bid bresp bvalid bready, arid araddr arlen
arsize arburst arvalid arready, rid rdata rresp rlast rvalid rready).

``AxiMonitor`` is a small passive protocol monitor that records bursts
(addr/len/size/burst/id, W data+WSTRB, B/R resp) and flags simple protocol
violations; attach it alongside AxiRam when a test wants per-burst logs:

    mon = AxiMonitor(dut, dut.clk, "m_axi")
    cocotb.start_soon(mon.run())
    ...
    assert len(mon.write_bursts) == 2400
    for b in mon.write_bursts: assert b["len"] == 7 and b["size"] == 5
"""

from __future__ import annotations

from typing import Optional

import cocotb
from cocotb.triggers import RisingEdge
from cocotbext.axi import (AxiBus, AxiLiteBus, AxiLiteMaster, AxiLiteRam, AxiMaster, AxiRam)

__all__ = [
    "AXI_DEFAULT_ADDR_WIDTH", "AXI_DEFAULT_DATA_WIDTH", "COCOTBEXT_AXI_TESTED_VERSION",
    "make_axi_bus", "attach_axi_ram", "attach_axi_master", "attach_axil_master",
    "attach_axil_ram", "AxiMonitor",
]

COCOTBEXT_AXI_TESTED_VERSION = "0.1.28"
AXI_DEFAULT_ADDR_WIDTH = 30
AXI_DEFAULT_DATA_WIDTH = 256

_AXI_MAPPING_KEYS = (
    "awid", "awaddr", "awlen", "awsize", "awburst", "awvalid", "awready",
    "wdata", "wstrb", "wlast", "wvalid", "wready",
    "bid", "bresp", "bvalid", "bready",
    "arid", "araddr", "arlen", "arsize", "arburst", "arvalid", "arready",
    "rid", "rdata", "rresp", "rlast", "rvalid", "rready",
)
_AXIL_MAPPING_KEYS = ("awaddr", "awvalid", "awready", "wdata", "wstrb", "wvalid",
                      "wready", "bresp", "bvalid", "bready", "araddr", "arvalid",
                      "arready", "rdata", "rresp", "rvalid", "rready")


class _MappedEntity:
    """Proxy exposing DUT signals under canonical bus names for from_prefix('')."""

    def __init__(self, entity, mapping: dict):
        object.__setattr__(self, "_entity", entity)
        object.__setattr__(self, "_mapping", dict(mapping))
        bad = [k for k in mapping if not hasattr(entity, mapping[k])]
        if bad:
            raise AttributeError(f"mapping refers to missing DUT signals: {bad}")

    def __getattr__(self, name):
        mapping = object.__getattribute__(self, "_mapping")
        if name in mapping:
            return getattr(object.__getattribute__(self, "_entity"), mapping[name])
        if name in ("_name", "_log"):
            return getattr(object.__getattribute__(self, "_entity"), name)
        raise AttributeError(name)

    def __dir__(self):
        mapping = object.__getattribute__(self, "_mapping")
        return sorted(set(list(mapping.keys()) + ["_name", "_log"]))

    def __setattr__(self, name, value):
        raise AttributeError("_MappedEntity is read-only (signal handles are forwarded)")


def make_axi_bus(dut, prefix: Optional[str] = "m_axi", mapping: Optional[dict] = None,
                 *, kind: str = "axi"):
    """Create an AxiBus (or AxiLiteBus) from a DUT.

    * default: ``AxiBus.from_prefix(dut, prefix)`` -> expects ``<prefix>_awid`` etc.
      Use ``prefix=""`` when DUT ports are canonical names without a prefix.
    * ``mapping``: explicit wiring ``{canonical: dut_attribute_name}`` overrides
      the prefix convention (see module docstring for key names).
    """
    if mapping is not None:
        keys = _AXI_MAPPING_KEYS if kind == "axi" else _AXIL_MAPPING_KEYS
        clean = {k: v for k, v in mapping.items() if k in keys}
        unknown = set(mapping) - set(clean)
        if unknown:
            raise ValueError(f"unknown canonical AXI names in mapping: {sorted(unknown)}")
        entity = _MappedEntity(dut, clean)
        bus_cls = AxiBus if kind == "axi" else AxiLiteBus
        return bus_cls.from_prefix(entity, "")
    bus_cls = AxiBus if kind == "axi" else AxiLiteBus
    return bus_cls.from_prefix(dut, prefix or "")


def attach_axi_ram(dut, clock, prefix: str = "m_axi", *, reset=None,
                   reset_active_level: bool = False, size: int = 1 << 30,
                   mem=None, mapping: Optional[dict] = None, monitor: bool = False,
                   **kwargs):
    """Attach cocotbext-axi ``AxiRam`` (256-bit capable) to a DUT AXI4 master port.

    ``size`` defaults to 1 GiB (covers the 30-bit address space / 1 GiB DDR);
    ``mem`` may be a shared ``MemoryInterface``/bytearray-like object.
    Returns the AxiRam; the created bus is available as ``ram.axi_bus``.
    With ``monitor=True`` also starts an :class:`AxiMonitor` on the same port
    (accessible as ``ram.axi_monitor``).
    """
    bus = make_axi_bus(dut, prefix, mapping, kind="axi")
    ram = AxiRam(bus, clock, reset=reset, reset_active_level=reset_active_level,
                 size=size, mem=mem, **kwargs)
    ram.axi_bus = bus
    if monitor:
        mon = AxiMonitor(dut, clock, prefix=prefix, mapping=mapping, reset=reset,
                         reset_active_level=reset_active_level)
        cocotb.start_soon(mon.run())
        ram.axi_monitor = mon
    return ram


def attach_axi_master(dut, clock, prefix: str = "s_axi", *, reset=None,
                      reset_active_level: bool = False, max_burst_len: int = 256,
                      mapping: Optional[dict] = None, **kwargs):
    """Attach cocotbext-axi ``AxiMaster`` to a DUT AXI4 slave port (DUT is slave)."""
    bus = make_axi_bus(dut, prefix, mapping, kind="axi")
    master = AxiMaster(bus, clock, reset=reset, reset_active_level=reset_active_level,
                       max_burst_len=max_burst_len, **kwargs)
    master.axi_bus = bus
    return master


def attach_axil_master(dut, clock, prefix: str = "s_axil", *, reset=None,
                       reset_active_level: bool = False, mapping: Optional[dict] = None,
                       **kwargs):
    """Attach cocotbext-axi ``AxiLiteMaster`` to a DUT AXI-Lite slave port."""
    bus = make_axi_bus(dut, prefix, mapping, kind="axil")
    master = AxiLiteMaster(bus, clock, reset=reset, reset_active_level=reset_active_level,
                           **kwargs)
    master.axi_bus = bus
    return master


def attach_axil_ram(dut, clock, prefix: str = "m_axil", *, reset=None,
                    reset_active_level: bool = False, size: int = 1 << 16,
                    mem=None, mapping: Optional[dict] = None, **kwargs):
    """Attach an ``AxiLiteRam`` to a DUT AXI-Lite master port (rarely needed)."""
    bus = make_axi_bus(dut, prefix, mapping, kind="axil")
    ram = AxiLiteRam(bus, clock, reset=reset, reset_active_level=reset_active_level,
                     size=size, mem=mem, **kwargs)
    ram.axi_bus = bus
    return ram


def _ival(sig):
    try:
        return int(sig.value)
    except ValueError:
        return None


class AxiMonitor:
    """Passive AXI4 monitor + light protocol checker (INCR, 256-bit friendly).

    Sample on every rising edge of ``clock``.  Records:

    * ``write_bursts``: list of dicts with keys
      ``id, addr, len, size, burst, beats`` (list of W data), ``strb`` (list),
      ``bid, bresp``; appended when the B response is seen.
    * ``read_bursts``: list of dicts with keys
      ``id, addr, len, size, burst, beats`` (list of R data), ``rid, rresp``;
      appended at RLAST.
    * ``aw_count`` / ``wbeat_count`` / ``ar_count`` / ``rbeat_count``
      / ``b_count`` and ``errors`` (list of strings).

    The monitor assumes in-order responses with one outstanding burst per
    direction (sufficient for the P1 module ports).
    """

    def __init__(self, dut, clock, prefix: str = "m_axi", *, mapping=None,
                 reset=None, reset_active_level: bool = False, data_width: int = 256,
                 addr_width: int = 30):
        self.bus = make_axi_bus(dut, prefix, mapping, kind="axi")
        self.clock = clock
        self.reset = reset
        self.reset_active_level = bool(reset_active_level)
        self.data_bytes = data_width // 8
        self.data_width = data_width
        self.addr_width = addr_width
        self.errors: list[str] = []
        self.write_bursts: list[dict] = []
        self.read_bursts: list[dict] = []
        self.aw_count = self.wbeat_count = self.b_count = 0
        self.ar_count = self.rbeat_count = 0
        self._aw_pending: list[dict] = []   # AW accepted, W not finished yet
        self._b_pending: list[dict] = []    # W finished, B not yet received
        self._w_beats: list[int] = []
        self._w_strbs: list[int] = []
        self._w_beat_idx = 0
        self._ar_pending: list[dict] = []
        self._r_beats: list[int] = []

    def reset_stats(self) -> None:
        self.errors.clear()
        self.write_bursts.clear()
        self.read_bursts.clear()
        self.aw_count = self.wbeat_count = self.b_count = 0
        self.ar_count = self.rbeat_count = 0
        self._aw_pending.clear(); self._b_pending.clear()
        self._w_beats.clear(); self._w_strbs.clear()
        self._w_beat_idx = 0
        self._ar_pending.clear(); self._r_beats.clear()

    def _err(self, msg: str) -> None:
        if len(self.errors) < 50:
            self.errors.append(msg)

    async def run(self) -> None:
        w = self.bus.write
        r = self.bus.read
        while True:
            await RisingEdge(self.clock)
            if self.reset is not None:
                rv = _ival(self.reset)
                if rv is None or (rv == 1) == self.reset_active_level:
                    self._aw_pending.clear(); self._b_pending.clear()
                    self._w_beats.clear(); self._w_strbs.clear()
                    self._w_beat_idx = 0; self._ar_pending.clear(); self._r_beats.clear()
                    continue
            awvalid, awready = _ival(w.aw.awvalid), _ival(w.aw.awready)
            wvalid, wready = _ival(w.w.wvalid), _ival(w.w.wready)
            bvalid = _ival(w.b.bvalid)
            arvalid, arready = _ival(r.ar.arvalid), _ival(r.ar.arready)
            rvalid = _ival(r.r.rvalid)
            # ---- AW
            if awvalid == 1 and awready == 1:
                aw = dict(id=_ival(w.aw.awid), addr=_ival(w.aw.awaddr),
                          len=_ival(w.aw.awlen), size=_ival(w.aw.awsize),
                          burst=_ival(w.aw.awburst))
                self.aw_count += 1
                if aw["burst"] != 1:
                    self._err(f"AW burst type {aw['burst']} != INCR at addr 0x{aw['addr']:x}")
                if aw["addr"] is not None and aw["size"] is not None and aw["len"] is not None:
                    nbytes = (1 << aw["size"]) * (aw["len"] + 1)
                    if nbytes > 4096 or ((aw["addr"] & 0xFFF) + nbytes) > 4096:
                        self._err(f"AW burst crosses 4KiB: addr=0x{aw['addr']:x} len={aw['len']} size={aw['size']}")
                self._aw_pending.append(aw)
            # ---- W
            if wvalid == 1 and wready == 1:
                data = _ival(w.w.wdata)
                strb = _ival(w.w.wstrb) if hasattr(w.w, "wstrb") else (1 << self.data_bytes) - 1
                last = _ival(w.w.wlast)
                self.wbeat_count += 1
                self._w_beats.append(data)
                self._w_strbs.append(strb)
                self._w_beat_idx += 1
                if last == 1:
                    if not self._aw_pending:
                        self._err("WLAST without pending AW")
                    else:
                        aw = self._aw_pending.pop(0)
                        if self._w_beat_idx != aw["len"] + 1:
                            self._err(f"W beats {self._w_beat_idx} != AWLEN+1 {aw['len'] + 1}")
                        aw["beats"] = list(self._w_beats)
                        aw["strb"] = list(self._w_strbs)
                        aw["bid"] = None
                        aw["bresp"] = None
                        self._b_pending.append(aw)  # wait for B, keep order
                    self._w_beats.clear(); self._w_strbs.clear(); self._w_beat_idx = 0
            # ---- B
            if bvalid == 1 and _ival(w.b.bready) == 1:
                self.b_count += 1
                if not self._b_pending:
                    self._err("B response without a completed W burst")
                else:
                    aw = self._b_pending.pop(0)
                    aw["bid"] = _ival(w.b.bid)
                    aw["bresp"] = _ival(w.b.bresp)
                    self.write_bursts.append(aw)
            # ---- AR
            if arvalid == 1 and arready == 1:
                ar = dict(id=_ival(r.ar.arid), addr=_ival(r.ar.araddr),
                          len=_ival(r.ar.arlen), size=_ival(r.ar.arsize),
                          burst=_ival(r.ar.arburst))
                self.ar_count += 1
                if ar["burst"] != 1:
                    self._err(f"AR burst type {ar['burst']} != INCR at addr 0x{ar['addr']:x}")
                self._ar_pending.append(ar)
            # ---- R
            if rvalid == 1 and _ival(r.r.rready) == 1:
                self.rbeat_count += 1
                self._r_beats.append(_ival(r.r.rdata))
                if _ival(r.r.rlast) == 1:
                    if not self._ar_pending:
                        self._err("RLAST without pending AR")
                    else:
                        ar = self._ar_pending.pop(0)
                        if len(self._r_beats) != ar["len"] + 1:
                            self._err(f"R beats {len(self._r_beats)} != ARLEN+1 {ar['len'] + 1}")
                        ar["beats"] = list(self._r_beats)
                        ar["rid"] = _ival(r.r.rid)
                        ar["rresp"] = _ival(r.r.rresp)
                        self.read_bursts.append(ar)
                    self._r_beats.clear()


if __name__ == "__main__":
    print("axi_vip: run p0_smoke (make p0) for the 256-bit cocotbext-axi smoke test")
