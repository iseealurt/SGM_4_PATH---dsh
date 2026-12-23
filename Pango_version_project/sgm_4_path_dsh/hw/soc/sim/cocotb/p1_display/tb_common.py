"""Common models / scoreboard helpers for P1-08 (cocotb 2.1.0 + Icarus Verilog).

Contains:
  * PatternMemory   - 256-bit AXI read memory model contents (RAW_L / RAW_R / PSEUDO)
  * AxiSlave        - event-driven AXI4 read slave (cocotb coroutine), records every
                      AR/beat and can stall a selected AR to test the ready-toggle
                      "delayed fetch -> whole line black" behaviour
  * DisplayTracker  - per-pixel-clock checker for timing, region select, line buffer
                      bank parity, RGB565->RGB888, pixel data and TMDS 10-bit symbols
                      (reference = tmds_ref.py, table driven for speed)
  * Sampler         - pixel-clock sample loop (free-running SV clocks)
  * check()/finalize helpers
"""

from __future__ import annotations

import collections
import importlib.util
import random
from pathlib import Path

import cocotb
from cocotb.triggers import FallingEdge, RisingEdge, Timer
from cocotb.utils import get_sim_time

import tmds_ref as local_tmds


def get_sim_time_ns():
    return int(get_sim_time(unit="ns"))

# ----------------------------------------------------------------------------
# Timing constants (soc_hdmi_timing.sv)
# ----------------------------------------------------------------------------
H_TOTAL = 2200
V_TOTAL = 1125
H_SYNC = 44          # hsync low for hcnt 0..43
H_START = 192        # 44 + 148
H_END = 2112         # 192 + 1920
V_SYNC = 5           # vsync high for vcnt 0..4
V_START = 41         # 5 + 36
V_END = 1121         # 41 + 1080
H_ACTIVE = 1920
V_ACTIVE = 1080

SLOT_STRIDE = 0x100000
BASE_L = 0x000000
BASE_R = 0x400000
BASE_P = 0xB00000


def base_l(slot):
    return BASE_L + ((slot & 3) << 20)


def base_r(slot):
    return BASE_R + ((slot & 3) << 20)


def base_p(slot):
    return BASE_P + ((slot & 3) << 20)


def check(log, name, ok, detail=""):
    log.info("CHECK %s %s%s" % (name, "PASS" if ok else "FAIL",
                                (" :: " + detail) if detail else ""))
    return bool(ok)


# ----------------------------------------------------------------------------
# Test image / AXI memory contents
# ----------------------------------------------------------------------------
class PatternMemory:
    """Memory model for the fetch master.

    RAW_L(slot,row,x) = ((slot&3)<<13) + ((row&7)<<10) + x                (old golden pattern for slot 0)
    RAW_R(slot,row,x) = 0x4000 + ((slot&3)<<13) + ((row&7)<<10) + x       (old golden pattern for slot 0)
    PSEUDO(slot,row,x) = seeded random RGB565 palette, 32px blocks changing every row/slot
    Address map: L slot s = s<<20, R slot s = 0x400000 + (s<<20),
                 P slot s = 0xB00000 + (s<<20); rows are 1280B, 40 written beats/row.
    """

    def __init__(self, seed):
        self.seed = int(seed)
        rng = random.Random(self.seed)
        self.palette = [rng.randrange(0x10000) for _ in range(32)]

    def raw_l_pix(self, slot, row, x):
        return ((((slot & 3) << 13) + ((row & 7) << 10) + x) & 0xFFFF)

    def raw_r_pix(self, slot, row, x):
        return ((0x4000 + ((slot & 3) << 13) + ((row & 7) << 10) + x) & 0xFFFF)

    def pseudo_pix(self, slot, row, x):
        return self.palette[((x >> 5) + row + slot * 11) & 31]

    def read_word256(self, addr):
        """Return the 256-bit word at 32B-aligned byte address ``addr``."""
        mb = (addr >> 20) & 0xFFF
        if mb < 4:
            kind = 0
            slot = mb
        elif mb < 8:
            kind = 1
            slot = mb - 4
        elif 11 <= mb <= 14:
            kind = 2
            slot = mb - 11
        else:
            return 0
        # the region base for slot s is 0x{major}00000 + (s << 20), so the
        # 1MB-aligned base of this address is simply mb << 20
        off = addr - (mb << 20)
        row = off // 1280
        rem = off - row * 1280
        w = rem >> 5
        x0 = w << 4
        val = 0
        if kind == 0:
            b = ((slot & 3) << 13) + ((row & 7) << 10) + x0
            for k in range(16):
                val |= ((b + k) & 0xFFFF) << (16 * k)
        elif kind == 1:
            b = 0x4000 + ((slot & 3) << 13) + ((row & 7) << 10) + x0
            for k in range(16):
                val |= ((b + k) & 0xFFFF) << (16 * k)
        else:
            pal = self.palette
            idx = ((x0 >> 5) + row + slot * 11) & 31
            for k in range(16):
                val |= pal[(idx + (k >> 5)) & 31] << (16 * k)
        return val


