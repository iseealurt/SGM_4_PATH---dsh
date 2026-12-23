"""Shared helpers for P1-06 soc_lut_loader cocotb tests (self-contained).

Golden model: CRC32 (reflected poly 0xEDB88320, init 0xFFFFFFFF, final xor), the
64-byte parameter header layout and a cycle-based AXI4 write-only slave with a
sparse 256-bit memory.  Nothing here depends on the RTL under test.
"""
import struct

HDR_ADDR = 0x01000000
LUT_L_FLASH = 0x01001000
LUT_R_FLASH = 0x01097000
LUT_L_BASE = 0x00900000
LUT_R_BASE = 0x00A00000
LUT_BYTES = 614400
LUT_WORDS = LUT_BYTES // 32            # 19200 words per eye
BURSTS_PER_EYE = LUT_BYTES // 512      # 1200
HDR_SIZE = 64
AXI_ID = 0x71


# ---------------------------------------------------------------------------
# CRC32 (same definition as soc_lut_loader's crc32_byte + final inversion)
# ---------------------------------------------------------------------------
def _make_table():
    tab = []
    for i in range(256):
        c = i
        for _ in range(8):
            c = ((c >> 1) ^ 0xEDB88320) if (c & 1) else (c >> 1)
        tab.append(c & 0xFFFFFFFF)
    return tab


_CRC_TAB = _make_table()


def crc32_raw(data, crc=0xFFFFFFFF):
    """Running (non-finalised) CRC register update, byte at a time."""
    tab = _CRC_TAB
    for b in data:
        crc = (crc >> 8) ^ tab[(crc ^ b) & 0xFF]
    return crc & 0xFFFFFFFF


def crc32_std(data):
    """Standard CRC32: raw register after all bytes, final XOR 0xFFFFFFFF."""
    return crc32_raw(data) ^ 0xFFFFFFFF


# ---------------------------------------------------------------------------
# Header / flash image builder
# ---------------------------------------------------------------------------
def build_header(lcrc, rcrc, magic=b"SGLT", ver=1, hsize=64, w=640, h=480, fmt=1,
                 rsv0=0, loff=LUT_L_FLASH, lsize=LUT_BYTES, roff=LUT_R_FLASH,
                 rsize=LUT_BYTES, reserved=None, hcrc_override=None):
    """Build the 64-byte little-endian header (header CRC computed last)."""
    if reserved is None:
        reserved = b"\x00" * 20
    assert len(reserved) == 20
    base = struct.pack("<4sHHHHHHIIIIII", magic, ver, hsize, w, h, fmt, rsv0,
                       loff, lsize, lcrc, roff, rsize, rcrc)
    base += reserved
    assert len(base) == 60
    hcrc = crc32_std(base) if hcrc_override is None else hcrc_override
    return base + struct.pack("<I", hcrc & 0xFFFFFFFF)


def make_lut_pair(seed_rng):
    """Two different random 614400-byte LUT images."""
    lut_l = bytes(seed_rng.randbytes(LUT_BYTES))
    lut_r = bytes(seed_rng.randbytes(LUT_BYTES))
    return lut_l, lut_r


def build_image(header, lut_l, lut_r):
    """Contiguous virtual flash image from HDR_ADDR .. LUT_R end."""
    total = (LUT_R_FLASH - HDR_ADDR) + LUT_BYTES
    img = bytearray(total)
    assert len(header) == HDR_SIZE
    img[0:HDR_SIZE] = header
    img[LUT_L_FLASH - HDR_ADDR: LUT_L_FLASH - HDR_ADDR + LUT_BYTES] = lut_l
    img[LUT_R_FLASH - HDR_ADDR: LUT_R_FLASH - HDR_ADDR + LUT_BYTES] = lut_r
    return img


def flash_lookup(img, addr):
    """Return the flash byte at a 32-bit address (0 outside the image)."""
    off = addr - HDR_ADDR
    if 0 <= off < len(img):
        return img[off]
    return 0


