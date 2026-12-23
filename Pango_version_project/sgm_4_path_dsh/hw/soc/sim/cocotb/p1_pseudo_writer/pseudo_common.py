"""Golden model / AXI slave for P1-05 soc_pseudo_writer cocotb tests.

Everything here is derived from the SOC_SPEC / RTL algorithm description, not
from the DUT: JET32 RGB565 table, d=min(31,(disp_final+8)>>4), strict pixel
validity (filled && Lmask[x] && x>=d && Rmask[x-d]) and the sparse 256-bit AXI
memory (CORR mask reads + PSEUDO 8-beat write bursts).
"""

# JET32 RGB565 table, copied from the soc_pseudo_writer.jet_rgb case statement
# (also present in cocotb/lib/jet32.py once A1's shared lib exists).
JET32 = [
    0x0010, 0x0014, 0x0019, 0x001D, 0x003F, 0x013F, 0x023F, 0x033F,
    0x045F, 0x055F, 0x065F, 0x075E, 0x1FFA, 0x3FF7, 0x57F4, 0x6FF1,
    0x8FED, 0xA7EA, 0xBFE7, 0xD7E3, 0xF7C0, 0xFEC0, 0xFDE0, 0xFCE0,
    0xFBE0, 0xFB00, 0xFA00, 0xF920, 0xE820, 0xC800, 0xA000, 0x8000,
]

CORR_L_BASE = 0x00800000
CORR_R_BASE = 0x00880000
MASK_OFFSET = 0x004B000
MASK_BASE_L = CORR_L_BASE + MASK_OFFSET     # 0x0084B000
MASK_BASE_R = CORR_R_BASE + MASK_OFFSET     # 0x008CB000
PIXELS = 307200
WIDTH = 640
HEIGHT = 480
MASK_WORDS = 1200          # 38400 bytes / 32
AXI_ID = 0x41


def disp_to_d(disp_final):
    """d_raw = (disp_final + 8) >> 4; d = min(d_raw, 31)."""
    return min(31, ((disp_final & 0xFFFF) + 8) >> 4)


def golden_pixel(x, d, filled, lmask_row, rmask_row):
    """Expected RGB565 for one pixel given the bit-int row masks."""
    if not filled:
        return 0
    if ((lmask_row >> x) & 1) == 0:
        return 0
    if x < d:
        return 0
    idx = x - d
    if idx >= WIDTH:
        return 0
    if ((rmask_row >> idx) & 1) == 0:
        return 0
    return JET32[d]


def mask_word_base(eye):
    return ((MASK_BASE_L if eye == 0 else MASK_BASE_R) >> 5)


def mask_words_from_bytes(lm_bytes, rm_bytes):
    """Pack the two 38400-byte bit maps into sparse 256-bit memory words."""
    words = {}
    for eye, buf in enumerate((lm_bytes, rm_bytes)):
        wb = mask_word_base(eye)
        for i in range(MASK_WORDS):
            w = int.from_bytes(buf[i * 32:(i + 1) * 32], "little")
            if w:
                words[wb + i] = w
    return words


def expected_read_addrs():
    """Exact AR address sequence produced by the RTL for 480 rows."""
    out = []
    for y in range(HEIGHT):
        rowbase = (y * 80) & 0x3FFFFFE0
        for mi in range(6):
            if mi < 3:
                out.append(MASK_BASE_L + rowbase + mi * 32)
            else:
                out.append(MASK_BASE_R + rowbase + (mi - 3) * 32)
    return out


def expected_write_addrs(pseudo_base):
    """Exact AW address sequence: 480 rows x 5 bursts of 8 beats (128 px)."""
    out = []
    for y in range(HEIGHT):
        for j in range(5):
            out.append((pseudo_base + ((y * 40 + j * 8) << 5)) & 0x3FFFFFFF)
    return out