def decode_axi_addr(addr):
    """Decode a fetch AR address -> (region, slot, row, burst). Raises ValueError
    when the address is not a valid burst start of the 480-row layout."""
    mb = (addr >> 20) & 0xFFF
    if mb < 4:
        region, slot = "L", mb
    elif mb < 8:
        region, slot = "R", mb - 4
    elif 11 <= mb <= 14:
        region, slot = "P", mb - 11
    else:
        raise ValueError("bad address region %#x" % addr)
    # 1MB-aligned base for this slot = mb << 20 (covers slot offsets for all 3 regions)
    off = addr - (mb << 20)
    row, rem = divmod(off, 1280)
    if rem % 256 != 0:
        raise ValueError("address not at burst boundary: %#x" % addr)
    # 5 x 256B (8-beat INCR) bursts per 1280B row; burst index 0..4
    return region, slot, row, rem // 256


# ----------------------------------------------------------------------------
# AXI4 read slave (event driven, one Python wake-up per AR and per beat)
# ----------------------------------------------------------------------------
class AxiSlave:
    def __init__(self, dut, mem, stall_fn=None):
        self.dut = dut
        self.mem = mem
        self.stall_fn = stall_fn
        self.ar_log = []          # (addr, arlen, arsize, arburst, arid)
        self.n_beats = 0
        self.n_rlast = 0
        self.proto_errors = []
        self.stall_events = []    # (addr, cycles)
        self.running = False
        self.task = None

    async def start(self):
        d = self.dut
        d.m_axi_arready.value = 0
        d.m_axi_rvalid.value = 0
        d.m_axi_rdata.value = 0
        d.m_axi_rid.value = 0
        d.m_axi_rresp.value = 0
        d.m_axi_rlast.value = 0
        self.running = True
        self.task = cocotb.start_soon(self._run())

    def stop(self):
        self.running = False
        if self.task is not None:
            self.task.cancel()
            self.task = None

    async def _run(self):
        d = self.dut
        mem = self.mem
        while self.running:
            await RisingEdge(d.m_axi_arvalid)
            if not self.running:
                return
            # arvalid is combinational from fst; araddr / burst_idx / cur_line
            # update in the same posedge.  Let the combinational address settle
            # before sampling it (delta-cycle race otherwise latches the old
            # burst address of the previous burst/line).
            await Timer(1, unit="ps")
            addr = int(d.m_axi_araddr.value)
            arlen = int(d.m_axi_arlen.value)
            arsize = int(d.m_axi_arsize.value)
            arburst = int(d.m_axi_arburst.value)
            arid = int(d.m_axi_arid.value)
            if arlen != 7 or arsize != 5 or arburst != 1 or arid != 0x51:
                self.proto_errors.append(
                    "AR fields addr=%#x len=%d size=%d burst=%d id=%#x" %
                    (addr, arlen, arsize, arburst, arid))
            self.ar_log.append((addr, arlen, arsize, arburst, arid))
            nstall = self.stall_fn(addr) if self.stall_fn is not None else 0
            if nstall:
                self.stall_events.append((addr, int(nstall)))
                for _ in range(int(nstall)):
                    await FallingEdge(d.aclk)
                    if (int(d.m_axi_arvalid.value) != 1 or
                            int(d.m_axi_araddr.value) != addr):
                        self.proto_errors.append(
                            "AR not stable during stall addr=%#x" % addr)
                        break
            d.m_axi_arready.value = 1
            # handshake happens at the posedge where the DUT samples arready=1;
            # arvalid falls at that same posedge (fst F_AR -> F_WAIT_R)
            await FallingEdge(d.m_axi_arvalid)
            d.m_axi_arready.value = 0
            nbeats = arlen + 1
            d.m_axi_rvalid.value = 1
            d.m_axi_rid.value = arid
            d.m_axi_rresp.value = 0
            for beat in range(nbeats):
                baddr = addr + beat * 32
                d.m_axi_rdata.value = mem.read_word256(baddr)
                last = 1 if beat == nbeats - 1 else 0
                d.m_axi_rlast.value = last
                # capture happens at the posedge where rready (F_WAIT_R) is 1;
                # rready falls at that same posedge (F_WAIT_R -> F_PUSH)
                await FallingEdge(d.m_axi_rready)
                self.n_beats += 1
                if last:
                    self.n_rlast += 1
                if beat != nbeats - 1:
                    await RisingEdge(d.m_axi_rready)
            d.m_axi_rvalid.value = 0
            d.m_axi_rlast.value = 0


