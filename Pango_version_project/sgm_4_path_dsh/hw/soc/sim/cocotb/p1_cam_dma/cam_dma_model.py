"""Local models for P1-03 soc_cam_dma (cocotb 2.1.0, iverilog 12.0).

Self-contained inside p1_cam_dma/ (no cocotb/lib dependency):
  * EntryFifo   : behavioural 264-bit entry FIFO read side (combinational rdata,
                  rempty flag, advances on rpop && !rempty at RisingEdge(clk))
  * AxiWriteRam : lightweight AXI4 write-only memory slave, 256-bit data,
                  30-bit address, 8-bit ID.  Handles AW/W/B with valid/ready
                  handshakes (registered ready/bvalid driven after the clock
                  edge, sampled by the DUT at the next edge), checks AW fields,
                  WSTRB/WLAST, AW/W payload stability under backpressure,
                  per-burst response injection (BRESP) and byte->word memory.
  * AllocModel  : models the soc_frame_mgr slot-ownership handshake on
                  alloc_req/alloc_ok/cur_seq/cur_slot + ev_good/ev_bad/ev_starve:
                    FREE --(alloc_req && alloc_ok)--> FILL
                    FILL --(ev_good)--> READY
                    FILL --(ev_bad, cur_slot of the pulse)--> FREE
                  READY slots are not allocatable until the test "releases"
                  them (stand-in for display consumption / eviction).

Entry format (from soc_dvp_capture.sv / soc_cam_dma.sv):
  SOF  tag=0x01, data[15:0] = seq, data[1:0] = slot = seq[1:0] (RTL uses rdata[1:0])
  DATA tag=0x00, 256-bit beat
  EOF  tag=0x02, data[19:0]=pix, [35:20]=lines, [51:36]=beats, [59:52]=flags
"""

from __future__ import annotations

from collections import deque

import cocotb
from cocotb.triggers import RisingEdge, FallingEdge
from cocotb.utils import get_sim_time

MASK256 = (1 << 256) - 1
AXI_ID = 0x62          # camera-2 AXI ID used by soc_top.sv (CAM_BASE=0x40_0000 in run.py)


def sim_ns() -> int:
    return int(get_sim_time(unit="ns"))


def _bit(sig, default=0) -> int:
    """Tolerant 1-bit read: unresolved (X/Z, e.g. at time 0 before reset) -> default."""
    try:
        v = int(sig.value)
    except (ValueError, TypeError):
        return default
    return 1 if v else 0


def mk_sof(seq):
    return (0x01 << 256) | (seq & 0xFFFF)


def mk_eof(pix=307200, lines=480, beats=19200, flags=0):
    return (
        (0x02 << 256)
        | ((flags & 0xFF) << 52)
        | ((beats & 0xFFFF) << 36)
        | ((lines & 0xFFFF) << 20)
        | (pix & 0xFFFFF)
    )


def build_frame(seq, beats, pix=307200, lines=480, eof_beats=19200, flags=0):
    """SOF(seq) + data beats + EOF marker with the given reported fields."""
    return [mk_sof(seq)] + [b & MASK256 for b in beats] + [mk_eof(pix, lines, eof_beats, flags)]


class Checker:
    """Prints one `CHECK <name> PASS/FAIL` line per verification point."""

    def __init__(self, log):
        self.log = log
        self.failed = []
        self.n_pass = 0

    def __call__(self, name, cond, detail=""):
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


class EntryFifo:
    """Behavioural read side of the capture FIFO (264-bit entries)."""

    def __init__(self, dut):
        self.dut = dut
        self.q: deque[int] = deque()
        self.pops = 0
        self._last_rempty = None

    def load(self, entries):
        self.q.extend(int(e) & ((1 << 264) - 1) for e in entries)
        self._drive()

    def clear(self):
        self.q.clear()
        self._drive()

    def _drive(self):
        dut = self.dut
        if self.q:
            dut.rdata.value = self.q[0]
            if self._last_rempty != 0:
                dut.rempty.value = 0
                self._last_rempty = 0
        else:
            dut.rdata.value = 0
            if self._last_rempty != 1:
                dut.rempty.value = 1
                self._last_rempty = 1

    async def run(self):
        dut = self.dut
        self._drive()
        while True:
            await RisingEdge(dut.clk)
            if _bit(dut.rpop, 0) == 1 and _bit(dut.rempty, 1) == 0:
                self.q.popleft()
                self.pops += 1
                self._drive()