class PseudoAxiSlave:
    """AXI4 slave: single-beat reads (mask beats) + 8-beat write bursts.

    Timing convention (called once per falling clock edge): outputs driven for
    the upcoming rising edge are derived from the current state; the DUT
    handshake at that rising edge is evaluated with those outputs and the DUT's
    current (registered) valid signals; then the slave state advances.

    Combined with the RTL master this behaves like a synchronous AXI slave:
      * AR handshake: arvalid & arready(R_IDLE) -> capture addr, next cycle
        rvalid=1 with the read data until rready.
      * AW handshake: awvalid & awready(W_IDLE) -> capture base/len.
      * W beats: wvalid & wready(W_DATA) -> store beat, count to WLAST.
      * B: bvalid(W_RESP) & bready -> done.
    """

    def __init__(self, mask_words, inject_read=None, inject_bresp=None):
        self.mask_words = mask_words
        self.writes = {}                 # word index -> 256-bit int
        self.written_words = set()
        self.inject_read = inject_read or (lambda idx: None)
        self.inject_bresp = inject_bresp or (lambda idx, rec: 0)
        self.reads = []                  # AR records
        self.bursts = []                 # AW records
        self.wbeats = 0
        self.protocol_errors = []
        self.rstate = "R_IDLE"
        self.wstate = "W_IDLE"
        self.rdata = 0
        self.rresp = 0
        self.rlast = 1
        self.bresp = 0
        self.cur = None

    # ------------------------------------------------------------------ read
    def _tick_read(self, dut):
        st = self.rstate
        arready = 1 if st == "R_IDLE" else 0
        rvalid = 1 if st == "R_DATA" else 0
        dut.m_axi_arready.value = arready
        dut.m_axi_rvalid.value = rvalid
        dut.m_axi_rid.value = 0
        if rvalid:
            dut.m_axi_rdata.value = self.rdata
            dut.m_axi_rresp.value = self.rresp
            dut.m_axi_rlast.value = self.rlast
        else:
            dut.m_axi_rresp.value = 0
            dut.m_axi_rlast.value = 0
        if st == "R_IDLE":
            if int(dut.m_axi_arvalid.value):
                addr = int(dut.m_axi_araddr.value)
                rec = {"addr": addr, "len": int(dut.m_axi_arlen.value),
                       "size": int(dut.m_axi_arsize.value),
                       "burst": int(dut.m_axi_arburst.value),
                       "id": int(dut.m_axi_arid.value), "index": len(self.reads)}
                inj = self.inject_read(rec["index"]) or {}
                rec["rresp"] = inj.get("rresp", 0)
                rec["rlast"] = inj.get("rlast", 1)
                self.reads.append(rec)
                self.rdata = self.mask_words.get(addr >> 5, 0)
                self.rresp = rec["rresp"]
                self.rlast = rec["rlast"]
                self.rstate = "R_DATA"
        elif st == "R_DATA":
            if int(dut.m_axi_rready.value):
                self.rstate = "R_IDLE"

    # ----------------------------------------------------------------- write
    def _tick_write(self, dut):
        st = self.wstate
        awready = 1 if st == "W_IDLE" else 0
        wready = 1 if st == "W_DATA" else 0
        bvalid = 1 if st == "W_RESP" else 0
        dut.m_axi_awready.value = awready
        dut.m_axi_wready.value = wready
        dut.m_axi_bvalid.value = bvalid
        dut.m_axi_bid.value = 0
        dut.m_axi_bresp.value = self.bresp if bvalid else 0
        if st == "W_IDLE":
            if int(dut.m_axi_awvalid.value):
                rec = {"addr": int(dut.m_axi_awaddr.value),
                       "len": int(dut.m_axi_awlen.value),
                       "size": int(dut.m_axi_awsize.value),
                       "burst": int(dut.m_axi_awburst.value),
                       "id": int(dut.m_axi_awid.value),
                       "beats": 0, "wlast_bad": 0, "wstrb_bad": 0, "bresp": 0,
                       "index": len(self.bursts)}
                self.bursts.append(rec)
                self.cur = rec
                self.wstate = "W_DATA"
        elif st == "W_DATA":
            if int(dut.m_axi_wvalid.value):
                rec = self.cur
                data = int(dut.m_axi_wdata.value)
                strb = int(dut.m_axi_wstrb.value)
                last = int(dut.m_axi_wlast.value)
                idx = (rec["addr"] >> 5) + rec["beats"]
                self.writes[idx & 0x3FFFFFF] = data
                self.written_words.add(idx)
                self.wbeats += 1
                rec["beats"] += 1
                if strb != 0xFFFFFFFF:
                    rec["wstrb_bad"] += 1
                exp_last = 1 if rec["beats"] == rec["len"] + 1 else 0
                if last != exp_last:
                    rec["wlast_bad"] += 1
                if last or rec["beats"] > rec["len"]:
                    rec["_bresp"] = self.inject_bresp(rec["index"], rec)
                    rec["bresp"] = rec["_bresp"]
                    self.bresp = rec["bresp"]
                    self.wstate = "W_RESP"
        elif st == "W_RESP":
            if int(dut.m_axi_bready.value):
                self.wstate = "W_IDLE"

    def tick(self, dut):
        self._tick_read(dut)
        self._tick_write(dut)