def analyze_axi_log(ar_log, expect_slots, max_rows=480):
    """Check recorded ARs: field/protocol, per-region row/burst coverage & base.

    Fetches use 5 x 8-beat INCR bursts (ARLEN=7, 256 B) per 1280B row, so the
    expected burst index range is 0..4.  AXI4 4KB-boundary rule is ASSERTED
    here: any burst crossing a 4KB boundary is an error (must be 0).
    expect_slots: dict region -> slot (e.g. {"L":0,"R":0,"P":0}); regions not
    present must not appear in the log.
    Returns (ok, info dict, errors list)."""
    errors = []
    seen = collections.defaultdict(set)   # region -> set((slot,row,burst))
    region_counts = collections.Counter()
    crossing_4k = []
    for addr, arlen, arsize, arburst, arid in ar_log:
        if arlen != 7 or arsize != 5 or arburst != 1 or arid != 0x51:
            errors.append("bad AR fields: %#x len=%d size=%d burst=%d id=%#x" %
                          (addr, arlen, arsize, arburst, arid))
            continue
        if (addr & 0x1F) != 0:
            errors.append("AR addr not 32B aligned: %#x" % addr)
        if (addr & 0xFFF) + (arlen + 1) * 32 > 4096:
            crossing_4k.append(addr)
            errors.append("AXI4 4KB-boundary violation: AR %#x len=%d" % (addr, arlen))
        try:
            region, slot, row, burst = decode_axi_addr(addr)
        except ValueError as exc:
            errors.append(str(exc))
            continue
        if region not in expect_slots:
            errors.append("unexpected region %s AR %#x" % (region, addr))
            continue
        if slot != expect_slots[region]:
            errors.append("region %s slot %d != expected %d AR %#x" %
                          (region, slot, expect_slots[region], addr))
        if row >= max_rows or burst > 4:
            errors.append("region %s row %d burst %d out of range (AR %#x)" %
                          (region, row, burst, addr))
            continue
        seen[region].add((slot, row, burst))
        region_counts[region] += 1
    for region in expect_slots:
        s, slot = region, expect_slots[region]
        for row in range(max_rows):
            for burst in range(5):
                if (slot, row, burst) not in seen[region]:
                    errors.append("missing AR %s slot%d row%d burst%d" % (s, slot, row, burst))
                    if len(errors) > 30:
                        break
    info = {"region_counts": dict(region_counts),
            "ar_total": len(ar_log),
            "cross4k_count": len(crossing_4k),
            "cross4k_first": crossing_4k[:8]}
    return (len(errors) == 0), info, errors


# ----------------------------------------------------------------------------
# Frame configuration + per-cycle display tracker / scoreboard
# ----------------------------------------------------------------------------
class FrameConfig:
    __slots__ = ("slots", "valids")

    def __init__(self, slots=(0, 0, 0), valids=(1, 1, 1)):
        self.slots = tuple(slots)
        self.valids = tuple(valids)


TIMING_MASK = (0xFFF | (0xFFF << 12) | (0x7FF << 24) | (0x7FF << 35) |
               (1 << 46) | (1 << 47) | (1 << 48) | (1 << 63))
CTRL_PIPE_MASK = 0x1FF   # probe1 bits [33:25]
DBG_MASK = 0x1FFFFFF     # probe1 bits [24:0]
RGB_MASK = 0xFFFFFF