# ---------------------------------------------------------------------------
# Cycle-based AXI4 write slave (128-bit -> 256-bit data bus, INCR bursts)
# ---------------------------------------------------------------------------
class AxiWriteSlave:
    """AXI4 write-only slave with sparse 256-bit memory.

    Timing convention (called once per falling clock edge): the slave state S
    represents the handshake state for the *upcoming* rising edge.  ``outputs``
    are the slave ready/response values driven for that edge; the caller drives
    them, the DUT samples them at the next rising edge, and ``update`` advances
    the slave with exactly the handshake that the DUT will see.
    """

    def __init__(self, inject_bresp=None):
        self.mem = {}                 # word index -> 256-bit int
        self.inject_bresp = inject_bresp or (lambda burst_idx, rec: 0)
        self.state = "IDLE"
        self.bursts = []              # list of dicts
        self.cur = None
        self.wbeats = 0
        self.protocol_errors = []
        self.written_words = set()
        self._drv = None

    # outputs derived purely from current state
    def outputs(self):
        return {
            "awready": 1 if self.state == "IDLE" else 0,
            "wready": 1 if self.state == "DATA" else 0,
            "bvalid": 1 if self.state == "RESP" else 0,
        }

    def update(self, awvalid, awaddr, awlen, awsize, awburst, awid,
               wvalid, wdata, wstrb, wlast, bready):
        """Advance one cycle using the DUT outputs sampled at this edge."""
        st = self.state
        if st == "IDLE":
            if awvalid:
                self.accept_aw(awaddr, awlen, awsize, awburst, awid)
        elif st == "DATA":
            if wvalid:
                self.accept_w(wdata, wstrb, wlast)
        elif st == "RESP":
            if bready:
                self.state = "IDLE"
        else:
            self.state = "IDLE"

    def accept_aw(self, addr, length, size, burst, aid):
        rec = {"addr": addr, "len": length, "size": size, "burst": burst,
               "id": aid, "beats": 0, "wlast_seen": 0, "wstrb_bad": 0,
               "wlast_bad": 0, "bresp": 0, "index": len(self.bursts)}
        self.bursts.append(rec)
        self.cur = rec
        self.state = "DATA"

    def accept_w(self, data, strb, last):
        rec = self.cur
        idx = (rec["addr"] >> 5) + rec["beats"]
        self.mem[idx & 0x3FFFFFF] = data & ((1 << 256) - 1)
        self.written_words.add(idx)
        self.wbeats += 1
        rec["beats"] += 1
        if strb != 0xFFFFFFFF:
            rec["wstrb_bad"] += 1
        exp_last = 1 if rec["beats"] == rec["len"] + 1 else 0
        if last != exp_last:
            rec["wlast_bad"] += 1
        if last or rec["beats"] > rec["len"]:
            rec["wlast_seen"] = last
            rec["bresp"] = self.inject_bresp(rec["index"], rec)
            self.bresp = rec["bresp"]
            self.state = "RESP"

    def reset(self):
        self.state = "IDLE"
        self.bresp = 0
        self.mem = {}
        self.bursts = []
        self.cur = None
        self.wbeats = 0
        self.protocol_errors = []
        self.written_words = set()
        self._drv = None

    def tick(self, dut):
        """One falling-edge step of the AXI write slave.

        Drive the outputs of the CURRENT state first (these are what the DUT
        samples at the next rising edge), then advance the state using the
        handshake that the DUT will perform at that rising edge.
        """
        st = self.state
        awready = 1 if st == "IDLE" else 0
        wready = 1 if st == "DATA" else 0
        bvalid = 1 if st == "RESP" else 0
        sig = (awready, wready, bvalid, self.bresp if bvalid else 0)
        if self._drv != sig:
            dut.m_axi_awready.value = awready
            dut.m_axi_wready.value = wready
            dut.m_axi_bvalid.value = bvalid
            dut.m_axi_bresp.value = self.bresp if bvalid else 0
            dut.m_axi_bid.value = 0
            self._drv = sig
        if st == "IDLE":
            if int(dut.m_axi_awvalid.value):
                self.accept_aw(int(dut.m_axi_awaddr.value), int(dut.m_axi_awlen.value),
                               int(dut.m_axi_awsize.value), int(dut.m_axi_awburst.value),
                               int(dut.m_axi_awid.value))
        elif st == "DATA":
            if int(dut.m_axi_wvalid.value):
                self.accept_w(int(dut.m_axi_wdata.value), int(dut.m_axi_wstrb.value),
                              int(dut.m_axi_wlast.value))
        elif st == "RESP":
            if int(dut.m_axi_bready.value):
                self.state = "IDLE"


class FlashModel:
    """Drives fl_valid / fl_data combinationally from fl_req / fl_addr.

    ``step(fl_req, fl_addr)`` returns (valid, data) to drive for the upcoming
    rising edge and checks that fl_addr walks the expected byte sequence.
    """

    def __init__(self, img, check_seq=True):
        self.img = img
        self.check_seq = check_seq
        self.exp_addr = HDR_ADDR
        self.bytes_served = 0
        self.addr_errors = 0
        self.first_bad = None

    def step(self, fl_req, fl_addr):
        valid = 1 if fl_req else 0
        if fl_req:
            if self.check_seq and fl_addr != self.exp_addr:
                self.addr_errors += 1
                if self.first_bad is None:
                    self.first_bad = (self.bytes_served, fl_addr, self.exp_addr)
            # advance expected address past the byte just served
            if self.exp_addr == HDR_ADDR + HDR_SIZE - 1:
                self.exp_addr = LUT_L_FLASH
            elif self.exp_addr == LUT_L_FLASH + LUT_BYTES - 1:
                self.exp_addr = LUT_R_FLASH
            else:
                self.exp_addr += 1
            self.bytes_served += 1
        return valid, (flash_lookup(self.img, fl_addr) if self.img is not None else 0)


def drive_axi_write(dut, out):
    dut.m_axi_awready.value = out["awready"]
    dut.m_axi_wready.value = out["wready"]
    dut.m_axi_bvalid.value = out["bvalid"]
    dut.m_axi_bresp.value = getattr(drive_axi_write, "_bresp", 0)
    dut.m_axi_bid.value = 0