class AxiWriteRam:
    """AXI4 write slave with 256-bit data, 30-bit address, 8-bit ID."""

    def __init__(self, dut, expect_id=0x61):
        self.dut = dut
        self.expect_id = expect_id
        self.mem: dict[int, int] = {}          # word address (byte address >> 5) -> 256-bit data
        self.bursts: list[dict] = []           # one entry per accepted AW, filled as W/B complete
        self.viol: list[str] = []              # AW/W field violations
        self.protocol_errors: list[str] = []   # valid/payload stability etc.
        self.n_aw = 0
        self.n_w = 0
        self.n_b = 0
        self.n_wlast = 0
        self.n_bad_bresp = 0
        self.aw_stall_cycles = 0
        self.w_stall_cycles = 0
        self.b_events: list[tuple] = []        # (ns, bresp, bid)
        self.inject_bresp: dict[int, int] = {}  # burst index (AW order) -> 2-bit BRESP
        self.awready_fn = None                 # optional callable(cycle)->bool
        self.wready_fn = None                  # optional callable(cycle, wcnt)->bool
        self._cycle = 0
        self._active = None
        self._b_pending = None
        self._awready = 0
        self._wready = 0
        self._bvalid = 0
        self._bresp = 0
        self._bid = 0
        self._aw_stall = None
        self._w_stall = None
        self._drv = {"awready": None, "wready": None, "bvalid": None, "bresp": None, "bid": None}

    def _drive(self):
        dut = self.dut
        for name, val in (("awready", self._awready), ("wready", self._wready), ("bvalid", self._bvalid),
                          ("bresp", self._bresp), ("bid", self._bid)):
            if self._drv[name] != val:
                getattr(dut, f"m_axi_{name}").value = val
                self._drv[name] = val

    async def run(self):
        dut = self.dut
        self._drive()
        while True:
            await RisingEdge(dut.clk)
            self._cycle += 1
            cyc = self._cycle
            t = sim_ns()
            awvalid = _bit(dut.m_axi_awvalid, 0)
            wvalid = _bit(dut.m_axi_wvalid, 0)
            bready = _bit(dut.m_axi_bready, 0)

            # ---- stalled-channel payload stability (previous cycle) ----
            aw_payload = None
            if awvalid:
                aw_payload = (int(dut.m_axi_awid.value), int(dut.m_axi_awaddr.value), int(dut.m_axi_awlen.value),
                              int(dut.m_axi_awsize.value), int(dut.m_axi_awburst.value))
            if self._aw_stall is not None:
                if not awvalid or aw_payload != self._aw_stall:
                    self.protocol_errors.append(
                        f"cycle {cyc}: AW changed/dropped while awvalid&&!awready: was {self._aw_stall}, now valid={awvalid} {aw_payload}")
                self._aw_stall = None
            w_payload = None
            if wvalid:
                w_payload = (int(dut.m_axi_wdata.value), int(dut.m_axi_wstrb.value), int(dut.m_axi_wlast.value))
            if self._w_stall is not None:
                if not wvalid or w_payload != self._w_stall:
                    self.protocol_errors.append(
                        f"cycle {cyc}: W payload changed/dropped while wvalid&&!wready (was last={self._w_stall[2]}, now valid={wvalid})")
                self._w_stall = None

            # ---- B handshake ----
            if self._bvalid and bready:
                b = self._b_pending
                b["bresp"] = self._bresp
                b["bid"] = self._bid
                b["b_ok"] = (self._bresp == 0)
                b["nbeats"] = b["wcnt"]
                b["b_ns"] = t
                self.n_b += 1
                if self._bresp != 0:
                    self.n_bad_bresp += 1
                self.b_events.append((t, self._bresp, self._bid))
                self._bvalid = 0
                self._b_pending = None
                self._active = None

            # ---- AW handshake ----
            if awvalid and self._awready and aw_payload is not None:
                if self._active is not None:
                    self.protocol_errors.append(f"cycle {cyc}: AW accepted while previous burst still active")
                awid, awaddr, awlen, awsize, awburst = aw_payload
                idx = self.n_aw
                b = {
                    "idx": idx, "awid": awid, "addr": awaddr, "len": awlen, "size": awsize,
                    "burst": awburst, "wcnt": 0, "bresp": None, "b_ok": None, "nbeats": 0,
                    "aw_ns": t, "b_ns": None, "strb_bad": 0, "wlast_bad": 0,
                    "bresp_inject": self.inject_bresp.get(idx, 0),
                }
                if awlen != 7:
                    self.viol.append(f"burst {idx}: AWLEN={awlen} != 7")
                if awsize != 5:
                    self.viol.append(f"burst {idx}: AWSIZE={awsize} != 5")
                if awburst != 1:
                    self.viol.append(f"burst {idx}: AWBURST={awburst} != INCR(1)")
                if awid != self.expect_id:
                    self.viol.append(f"burst {idx}: AWID={awid:#x} != {self.expect_id:#x}")
                if awaddr & 31:
                    self.viol.append(f"burst {idx}: AWADDR={awaddr:#x} not 32B aligned")
                self.bursts.append(b)
                self._active = b
                self.n_aw += 1
                aw_payload = None

            # ---- W handshake ----
            if wvalid and self._wready and w_payload is not None:
                b = self._active
                if b is None:
                    self.protocol_errors.append(f"cycle {cyc}: W beat without active AW burst")
                else:
                    wdata, wstrb, wlast = w_payload
                    if wstrb != 0xFFFFFFFF:
                        b["strb_bad"] += 1
                    exp_last = 1 if b["wcnt"] == b["len"] else 0
                    if wlast != exp_last:
                        b["wlast_bad"] += 1
                    self.mem[(b["addr"] >> 5) + b["wcnt"]] = wdata
                    b["wcnt"] += 1
                    self.n_w += 1
                    if wlast:
                        self.n_wlast += 1
                        b["done"] = True
                        self._bvalid = 1
                        self._bresp = b["bresp_inject"]
                        self._bid = b["awid"]
                        self._b_pending = b
                w_payload = None
            elif wvalid and not self._wready and w_payload is not None:
                self._w_stall = w_payload
                self.w_stall_cycles += 1
            if awvalid and not self._awready and aw_payload is not None:
                self._aw_stall = aw_payload
                self.aw_stall_cycles += 1

            # ---- outputs for the next rising edge ----
            can_aw = (self._active is None) and (self._bvalid == 0)
            if can_aw and self.awready_fn is not None:
                can_aw = bool(self.awready_fn(cyc))
            self._awready = 1 if can_aw else 0
            can_w = (self._active is not None) and (self._bvalid == 0) and (not self._active.get("done", False))
            if can_w and self.wready_fn is not None:
                can_w = bool(self.wready_fn(cyc, self._active["wcnt"]))
            self._wready = 1 if can_w else 0
            self._drive()