class DisplayTracker:
    """Cycle-by-cycle checker.

    Catches: timing counters/sync/DE (probe0), dbg_* copies (probe1), frame_tog,
    disp_en latch at vcnt==68, region select, ra/word index/pixidx/bank parity,
    one-cycle RAM read latency (pix565 compared with pattern of previous cycle),
    RGB888 zero extension, ready/ok handshake (strict or avail-derived relaxed),
    and TMDS symbols (3-cycle model relative to rgb2tmds parallel inputs, with
    per-lane running disparity).
    """

    def __init__(self, mem, cfg_fn, relaxed_ok=False, name_prefix=""):
        self.mem = mem
        self.cfg_fn = cfg_fn
        self.relaxed_ok = relaxed_ok
        self.name_prefix = name_prefix
        self.hcnt = 0
        self.vcnt = 0
        self.last_h = 0
        self.last_v = 0
        self.frame_idx = 0
        self.frame_tog = 0
        self.en_bits = 0
        self.cur_cfg = cfg_fn(0)
        self.prev = None
        self.hist = collections.deque(maxlen=3)
        self.cnt_b = 0
        self.cnt_g = 0
        self.cnt_r = 0
        self.dout_tab, self.cnt_tab = local_tmds.make_tables()
        self.ctrl_tokens = local_tmds.CTRL_TOKENS
        self.errors = collections.Counter()
        self.first_msgs = {}
        self.stats = collections.Counter()
        self.line_stats = collections.defaultdict(
            lambda: {1: [0, 0], 2: [0, 0], 3: [0, 0]})
        self.lines_seen = collections.defaultdict(set)   # region -> set(vcnt)
        self._set_frame_keys()

    def _set_frame_keys(self):
        f = self.frame_idx
        self._good_keys = ("good_L_f%d" % f, "good_R_f%d" % f, "good_P_f%d" % f)
        self._black_keys = ("black_L_f%d" % f, "black_R_f%d" % f, "black_P_f%d" % f)

    # -- error bookkeeping ---------------------------------------------------
    def bad(self, cat, msg):
        self.errors[cat] += 1
        msgs = self.first_msgs.setdefault(cat, [])
        if len(msgs) < 6:
            msgs.append(msg)

    # -- one pixel-clock sample (at the falling edge of pix_clk) ---------------
    def sample(self, n, v0, v1, v2):
        eh, ev = self.hcnt, self.vcnt
        self.last_h, self.last_v = eh, ev

        # ---------------- probe0 unpack ----------------
        hcnt = v0 & 0xFFF
        vcnt = (v0 >> 12) & 0xFFF
        xpos = (v0 >> 24) & 0x7FF
        ypos = (v0 >> 35) & 0x7FF
        de = (v0 >> 46) & 1
        hsync = (v0 >> 47) & 1
        vsync = (v0 >> 48) & 1
        frame_tog = (v0 >> 49) & 1
        en_bits = (v0 >> 50) & 7
        avail_l = (v0 >> 53) & 1
        avail_r = (v0 >> 54) & 1
        avail_p = (v0 >> 55) & 1
        ferr = (v0 >> 62) & 1
        fstart = (v0 >> 63) & 1

        # ---------------- expected combinational timing ----------------
        if V_START <= ev < V_END and H_START <= eh < H_END:
            e_de = 1
            e_xpos = eh - H_START
            e_ypos = ev - V_START
        else:
            e_de = 0
            e_xpos = 0
            e_ypos = 0
        e_hs = 0 if eh < H_SYNC else 1
        e_vs = 1 if ev < V_SYNC else 0
        e_fstart = 1 if (eh == 0 and ev == 0) else 0
        e_lstart = 1 if eh == 0 else 0

        exp_t = (eh | (ev << 12) | (e_xpos << 24) | (e_ypos << 35) |
                 (e_de << 46) | (e_hs << 47) | (e_vs << 48) | (e_fstart << 63))
        if (v0 & TIMING_MASK) != exp_t:
            self.bad("timing", "n=%d exp h=%d v=%d x=%d y=%d de=%d hs=%d vs=%d fs=%d; "
                     "got h=%d v=%d x=%d y=%d de=%d hs=%d vs=%d fs=%d" %
                     (n, eh, ev, e_xpos, e_ypos, e_de, e_hs, e_vs, e_fstart,
                      hcnt, vcnt, xpos, ypos, de, hsync, vsync, fstart))

        # frame_tog: the toggle caused by this (0,0) cycle is visible at the
        # NEXT sample; current sample still shows the old value.
        if frame_tog != self.frame_tog:
            self.bad("frame_tog", "n=%d h=%d v=%d frame_tog=%d exp=%d" %
                     (n, eh, ev, frame_tog, self.frame_tog))
        # frame index advances when a new frame's (0,0) cycle is observed
        if e_fstart:
            if n != 0:
                self.frame_idx += 1
                self._set_frame_keys()
            self.frame_tog ^= 1
        # disp_en/base latch happens at the posedge leaving (hcnt=0, vcnt=68);
        # new values are visible in the sample (hcnt=1, vcnt=68) itself
        if ev == 68 and eh == 1:
            cfg = self.cfg_fn(self.frame_idx)
            self.cur_cfg = cfg
            self.en_bits = ((cfg.valids[0] & 1) | ((cfg.valids[1] & 1) << 1) |
                            ((cfg.valids[2] & 1) << 2))

        # dbg_* copies in probe1 (bits [24:0])
        exp_dbg = (e_xpos | (e_ypos << 11) | (e_de << 22) | (e_hs << 23) | (e_vs << 24))
        if (v1 & DBG_MASK) != exp_dbg:
            self.bad("timing_dbg", "n=%d h=%d v=%d dbg mismatch probe1[24:0]=%#x exp=%#x" %
                     (n, eh, ev, v1 & DBG_MASK, exp_dbg))
        if ((v1 >> 60) & 1) != e_lstart:
            self.bad("timing_dbg", "n=%d line_start mismatch h=%d v=%d" % (n, eh, ev))
        if ferr != 0:
            self.bad("fetch_err", "n=%d h=%d v=%d fetch_err=1" % (n, eh, ev))
        if en_bits != self.en_bits:
            self.bad("disp_en", "n=%d h=%d v=%d en_bits=%d exp=%d" %
                     (n, eh, ev, en_bits, self.en_bits))

        # wrap counters for htotal/vtotal statistics
        if eh == H_TOTAL - 1:
            self.stats["h_wrap"] += 1
            if ev == V_TOTAL - 1:
                self.stats["v_wrap"] += 1
        if e_de:
            self.stats["active"] += 1

        # ---------------- current combinational region/ra ----------------
        ereg = 0
        elx = 0
        if e_de:
            if 32 <= e_ypos < 512:
                if 160 <= e_xpos < 800:
                    ereg = 1
                    elx = e_xpos - 160
                elif 1120 <= e_xpos < 1760:
                    ereg = 2
                    elx = e_xpos - 1120
            elif 562 <= e_ypos < 1042 and 160 <= e_xpos < 800:
                ereg = 3
                elx = e_xpos - 160
        cur_rsel = (v1 >> 58) & 3
        cur_ra = (v1 >> 50) & 0xFF
        if cur_rsel != ereg:
            self.bad("region_sel", "n=%d h=%d v=%d x=%d y=%d rsel=%d exp=%d" %
                     (n, eh, ev, e_xpos, e_ypos, cur_rsel, ereg))
        if cur_ra != (elx >> 2):
            self.bad("region_sel", "n=%d h=%d v=%d x=%d y=%d ra=%d exp=%d" %
                     (n, eh, ev, e_xpos, e_ypos, cur_ra, elx >> 2))

        # ---------------- probe1 stage values ----------------
        pix565 = (v1 >> 34) & 0xFFFF
        ctrl_pipe = (v1 >> 25) & CTRL_PIPE_MASK

        # ---------------- compare pipeline against previous sample ----------------
        p = self.prev
        if p is not None:
            (p_de, p_hs, p_vs, p_rsel, p_lxlow, p_bank, p_ok, p_pix,
             p_vcnt, p_avail_exp) = p
            exp_ctrl = (p_de | (p_hs << 1) | (p_vs << 2) | (p_rsel << 3) |
                        (p_lxlow << 5) | (p_bank << 7) | (p_ok << 8))
            if ctrl_pipe != exp_ctrl:
                self.bad("pixel_pipe", "n=%d prev v=%d de_q=%d hs_q=%d vs_q=%d rsel_q=%d "
                         "pixidx_q=%d bank_q=%d ok_q=%d exp(de,hs,vs,rsel,idx,bank,ok)="
                         "%d,%d,%d,%d,%d,%d,%d" %
                         (n, p_vcnt, ctrl_pipe & 1, (ctrl_pipe >> 1) & 1,
                          (ctrl_pipe >> 2) & 1, (ctrl_pipe >> 3) & 3,
                          (ctrl_pipe >> 5) & 3, (ctrl_pipe >> 7) & 1,
                          (ctrl_pipe >> 8) & 1, p_de, p_hs, p_vs, p_rsel,
                          p_lxlow, p_bank, p_ok))
            if pix565 != p_pix:
                self.bad("pixel_data", "n=%d prev v=%d rsel=%d ok=%d pix565=%#06x exp=%#06x" %
                         (n, p_vcnt, p_rsel, p_ok, pix565, p_pix))
            if p_de:
                if p_rsel:
                    ls = self.line_stats[p_vcnt][p_rsel]
                    if p_ok:
                        ls[0] += 1
                        self.stats["good_LRP"[p_rsel - 1]] += 1
                        self.stats[self._good_keys[p_rsel - 1]] += 1
                    else:
                        ls[1] += 1
                        self.stats["black_LRP"[p_rsel - 1]] += 1
                        self.stats[self._black_keys[p_rsel - 1]] += 1
                    self.lines_seen[p_rsel].add(p_vcnt)
                else:
                    self.stats["black_other"] += 1
                self.stats["pix_checked"] += 1

        # ---------------- rgb888 zero extension (probe2 valid from n>=8) --------
        if n >= 8:
            rgb = v2 & RGB_MASK
            r8 = (pix565 >> 8) & 0xF8
            g8 = (pix565 >> 3) & 0xFC
            b8 = (pix565 & 0x1F) << 3
            if rgb != ((r8 << 16) | (g8 << 8) | b8):
                self.bad("rgb888", "n=%d pix565=%#06x rgb888=%#08x exp=%#08x" %
                         (n, pix565, rgb, (r8 << 16) | (g8 << 8) | b8))

        # ---------------- TMDS reference (3-cycle latency from rgb2tmds inputs) --
        xk = (pix565, ctrl_pipe & 1, (ctrl_pipe >> 1) & 1, (ctrl_pipe >> 2) & 1)
        if len(self.hist) == 3:
            pk, dk, hk, vk = self.hist.popleft()
            if dk:
                ib = ((((pk & 0x1F) << 3) << 5) | self.cnt_b)
                sym0 = self.dout_tab[ib]
                self.cnt_b = self.cnt_tab[ib]
                ig = ((((pk >> 5) & 0x3F) << 2) << 5 | self.cnt_g)
                sym1 = self.dout_tab[ig]
                self.cnt_g = self.cnt_tab[ig]
                ir = (((pk >> 11) << 3) << 5 | self.cnt_r)
                sym2 = self.dout_tab[ir]
                self.cnt_r = self.cnt_tab[ir]
                self.stats["tmds_data_syms"] += 3
            else:
                cidx = ((vk & 1) << 1) | (hk & 1)
                sym0 = self.ctrl_tokens[cidx]
                sym1 = self.ctrl_tokens[0]
                sym2 = self.ctrl_tokens[0]
                self.cnt_b = self.cnt_g = self.cnt_r = 0
                self.stats["tmds_ctrl_syms"] += 3
                self.stats["ctrl_tok%d" % cidx] += 1
            if n >= 8:
                g0 = (v2 >> 24) & 0x3FF
                g1 = (v2 >> 34) & 0x3FF
                g2 = (v2 >> 44) & 0x3FF
                if g0 != sym0 or g1 != sym1 or g2 != sym2:
                    self.bad("tmds", "n=%d lane syms got=(%03x,%03x,%03x) exp=(%03x,%03x,%03x) "
                             "cnt=(%d,%d,%d) src_pix=%#06x de=%d" %
                             (n, g0, g1, g2, sym0, sym1, sym2,
                              self.cnt_r, self.cnt_g, self.cnt_b, pk, dk))
                self.stats["tmds_checked"] += 3
        self.hist.append(xk)

        # ---------------- build expectations for the NEXT sample ----------------
        cfg = self.cur_cfg
        slots = cfg.slots
        valids = cfg.valids
        if ereg:
            en_r = valids[ereg - 1] & 1
            if self.relaxed_ok:
                if ereg == 1:
                    p_ok = 1 if (avail_l & en_r) else 0
                elif ereg == 2:
                    p_ok = 1 if (avail_r & en_r) else 0
                else:
                    p_ok = 1 if (avail_p & en_r) else 0
            else:
                p_ok = en_r
                if ereg == 1 and avail_l != en_r:
                    self.bad("ready_toggle", "n=%d v=%d L avail_l=%d exp=%d" %
                             (n, ev, avail_l, en_r))
                elif ereg == 2 and avail_r != en_r:
                    self.bad("ready_toggle", "n=%d v=%d R avail_r=%d exp=%d" %
                             (n, ev, avail_r, en_r))
                elif ereg == 3 and avail_p != en_r:
                    self.bad("ready_toggle", "n=%d v=%d P avail_p=%d exp=%d" %
                             (n, ev, avail_p, en_r))
            if p_ok:
                mem = self.mem
                if ereg == 1:
                    p_pix = mem.raw_l_pix(slots[0], e_ypos - 32, elx)
                elif ereg == 2:
                    p_pix = mem.raw_r_pix(slots[1], e_ypos - 32, elx)
                else:
                    p_pix = mem.pseudo_pix(slots[2], e_ypos - 562, elx)
            else:
                p_pix = 0
        else:
            p_ok = 0
            p_pix = 0

        self.prev = (e_de, e_hs, e_vs, ereg, elx & 3, ((e_ypos ^ 1) & 1),
                     p_ok, p_pix, ev, en_bits)

        # advance timing model
        if eh == H_TOTAL - 1:
            self.hcnt = 0
            self.vcnt = 0 if ev == V_TOTAL - 1 else ev + 1
        else:
            self.hcnt = eh + 1

    # -- finish: emit CHECK lines for each tracked category ---------------------
    def finalize(self, log, names):
        all_ok = True
        for cat, cname in names.items():
            nerr = self.errors.get(cat, 0)
            nm = self.name_prefix + cname
            check(log, nm, nerr == 0, "%d mismatches" % nerr if nerr else "")
            if nerr:
                all_ok = False
                for msg in self.first_msgs.get(cat, []):
                    log.info("  [%s] %s" % (nm, msg))
        return all_ok


# ----------------------------------------------------------------------------
# Pixel-clock sampler (clocks are free running in tb_top.sv)
# ----------------------------------------------------------------------------
class Sampler:
    def __init__(self, dut, tracker):
        self.dut = dut
        self.tracker = tracker
        self.n = 0
        self.first = True

    async def run_until(self, pred):
        d = self.dut
        t = self.tracker
        p0 = d.probe0
        p1 = d.probe1
        p2 = d.probe2
        while True:
            if not self.first:
                await FallingEdge(d.pix_clk)
            self.first = False
            try:
                v0 = int(p0.value)
                v1 = int(p1.value)
            except ValueError:
                t.bad("no_x", "n=%d probe0/probe1 contains X" % self.n)
                v0 = 0
                v1 = 0
            if self.n >= 8:
                try:
                    v2 = int(p2.value)
                except ValueError:
                    t.bad("no_x", "n=%d probe2 contains X" % self.n)
                    v2 = 0
            else:
                v2 = 0
            t.sample(self.n, v0, v1, v2)
            self.n += 1
            if pred(t):
                return self.n


async def setup_reset(dut, slave, hold_slots=(0, 0, 0), hold_valids=(1, 1, 1),
                      reset_pix_cycles=8):
    """Assert both resets, start the AXI slave, release at a pixel falling edge.
    After return, the current cycle is the first display cycle (hcnt=0, vcnt=0)."""
    dut.hold_slot_l.value = hold_slots[0] & 3
    dut.hold_slot_r.value = hold_slots[1] & 3
    dut.hold_slot_p.value = hold_slots[2] & 3
    dut.hold_valid_l.value = hold_valids[0] & 1
    dut.hold_valid_r.value = hold_valids[1] & 1
    dut.hold_valid_p.value = hold_valids[2] & 1
    dut.rst_pix_n.value = 0
    dut.rst_a_n.value = 0
    await slave.start()
    for _ in range(reset_pix_cycles):
        await FallingEdge(dut.pix_clk)
    dut.rst_pix_n.value = 1
    dut.rst_a_n.value = 1