class AllocModel:
    """soc_frame_mgr slot-ownership model for the camera DMA alloc handshake."""

    def __init__(self, dut):
        self.dut = dut
        self.state = ["FREE", "FREE", "FREE", "FREE"]
        self.force_deny = False
        self.requests: list[dict] = []
        self.events: list[dict] = []
        self.counts = {"good": 0, "bad": 0, "starve": 0}
        self._prev_req = False
        self._alloc_ok = None

    def release(self, slot):
        """Simulate the consumer releasing a READY slot back to FREE."""
        self.state[slot] = "FREE"

    def total_events(self):
        return len(self.events)

    def _drive_ok(self, ok):
        if self._alloc_ok != ok:
            self.dut.alloc_ok.value = ok
            self._alloc_ok = ok

    async def run(self):
        dut = self.dut
        while True:
            await RisingEdge(dut.clk)
            t = sim_ns()
            # event pulses are sampled as pre-edge values (1-cycle pulses)
            if _bit(dut.ev_good, 0) == 1:
                slot = int(dut.slot.value)
                seq = int(dut.frame_seq.value)
                self.state[slot] = "READY"
                self.counts["good"] += 1
                self.events.append({"kind": "good", "seq": seq, "slot": slot, "ns": t, "cur_seq": int(dut.cur_seq.value), "cur_slot": int(dut.cur_slot.value)})
            if _bit(dut.ev_bad, 0) == 1:
                slot = int(dut.cur_slot.value)
                seq = int(dut.cur_seq.value)
                if 0 <= slot < 4 and self.state[slot] == "FILL":
                    self.state[slot] = "FREE"
                self.counts["bad"] += 1
                self.events.append({"kind": "bad", "seq": seq, "slot": slot, "ns": t})
            if _bit(dut.ev_starve, 0) == 1:
                slot = int(dut.cur_slot.value)
                seq = int(dut.cur_seq.value)
                self.counts["starve"] += 1
                self.events.append({"kind": "starve", "seq": seq, "slot": slot, "ns": t})
            await FallingEdge(dut.clk)
            req = _bit(dut.alloc_req, 0)
            slot = int(dut.cur_slot.value)
            seq = int(dut.cur_seq.value)
            ok = 1 if (req and not self.force_deny and self.state[slot] == "FREE") else 0
            self._drive_ok(ok)
            if req and not self._prev_req:
                self.requests.append({"seq": seq, "slot": slot, "granted": bool(ok), "ns": sim_ns()})
                if ok:
                    self.state[slot] = "FILL"
            self._prev_req = bool(req)