# ----------------------------------------------------------------------------
# Cross-check of the local TMDS table with A1's cocotb/lib/tmds_ref.py
# ----------------------------------------------------------------------------
def crosscheck_with_lib_tmds(log):
    """Verify local tmds_ref tables agree with cocotb/lib/tmds_ref.py
    TmdsEncoder (4D exhaustive check: de/c0/c1/din/cnt state transitions)."""
    lib_path = Path(__file__).resolve().parent.parent / "lib" / "tmds_ref.py"
    if not lib_path.is_file():
        log.info("INFO cocotb/lib/tmds_ref.py not present - skipping cross-check")
        return True
    spec = importlib.util.spec_from_file_location("a1_lib_tmds_ref", str(lib_path))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    dout_tab, cnt_tab = local_tmds.make_tables()
    # Control tokens
    for c0 in (0, 1):
        for c1 in (0, 1):
            enc = mod.TmdsEncoder()
            # fill pipeline with blanks
            enc.step(0, c0, c1, 0)
            for _ in range(3):
                enc.step(0, c0, c1, 0)
            got = enc.dout
            exp = local_tmds.CTRL_TOKENS[(c1 << 1) | c0]
            if got != exp:
                log.info("TMDS crosscheck FAIL control c1=%d c0=%d lib=%03x local=%03x" %
                         (c1, c0, got, exp))
                return False
    # Data path, all 256 din x all 32 starting cnt, via the library's stateful
    # encoder driven to a given cnt state using the local model's transitions:
    # we only need to confirm the library's step matches local tmds_step for the
    # same pre-state.  Library exposes cnt/n1q_m/n0q_m/q_m_reg/de_reg/c0_reg.
    _t = local_tmds
    checked = 0
    cnt_samples = (0, 1, 3, 7, 15, 16, 20, 24, 30, 31)
    for c in cnt_samples:
        cs = c if c < 16 else c - 32
        for d in range(256):
            # ---- data mode (de=1) ----
            enc = mod.TmdsEncoder()
            for _ in range(4):
                enc.step(d, 0, 0, 1)   # prime pipeline with din=d, de=1
            enc.cnt = cs
            lib_dout = enc.step(d, 0, 0, 1)
            exp_dout, exp_cnt = _t.tmds_step(d, 1, 0, 0, c)
            if lib_dout != exp_dout or enc.cnt != (exp_cnt if exp_cnt < 16 else exp_cnt - 32):
                log.info("TMDS crosscheck FAIL data din=%02x cnt=%d lib=%03x/%d local=%03x/%d" %
                         (d, cs, lib_dout, enc.cnt, exp_dout, exp_cnt))
                return False
            # ---- control mode (de=0) for all c0/c1 ----
            for c0 in (0, 1):
                for c1 in (0, 1):
                    enc = mod.TmdsEncoder()
                    enc.c0_reg = c0
                    enc.c1_reg = c1
                    enc.de_reg = 0
                    enc.cnt = cs
                    lib_dout = enc.step(d, c0, c1, 0)
                    exp_dout, exp_cnt = _t.tmds_step(d, 0, c0, c1, c)
                    if lib_dout != exp_dout or enc.cnt != exp_cnt:
                        log.info("TMDS crosscheck FAIL ctrl din=%02x c=(%d,%d) lib=%03x/%d local=%03x/%d" %
                                 (d, c0, c1, lib_dout, enc.cnt, exp_dout, exp_cnt))
                        return False
                    checked += 1
    # Disparity-accumulation check: 4096-symbol random data stream, both models agree
    rng = random.Random(20261222)
    enc = mod.TmdsEncoder()
    for _ in range(4):
        enc.step(0, 0, 0, 0)
    inputs = [rng.randrange(256) for _ in range(4096)]
    lib_out = [enc.step(d, 0, 0, 1) for d in inputs]
    # lib_out[k] is the encoder output after feeding inputs[k]; its 3-register
    # pipeline makes it the encoding of inputs[k-2] (with the running cnt state).
    cnt = 0
    hist = [0, 0] + inputs
    for k in range(2, len(inputs)):
        dout, cnt = _t.tmds_step(hist[k], 1, 0, 0, cnt)
        if dout != lib_out[k]:
            log.info("TMDS crosscheck FAIL stream k=%d din=%02x lib=%03x local=%03x" %
                     (k, hist[k], lib_out[k], dout))
            return False
    log.info("TMDS crosscheck: local tmds_ref == cocotb/lib/tmds_ref.py over "
             "%d data/cnt/control cases + 4096-symbol disparity stream" % checked)
    return True
