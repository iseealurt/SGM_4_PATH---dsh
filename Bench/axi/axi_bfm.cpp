// ============================================================================
// axi_bfm.cpp - Verilator C++ BFM / protocol regression for sgm_top
//
// Master BFM (AXI4-Full 64-bit + AXI4-Lite 32-bit) with:
//   - cycle-accurate coroutine scheduler (ucontext, single-threaded,
//     deterministic; one round = one clock cycle)
//   - independent write / read / AXI-Lite drivers with command queues, so
//     writes and reads overlap and W may precede AW
//   - randomized burst lengths, random AW/W/AW-Lite AW/W order, random
//     WVALID/ARVALID/BREADY/RREADY stalls and WREADY backpressure via FIFOs
//   - protocol monitor: master VALID/payload hold, slave VALID/payload hold,
//     B/R response counts, BID/RID echo, RLAST position, AXI-Lite B/R rules
//
// Build modes:
//   -DSTUB_DATAPATH : sgm_datapath is Bench/axi/sgm_datapath_stub.sv; runs the
//                     full protocol suite and stub-transform data checks.
//   default         : real sgm_datapath; runs protocol tests with --protocol
//                     and golden-vector data comparison with --pix/--exp.
//
// Data compare (SPEC 5.3):
//   disp_int / confidence / valid_raw  : 0 mismatches required
//   disp_sub  (Q12.4): MAE <= 1 LSB, max abs error <= 2 LSB
//   disp_final(Q12.4): MAE <= 2 LSB, max abs error <= 4 LSB, >1 LSB <= 1%
//   valid_filled: mismatch rate <= 0.1%
// ============================================================================
#include "Vsgm_top.h"
#include "verilated.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <cstdarg>
#include <cmath>
#include <string>
#include <vector>
#include <deque>
#include <memory>
#include <functional>
#include <algorithm>
#include <ucontext.h>

// ============================================================================
// Globals / error reporting
// ============================================================================
static Vsgm_top* dut = nullptr;
static uint64_t g_cycle = 0;
static int g_sgm_clk_div = 0;
static uint64_t g_max_cycles = 40000000ULL;
static int g_fail = 0;
static long g_checks = 0;
static bool g_stub = false;
// RREADY override for the read driver: -1 = per-command random, 0 = force low,
// 1 = force high.  Used by the DONE/BUSY timing test to hold the last R beat.
static int g_rready_override = -1;
#ifndef SGM_IMG_W
#define SGM_IMG_W 640
#endif
#ifndef SGM_IMG_H
#define SGM_IMG_H 480
#endif
#ifndef SGM_MAX_DEPTH_W
#define SGM_MAX_DEPTH_W 5
#endif
static const int IMG_W_CFG = SGM_IMG_W;
static const int IMG_H_CFG = SGM_IMG_H;

static void fail_msg(const char* fmt, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    printf("[FAIL] cycle=%llu %s\n", (unsigned long long)g_cycle, buf);
    g_fail++;
}

static void check_eq_u64(const char* what, uint64_t got, uint64_t exp) {
    g_checks++;
    if (got != exp) {
        fail_msg("%s: got 0x%llx, expected 0x%llx", what,
                 (unsigned long long)got, (unsigned long long)exp);
    }
}

// xorshift RNG (deterministic)
static uint64_t g_rng = 0x9E3779B97F4A7C15ULL ^ 0x1234567ULL;
static uint32_t rng_next() {
    g_rng ^= g_rng << 13;
    g_rng ^= g_rng >> 7;
    g_rng ^= g_rng << 17;
    return (uint32_t)(g_rng >> 16);
}
static int rng_range(int n) { return n <= 1 ? 0 : (int)(rng_next() % (uint32_t)n); }

// ============================================================================
// Minimal coroutine scheduler
// ============================================================================
struct Task {
    ucontext_t ctx;
    std::vector<char> stack;
    std::function<void()> fn;
    bool done = false;
};
static const size_t STACK_SZ = 1 << 20;
static ucontext_t g_sched_ctx;
static Task* g_cur_task = nullptr;
static std::vector<Task*> g_tasks;
static Task* g_controller = nullptr;

static void task_trampoline() {
    Task* t = g_cur_task;
    t->fn();
    t->done = true;
    swapcontext(&t->ctx, &g_sched_ctx);
    // never resumed again
    for (;;) {}
}

static Task* spawn_task(std::function<void()> fn) {
    Task* t = new Task();
    t->fn = std::move(fn);
    t->stack.resize(STACK_SZ);
    getcontext(&t->ctx);
    t->ctx.uc_stack.ss_sp = t->stack.data();
    t->ctx.uc_stack.ss_size = t->stack.size();
    t->ctx.uc_link = &g_sched_ctx;
    makecontext(&t->ctx, (void (*)())task_trampoline, 0);
    g_tasks.push_back(t);
    return t;
}

static void yield_cycle() {
    swapcontext(&g_cur_task->ctx, &g_sched_ctx);
}

// ============================================================================
// Signal snapshot (taken just before the rising clock edge)
// ============================================================================
struct Snap {
    uint64_t cyc = 0;
    // AXI4-Full (master side outputs + slave side outputs)
    uint32_t awid = 0, awaddr = 0, awlen = 0, awsize = 0, awburst = 0, awlock = 0;
    bool awvalid = false, awready = false;
    uint64_t wdata = 0;
    uint32_t wstrb = 0; bool wlast = false, wvalid = false, wready = false;
    uint32_t bid = 0, bresp = 0; bool bvalid = false, bready = false;
    uint32_t arid = 0, araddr = 0, arlen = 0, arsize = 0, arburst = 0, arlock = 0;
    bool arvalid = false, arready = false;
    uint32_t rid = 0, rresp = 0; uint64_t rdata = 0; bool rlast = false, rvalid = false, rready = false;
    // AXI4-Lite
    uint32_t axil_awaddr = 0; bool axil_awvalid = false, axil_awready = false;
    uint32_t axil_wdata = 0, axil_wstrb = 0; bool axil_wvalid = false, axil_wready = false;
    uint32_t axil_bresp = 0; bool axil_bvalid = false, axil_bready = false;
    uint32_t axil_araddr = 0; bool axil_arvalid = false, axil_arready = false;
    uint32_t axil_rdata = 0, axil_rresp = 0; bool axil_rvalid = false, axil_rready = false;
};
static Snap snap;
static Snap prev_snap;
static bool g_have_prev = false;

static void take_snap() {
    snap.cyc = g_cycle;
    snap.awid = dut->s_axi_awid; snap.awaddr = dut->s_axi_awaddr;
    snap.awlen = dut->s_axi_awlen; snap.awsize = dut->s_axi_awsize;
    snap.awburst = dut->s_axi_awburst; snap.awlock = dut->s_axi_awlock;
    snap.awvalid = dut->s_axi_awvalid; snap.awready = dut->s_axi_awready;
    snap.wdata = dut->s_axi_wdata; snap.wstrb = dut->s_axi_wstrb;
    snap.wlast = dut->s_axi_wlast; snap.wvalid = dut->s_axi_wvalid; snap.wready = dut->s_axi_wready;
    snap.bid = dut->s_axi_bid; snap.bresp = dut->s_axi_bresp;
    snap.bvalid = dut->s_axi_bvalid; snap.bready = dut->s_axi_bready;
    snap.arid = dut->s_axi_arid; snap.araddr = dut->s_axi_araddr;
    snap.arlen = dut->s_axi_arlen; snap.arsize = dut->s_axi_arsize;
    snap.arburst = dut->s_axi_arburst; snap.arlock = dut->s_axi_arlock;
    snap.arvalid = dut->s_axi_arvalid; snap.arready = dut->s_axi_arready;
    snap.rid = dut->s_axi_rid; snap.rdata = dut->s_axi_rdata; snap.rresp = dut->s_axi_rresp;
    snap.rlast = dut->s_axi_rlast; snap.rvalid = dut->s_axi_rvalid; snap.rready = dut->s_axi_rready;

    snap.axil_awaddr = dut->s_axil_awaddr; snap.axil_awvalid = dut->s_axil_awvalid;
    snap.axil_awready = dut->s_axil_awready;
    snap.axil_wdata = dut->s_axil_wdata; snap.axil_wstrb = dut->s_axil_wstrb;
    snap.axil_wvalid = dut->s_axil_wvalid; snap.axil_wready = dut->s_axil_wready;
    snap.axil_bresp = dut->s_axil_bresp; snap.axil_bvalid = dut->s_axil_bvalid;
    snap.axil_bready = dut->s_axil_bready;
    snap.axil_araddr = dut->s_axil_araddr; snap.axil_arvalid = dut->s_axil_arvalid;
    snap.axil_arready = dut->s_axil_arready;
    snap.axil_rdata = dut->s_axil_rdata; snap.axil_rresp = dut->s_axil_rresp;
    snap.axil_rvalid = dut->s_axil_rvalid; snap.axil_rready = dut->s_axil_rready;
}

// ============================================================================
// Protocol monitor
// ============================================================================
struct TxTrack { uint32_t id; int len; int beats; };
static std::deque<TxTrack> mon_awq;
static std::deque<TxTrack> mon_arq;
static long mon_wlast_cnt = 0;
static long mon_b_cnt = 0;
static long mon_axil_aw = 0, mon_axil_w = 0, mon_axil_b = 0;
static long mon_axil_ar = 0, mon_axil_r = 0;
// stall coverage counters (backpressure evidence)
static long cov_aw_stall = 0, cov_w_stall = 0, cov_ar_stall = 0, cov_r_stall = 0;
static long cov_b_stall = 0, cov_axil_b_stall = 0, cov_axil_r_stall = 0;
static long cov_b_total = 0, cov_r_total = 0;
static long cov_w_total = 0, cov_aw_total = 0;

static void monitor_step() {
    const Snap& c = snap;
    if (g_have_prev) {
        const Snap& p = prev_snap;
        // ---- DUT outputs: VALID hold and payload stability ----
        if (p.bvalid && !p.bready) {
            if (!c.bvalid) fail_msg("AXI BVALID dropped before BREADY");
            if (c.bid != p.bid) fail_msg("AXI BID changed while BVALID stalled");
            if (c.bresp != p.bresp) fail_msg("AXI BRESP changed while BVALID stalled");
        }
        if (p.rvalid && !p.rready) {
            if (!c.rvalid) fail_msg("AXI RVALID dropped before RREADY");
            if (c.rid != p.rid) fail_msg("AXI RID changed while RVALID stalled");
            if (c.rdata != p.rdata) fail_msg("AXI RDATA changed while RVALID stalled");
            if (c.rresp != p.rresp) fail_msg("AXI RRESP changed while RVALID stalled");
            if (c.rlast != p.rlast) fail_msg("AXI RLAST changed while RVALID stalled");
        }
        if (p.axil_bvalid && !p.axil_bready) {
            if (!c.axil_bvalid) fail_msg("AXIL BVALID dropped before BREADY");
            if (c.axil_bresp != p.axil_bresp) fail_msg("AXIL BRESP changed while BVALID stalled");
        }
        if (p.axil_rvalid && !p.axil_rready) {
            if (!c.axil_rvalid) fail_msg("AXIL RVALID dropped before RREADY");
            if (c.axil_rdata != p.axil_rdata) fail_msg("AXIL RDATA changed while RVALID stalled");
            if (c.axil_rresp != p.axil_rresp) fail_msg("AXIL RRESP changed while RVALID stalled");
        }
        // ---- master outputs: VALID hold and payload stability ----
        if (p.awvalid && !p.awready) {
            if (!c.awvalid) fail_msg("master dropped AWVALID before AWREADY");
            if (c.awid != p.awid || c.awaddr != p.awaddr || c.awlen != p.awlen ||
                c.awsize != p.awsize || c.awburst != p.awburst || c.awlock != p.awlock)
                fail_msg("master changed AW payload while stalled");
        }
        if (p.wvalid && !p.wready) {
            if (!c.wvalid) fail_msg("master dropped WVALID before WREADY");
            if (c.wdata != p.wdata || c.wstrb != p.wstrb || c.wlast != p.wlast)
                fail_msg("master changed W payload while stalled");
        }
        if (p.arvalid && !p.arready) {
            if (!c.arvalid) fail_msg("master dropped ARVALID before ARREADY");
            if (c.arid != p.arid || c.araddr != p.araddr || c.arlen != p.arlen ||
                c.arsize != p.arsize || c.arburst != p.arburst || c.arlock != p.arlock)
                fail_msg("master changed AR payload while stalled");
        }
        if (p.axil_awvalid && !p.axil_awready) {
            if (!c.axil_awvalid || c.axil_awaddr != p.axil_awaddr)
                fail_msg("master changed/stalled AXIL AW");
        }
        if (p.axil_wvalid && !p.axil_wready) {
            if (!c.axil_wvalid || c.axil_wdata != p.axil_wdata || c.axil_wstrb != p.axil_wstrb)
                fail_msg("master changed/stalled AXIL W");
        }
        if (p.axil_arvalid && !p.axil_arready) {
            if (!c.axil_arvalid || c.axil_araddr != p.axil_araddr)
                fail_msg("master changed/stalled AXIL AR");
        }
    }

    // ---- AXI4-Full write response tracking ----
    if (c.awvalid && !c.awready) cov_aw_stall++;
    if (c.wvalid && !c.wready) cov_w_stall++;
    if (c.arvalid && !c.arready) cov_ar_stall++;
    if (c.rvalid && !c.rready) cov_r_stall++;
    if (c.bvalid && !c.bready) cov_b_stall++;
    if (c.axil_bvalid && !c.axil_bready) cov_axil_b_stall++;
    if (c.axil_rvalid && !c.axil_rready) cov_axil_r_stall++;
    if (c.wvalid && c.wready) cov_w_total++;
    if (c.awvalid && c.awready) cov_aw_total++;
    if (c.rvalid && c.rready) cov_r_total++;
    if (c.bvalid && c.bready) cov_b_total++;
    if (c.awvalid && c.awready) {
        mon_awq.push_back(TxTrack{c.awid, (int)c.awlen, 0});
    }
    if (c.wvalid && c.wready && c.wlast) mon_wlast_cnt++;
    if (c.bvalid && c.bready) {
        if (mon_awq.empty()) {
            fail_msg("B response without an outstanding AW");
        } else {
            TxTrack t = mon_awq.front();
            mon_awq.pop_front();
            if (c.bid != t.id) fail_msg("BID=0x%x != AWID=0x%x", c.bid, t.id);
            if (c.bresp != 0 && c.bresp != 2) fail_msg("BRESP=0x%x not OKAY/SLVERR", c.bresp);
            if (mon_b_cnt >= mon_wlast_cnt)
                fail_msg("B response before the burst's WLAST was accepted");
            mon_b_cnt++;
        }
    }

    // ---- AXI4-Full read data tracking ----
    if (c.arvalid && c.arready) {
        mon_arq.push_back(TxTrack{c.arid, (int)c.arlen, 0});
    }
    if (c.rvalid && c.rready) {
        if (mon_arq.empty()) {
            fail_msg("R beat without an outstanding AR");
        } else {
            TxTrack& t = mon_arq.front();
            bool exp_last = (t.beats == t.len);
            if (c.rid != t.id) fail_msg("RID=0x%x != ARID=0x%x", c.rid, t.id);
            if (c.rresp != 0 && c.rresp != 2) fail_msg("RRESP=0x%x not OKAY/SLVERR", c.rresp);
            if (c.rlast != exp_last)
                fail_msg("RLAST=%d at beat %d of ARLEN=%d", (int)c.rlast, t.beats, t.len);
            if (c.rlast) mon_arq.pop_front();
            else t.beats++;
        }
    }

    // ---- AXI4-Lite response tracking ----
    if (c.axil_awvalid && c.axil_awready) mon_axil_aw++;
    if (c.axil_wvalid && c.axil_wready) mon_axil_w++;
    if (c.axil_arvalid && c.axil_arready) mon_axil_ar++;
    if (c.axil_bvalid && c.axil_bready) {
        if (!(mon_axil_aw > mon_axil_b && mon_axil_w > mon_axil_b))
            fail_msg("AXIL B response before AW+W handshakes");
        if (c.axil_bresp != 0 && c.axil_bresp != 2)
            fail_msg("AXIL BRESP=0x%x not OKAY/SLVERR", c.axil_bresp);
        mon_axil_b++;
    }
    if (c.axil_rvalid && c.axil_rready) {
        if (!(mon_axil_ar > mon_axil_r)) fail_msg("AXIL R response without AR");
        if (c.axil_rresp != 0 && c.axil_rresp != 2)
            fail_msg("AXIL RRESP=0x%x not OKAY/SLVERR", c.axil_rresp);
        mon_axil_r++;
    }

    prev_snap = snap;
    g_have_prev = true;
}

// ============================================================================
// Futures / commands
// ============================================================================
struct Future {
    bool done = false;
    // AXI4-Full write
    uint8_t bresp = 0;
    uint8_t bid = 0;
    // AXI4-Full read
    std::vector<uint64_t> rdata;
    std::vector<uint8_t> rresp;
    uint8_t rid = 0;
    // AXI4-Lite
    uint8_t axil_bresp = 0;
    uint32_t axil_rdata = 0;
    uint8_t axil_rresp = 0;
};
using FutP = std::shared_ptr<Future>;

struct WriteCmd {
    uint32_t addr = 0;
    uint8_t id = 0;
    uint8_t awlen = 0;
    uint8_t awsize = 3;
    uint8_t awburst = 1;
    uint8_t awlock = 0;
    std::vector<uint64_t> data;   // W beats actually sent (WLAST on last)
    int wstrb_err_at = -1;
    uint8_t wstrb_val = 0;
    int aw_delay = 0;
    int w_delay = 0;
    int w_gap_prob = 0;
    int bready_prob = 100;
    FutP fut;
    // driver runtime state (pipelined transactions)
    bool aw_sent = false;
    bool w_done = false;
    int aw_wait = 0;
    int w_gap = 0;
    int w_beat = 0;
    int last_idx = -1;
};

struct ReadCmd {
    uint32_t addr = 0;
    uint8_t id = 0;
    uint8_t len = 0;
    uint8_t arsize = 3;
    uint8_t arburst = 1;
    uint8_t arlock = 0;
    int ar_delay = 0;
    int rready_prob = 100;
    FutP fut;
    // driver runtime state
    int beats = 0;
};

struct AxilCmd {
    bool write = true;
    uint32_t addr = 0;
    uint32_t data = 0;
    uint8_t strb = 0xF;
    int aw_delay = 0;
    int w_delay = 0;
    int ar_delay = 0;
    int bready_prob = 100;
    int rready_prob = 100;
    FutP fut;
};

// ============================================================================
// AXI4-Full write master driver
// ============================================================================
// The write driver pipelines up to WR_MAX_PIPE bursts: the AW channel is
// presented one burst at a time while the W channel streams beats in the same
// burst order.  AWVALID is held until AWREADY (the DUT applies backpressure
// while a burst is in flight), and W beats may run ahead of AW (W-before-AW,
// buffered by the DUT frontend FIFO).  This exercises AWREADY/WREADY
// backpressure and VALID-hold rules on both sides.
static std::deque<std::shared_ptr<WriteCmd>> write_q;
static std::deque<std::shared_ptr<WriteCmd>> wr_pipe;
static const int WR_MAX_PIPE = 8;

static void wr_drive() {
    std::shared_ptr<WriteCmd> awc = nullptr, wc = nullptr;
    for (auto& c : wr_pipe) {
        if (!awc && !c->aw_sent) awc = c;
        if (!wc && !c->w_done) wc = c;
        if (awc && wc) break;
    }
    bool awv = awc && (awc->aw_wait == 0);
    dut->s_axi_awvalid = awv ? 1 : 0;
    if (awv) {
        const WriteCmd& c = *awc;
        dut->s_axi_awid = c.id;
        dut->s_axi_awaddr = c.addr;
        dut->s_axi_awlen = c.awlen;
        dut->s_axi_awsize = c.awsize;
        dut->s_axi_awburst = c.awburst;
        dut->s_axi_awlock = c.awlock;
    }
    bool wv = wc && (wc->w_gap == 0) && (wc->w_beat <= wc->last_idx);
    dut->s_axi_wvalid = wv ? 1 : 0;
    if (wv) {
        const WriteCmd& c = *wc;
        dut->s_axi_wdata = c.data[(size_t)wc->w_beat];
        dut->s_axi_wstrb = (wc->w_beat == c.wstrb_err_at) ? c.wstrb_val : 0xFF;
        dut->s_axi_wlast = (wc->w_beat == wc->last_idx) ? 1 : 0;
    }
    int bprob = wr_pipe.empty() ? 100 : wr_pipe.front()->bready_prob;
    dut->s_axi_bready = ((int)(rng_next() % 100) < bprob) ? 1 : 0;
}

static void wr_update() {
    while ((int)wr_pipe.size() < WR_MAX_PIPE && !write_q.empty()) {
        auto c = write_q.front();
        write_q.pop_front();
        c->aw_sent = false;
        c->w_done = false;
        c->aw_wait = c->aw_delay;
        c->w_gap = c->w_delay;
        c->w_beat = 0;
        c->last_idx = (int)c->data.size() - 1;
        if (c->last_idx < 0) c->w_done = true;
        wr_pipe.push_back(c);
    }
    if (wr_pipe.empty()) return;
    std::shared_ptr<WriteCmd> awc = nullptr, wc = nullptr;
    for (auto& c : wr_pipe) {
        if (!awc && !c->aw_sent) awc = c;
        if (!wc && !c->w_done) wc = c;
        if (awc && wc) break;
    }
    if (awc) {
        if (awc->aw_wait > 0) awc->aw_wait--;
        if (snap.awvalid && snap.awready) awc->aw_sent = true;
    }
    if (wc) {
        if (snap.wvalid && snap.wready) {
            wc->w_beat++;
            if (wc->w_beat > wc->last_idx) wc->w_done = true;
            else if (wc->w_gap_prob > 0 && (int)(rng_next() % 100) < wc->w_gap_prob)
                wc->w_gap = 1 + (int)(rng_next() % 3);
        } else if (wc->w_gap > 0) {
            wc->w_gap--;
        }
    }
    if (snap.bvalid && snap.bready) {
        auto c = wr_pipe.front();
        c->fut->bresp = (uint8_t)snap.bresp;
        c->fut->bid = (uint8_t)snap.bid;
        c->fut->done = true;
        wr_pipe.pop_front();
    }
}

// ============================================================================
// AXI4-Full read master driver
// ============================================================================
// The read driver presents the next AR as soon as the previous AR handshake
// happened (even while its R data is still being received), so ARVALID is held
// while ARREADY is low (single outstanding read backpressure in the DUT) and
// RREADY is randomized per received beat.
static std::deque<std::shared_ptr<ReadCmd>> read_q;
static std::shared_ptr<ReadCmd> rd_ar;   // presented / waiting for AR handshake
static std::shared_ptr<ReadCmd> rd_rx;   // receiving R beats

static void rd_drive() {
    bool arv = rd_ar && (rd_ar->ar_delay == 0);
    dut->s_axi_arvalid = arv ? 1 : 0;
    if (arv) {
        const ReadCmd& c = *rd_ar;
        dut->s_axi_arid = c.id;
        dut->s_axi_araddr = c.addr;
        dut->s_axi_arlen = c.len;
        dut->s_axi_arsize = c.arsize;
        dut->s_axi_arburst = c.arburst;
        dut->s_axi_arlock = c.arlock;
    }
    int prob = rd_rx ? rd_rx->rready_prob : 100;
    int rdy;
    if (g_rready_override < 0) rdy = ((int)(rng_next() % 100) < prob) ? 1 : 0;
    else rdy = (g_rready_override != 0) ? 1 : 0;
    dut->s_axi_rready = (rd_rx && rdy) ? 1 : 0;
}

static void rd_update() {
    if (!rd_ar && !read_q.empty()) {
        rd_ar = read_q.front();
        read_q.pop_front();
        rd_ar->beats = 0;
    }
    if (rd_ar && rd_ar->ar_delay > 0) rd_ar->ar_delay--;
    if (rd_ar && snap.arvalid && snap.arready) {
        if (rd_rx) fail_msg("DUT accepted AR while a read burst was still outstanding");
        rd_rx = rd_ar;
        rd_ar.reset();
        rd_rx->beats = 0;
        if (!read_q.empty()) {
            rd_ar = read_q.front();
            read_q.pop_front();
            rd_ar->beats = 0;
        }
    }
    if (rd_rx && snap.rvalid && snap.rready) {
        ReadCmd& c = *rd_rx;
        c.fut->rdata.push_back(snap.rdata);
        c.fut->rresp.push_back((uint8_t)snap.rresp);
        c.fut->rid = (uint8_t)snap.rid;
        int total = (int)c.len + 1;
        c.beats++;
        if (c.beats >= total || snap.rlast) {
            c.fut->done = true;
            rd_rx.reset();
            if (!rd_ar && !read_q.empty()) {
                rd_ar = read_q.front();
                read_q.pop_front();
                rd_ar->beats = 0;
            }
        }
    }
}

// ============================================================================
// AXI4-Lite master driver
// ============================================================================
static std::deque<std::shared_ptr<AxilCmd>> axil_q;
struct AxilDrv {
    std::shared_ptr<AxilCmd> cmd;
    bool active = false, aw_done = false, w_done = false, ar_done = false;
    int aw_wait = 0, w_wait = 0, ar_wait = 0;
};
static AxilDrv ax;

static void axil_drive() {
    if (!ax.active) {
        dut->s_axil_awvalid = 0;
        dut->s_axil_wvalid = 0;
        dut->s_axil_arvalid = 0;
        dut->s_axil_bready = 1;
        dut->s_axil_rready = 1;
        return;
    }
    const AxilCmd& c = *ax.cmd;
    if (c.write) {
        bool awv = !ax.aw_done && (ax.aw_wait == 0);
        bool wv = !ax.w_done && (ax.w_wait == 0);
        dut->s_axil_awvalid = awv ? 1 : 0;
        if (awv) {
            dut->s_axil_awaddr = c.addr;
            dut->s_axil_awprot = 0;
        }
        dut->s_axil_wvalid = wv ? 1 : 0;
        if (wv) {
            dut->s_axil_wdata = c.data;
            dut->s_axil_wstrb = c.strb;
        }
        dut->s_axil_bready = ((int)(rng_next() % 100) < c.bready_prob) ? 1 : 0;
        dut->s_axil_arvalid = 0;
        dut->s_axil_rready = 0;
    } else {
        bool arv = !ax.ar_done && (ax.ar_wait == 0);
        dut->s_axil_arvalid = arv ? 1 : 0;
        if (arv) {
            dut->s_axil_araddr = c.addr;
            dut->s_axil_arprot = 0;
        }
        dut->s_axil_rready = ((int)(rng_next() % 100) < c.rready_prob) ? 1 : 0;
        dut->s_axil_awvalid = 0;
        dut->s_axil_wvalid = 0;
        dut->s_axil_bready = 0;
    }
}

static void axil_update() {
    if (!ax.active) {
        if (!axil_q.empty()) {
            ax.cmd = axil_q.front();
            axil_q.pop_front();
            ax.active = true;
            ax.aw_done = false;
            ax.w_done = false;
            ax.ar_done = false;
            ax.aw_wait = ax.cmd->aw_delay;
            ax.w_wait = ax.cmd->w_delay;
            ax.ar_wait = ax.cmd->ar_delay;
        }
        return;
    }
    AxilCmd& c = *ax.cmd;
    if (c.write) {
        if (!ax.aw_done && ax.aw_wait > 0) ax.aw_wait--;
        if (!ax.w_done && ax.w_wait > 0) ax.w_wait--;
        if (snap.axil_awvalid && snap.axil_awready) ax.aw_done = true;
        if (snap.axil_wvalid && snap.axil_wready) ax.w_done = true;
        if (snap.axil_bvalid && snap.axil_bready) {
            c.fut->axil_bresp = (uint8_t)snap.axil_bresp;
            c.fut->done = true;
            ax.active = false;
        }
    } else {
        if (!ax.ar_done && ax.ar_wait > 0) ax.ar_wait--;
        if (snap.axil_arvalid && snap.axil_arready) ax.ar_done = true;
        if (snap.axil_rvalid && snap.axil_rready) {
            c.fut->axil_rdata = snap.axil_rdata;
            c.fut->axil_rresp = (uint8_t)snap.axil_rresp;
            c.fut->done = true;
            ax.active = false;
        }
    }
}

// ============================================================================
// Scheduler / clocking
// ============================================================================
static void do_cycle() {
    dut->eval();           // settle combinational logic (clk low)
    take_snap();           // values seen by the rising edge
    monitor_step();
    dut->aclk = 1;
    dut->eval();
    dut->aclk = 0;
    dut->eval();
    g_cycle++;
    // Independent SGM core clock: one full sgm_clk period every 6 aclk cycles.
    g_sgm_clk_div++;
    if (g_sgm_clk_div >= 6) {
        g_sgm_clk_div = 0;
        dut->sgm_clk = !dut->sgm_clk;
        dut->eval();
    }
}

static void run_scheduler() {
    while (true) {
        bool any = false;
        for (Task* t : g_tasks) {
            if (t->done) continue;
            any = true;
            g_cur_task = t;
            swapcontext(&g_sched_ctx, &t->ctx);
        }
        if (!any) break;
        do_cycle();
        if (g_controller && g_controller->done) break;
        if (g_cycle > g_max_cycles) {
            fail_msg("global simulation timeout (%llu cycles)", (unsigned long long)g_max_cycles);
            break;
        }
    }
}

// ============================================================================
// Blocking helper API used by the test controller
// ============================================================================
static const uint32_t INPUT_BASE  = 0x01000000u;
static const uint32_t OUTPUT_BASE = 0x02000000u;

enum {
    CSR_CTRL = 0x00, CSR_STATUS = 0x04, CSR_CONF_THRESH = 0x08,
    CSR_BACKEND_CFG = 0x0C, CSR_FILL_MAX_DIST = 0x10, CSR_FRAME_COUNT = 0x14,
    CSR_CAP0 = 0x18, CSR_CAP1 = 0x1C, CSR_CAP2 = 0x20, CSR_ERR_INFO = 0x24
};
enum {
    ST_BUSY = 1 << 0, ST_DONE = 1 << 1, ST_PROTO = 1 << 2,
    ST_OVER = 1 << 3, ST_UNDER = 1 << 4, ST_ABORT = 1 << 5
};
static const uint8_t RESP_OKAY = 0;
static const uint8_t RESP_SLVERR = 2;

static void wait_cycles(int n) {
    for (int i = 0; i < n; i++) yield_cycle();
}

static void wait_fut(const FutP& f, const char* what, int max_cycles = 3000000) {
    int c = 0;
    while (!f->done) {
        if (++c > max_cycles) {
            fail_msg("timeout waiting for %s", what);
            return;
        }
        yield_cycle();
    }
}

struct WriteOpts {
    int awsize = 3, awburst = 1, awlock = 0;
    int aw_delay = 0, w_delay = 0;
    int w_gap_prob = 0, bready_prob = 100;
    int wstrb_err_at = -1;
    int wstrb_val = 0;
};

static FutP issue_write(uint32_t addr, uint32_t id, int awlen,
                        const std::vector<uint64_t>& data,
                        const WriteOpts& o = WriteOpts()) {
    FutP f = std::make_shared<Future>();
    auto c = std::make_shared<WriteCmd>();
    c->addr = addr;
    c->id = (uint8_t)id;
    c->awlen = (uint8_t)awlen;
    c->awsize = (uint8_t)o.awsize;
    c->awburst = (uint8_t)o.awburst;
    c->awlock = (uint8_t)o.awlock;
    c->data = data;
    c->wstrb_err_at = o.wstrb_err_at;
    c->wstrb_val = (uint8_t)o.wstrb_val;
    c->aw_delay = o.aw_delay;
    c->w_delay = o.w_delay;
    c->w_gap_prob = o.w_gap_prob;
    c->bready_prob = o.bready_prob;
    c->fut = f;
    write_q.push_back(c);
    return f;
}

struct ReadOpts {
    int arsize = 3, arburst = 1, arlock = 0;
    int ar_delay = 0;
    int rready_prob = 100;
};

static FutP issue_read(uint32_t addr, uint32_t id, int arlen,
                       const ReadOpts& o = ReadOpts()) {
    FutP f = std::make_shared<Future>();
    auto c = std::make_shared<ReadCmd>();
    c->addr = addr;
    c->id = (uint8_t)id;
    c->len = (uint8_t)arlen;
    c->arsize = (uint8_t)o.arsize;
    c->arburst = (uint8_t)o.arburst;
    c->arlock = (uint8_t)o.arlock;
    c->ar_delay = o.ar_delay;
    c->rready_prob = o.rready_prob;
    c->fut = f;
    read_q.push_back(c);
    return f;
}

static FutP axil_write_f(uint32_t addr, uint32_t data, uint32_t strb = 0xF,
                         int aw_delay = 0, int w_delay = 0, int bready_prob = 100) {
    FutP f = std::make_shared<Future>();
    auto c = std::make_shared<AxilCmd>();
    c->write = true;
    c->addr = addr;
    c->data = data;
    c->strb = (uint8_t)strb;
    c->aw_delay = aw_delay;
    c->w_delay = w_delay;
    c->bready_prob = bready_prob;
    c->fut = f;
    axil_q.push_back(c);
    wait_fut(f, "axil write");
    return f;
}
static void axil_write(uint32_t addr, uint32_t data, uint32_t strb = 0xF) {
    FutP f = axil_write_f(addr, data, strb);
    g_checks++;
    if (f->axil_bresp != RESP_OKAY)
        fail_msg("AXIL write addr=0x%02x BRESP=0x%x", addr, f->axil_bresp);
}
static uint32_t axil_read(uint32_t addr, uint8_t* rresp = nullptr,
                          int ar_delay = 0, int rready_prob = 100) {
    FutP f = std::make_shared<Future>();
    auto c = std::make_shared<AxilCmd>();
    c->write = false;
    c->addr = addr;
    c->ar_delay = ar_delay;
    c->rready_prob = rready_prob;
    c->fut = f;
    axil_q.push_back(c);
    wait_fut(f, "axil read");
    if (rresp) *rresp = f->axil_rresp;
    return f->axil_rdata;
}

// ============================================================================
// Test helpers
// ============================================================================
static uint32_t g_fc_expected = 0;

static void clear_status() {
    axil_write(CSR_STATUS, 0x3E);
    wait_cycles(3);
}

static uint32_t read_status() { return axil_read(CSR_STATUS); }

static void expect_status(const char* what, uint32_t mask, uint32_t val) {
    uint32_t s = read_status();
    g_checks++;
    if ((s & mask) != val)
        fail_msg("%s: STATUS=0x%02x (mask 0x%02x expected 0x%02x)", what, s, mask, val);
}

static void wait_busy_state(bool busy, const char* what, int max_reads = 3000) {
    for (int i = 0; i < max_reads; i++) {
        uint32_t s = read_status();
        if (((s & ST_BUSY) != 0) == busy) return;
    }
    fail_msg("%s: BUSY did not become %d", what, busy ? 1 : 0);
}

static void wait_flush_settle() {
    wait_busy_state(false, "flush idle");
    wait_cycles(12);
}

static void w1c_expect_zero(const char* what) {
    axil_write(CSR_STATUS, 0x3E);
    wait_cycles(3);
    uint32_t s = read_status();
    g_checks++;
    if ((s & 0x3E) != 0) fail_msg("%s: STATUS sticky bits not cleared: 0x%02x", what, s);
}

static uint64_t stub_expected(uint16_t p, uint8_t th, uint8_t cfg, uint16_t fmd) {
    uint32_t l = p & 0xFFu;
    uint32_t r = (p >> 8) & 0xFFu;
    uint32_t di = l;
    uint32_t ds = (l << 8) | r;
    uint32_t c = (r ^ th) & 0xFFu;
    uint32_t vr = (c >= th) ? 1u : 0u;
    uint32_t vf = (vr && (cfg & 2u)) ? 1u : 0u;
    uint32_t df = (ds ^ (((uint32_t)(cfg & 0xFu) << 12) | (fmd & 0xFFFu))) & 0xFFFFu;
    return ((uint64_t)df << 48) | ((uint64_t)vf << 41) | ((uint64_t)vr << 40) |
           ((uint64_t)c << 32) | ((uint64_t)ds << 16) | (uint64_t)di;
}

static std::vector<uint64_t> load_hex(const char* path) {
    std::vector<uint64_t> v;
    FILE* f = fopen(path, "r");
    if (!f) {
        fail_msg("cannot open %s", path);
        return v;
    }
    char buf[256];
    while (fgets(buf, sizeof(buf), f)) {
        char* p = buf;
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
        if (*p == '\0' || *p == '/' || *p == '%' || *p == '#') continue;
        unsigned long long x = strtoull(p, nullptr, 16);
        v.push_back((uint64_t)x);
    }
    fclose(f);
    return v;
}

static std::vector<int> random_bursts(int total, int max_burst, int min_burst = 1) {
    std::vector<int> v;
    int rem = total;
    if (max_burst < min_burst) max_burst = min_burst;
    while (rem > 0) {
        int hi = std::min(rem, max_burst);
        int n;
        if ((rng_next() % 4) == 0 || hi == min_burst) n = hi;
        else n = min_burst + rng_range(hi - min_burst + 1);
        v.push_back(n);
        rem -= n;
    }
    return v;
}

struct FrameOpts {
    int max_burst = 64;
    int w_before_aw_prob = 0;
    int aw_delay_max = 0;
    int w_gap_prob = 0;
    int bready_prob = 100;
    int rready_prob = 100;
    int ar_delay_max = 0;
    bool sequential_writes_first = false;
};

// Issue all write bursts (total = pix.size()) and read bursts, wait for all.
static bool run_frame(const std::vector<uint16_t>& pix, const FrameOpts& o,
                      std::vector<uint64_t>& got) {
    int total = (int)pix.size();
    std::vector<int> wb = random_bursts(total, o.max_burst);
    std::vector<int> rb = random_bursts(total, o.max_burst);
    std::vector<FutP> wf, rf;
    int off = 0;
    for (int n : wb) {
        std::vector<uint64_t> d((size_t)n);
        for (int i = 0; i < n; i++) d[(size_t)i] = (uint64_t)pix[(size_t)(off + i)];
        WriteOpts wo;
        wo.w_gap_prob = o.w_gap_prob;
        wo.bready_prob = o.bready_prob;
        if (o.w_before_aw_prob > 0 && (int)(rng_next() % 100) < o.w_before_aw_prob) {
            // send all W beats before AW (aw_delay large enough for the burst)
            wo.aw_delay = std::min(n, 250) + rng_range(4);
            wo.w_delay = 0;
        } else if (o.aw_delay_max > 0) {
            wo.aw_delay = rng_range(o.aw_delay_max + 1);
            wo.w_delay = rng_range(o.aw_delay_max + 1);
        }
        wf.push_back(issue_write(INPUT_BASE, (uint32_t)(rng_next() & 0xFu), n - 1, d, wo));
        off += n;
    }
    bool ok = true;
    auto wait_writes = [&]() {
        for (auto& f : wf) {
            wait_fut(f, "frame write");
            if (f->bresp != RESP_OKAY) {
                fail_msg("frame write BRESP=0x%x", f->bresp);
                ok = false;
            }
        }
    };
    // Sequential mode: finish all input writes (all B responses) before any
    // output read is issued (works only when the small frame fits in the
    // input/output buffering, i.e. the 32x12 configuration).
    if (o.sequential_writes_first) wait_writes();
    for (int n : rb) {
        ReadOpts ro;
        ro.rready_prob = o.rready_prob;
        if (o.ar_delay_max > 0) ro.ar_delay = rng_range(o.ar_delay_max + 1);
        rf.push_back(issue_read(OUTPUT_BASE, (uint32_t)(rng_next() & 0xFu), n - 1, ro));
        off += n;
    }
    if (!o.sequential_writes_first) wait_writes();
    got.clear();
    got.reserve((size_t)total);
    for (auto& f : rf) {
        wait_fut(f, "frame read");
        for (size_t i = 0; i < f->rdata.size(); i++) {
            got.push_back(f->rdata[i]);
            if (i < f->rresp.size() && f->rresp[i] != RESP_OKAY) {
                fail_msg("frame read RRESP=0x%x at beat %zu", f->rresp[i], i);
                ok = false;
            }
        }
    }
    if ((int)got.size() != total) {
        fail_msg("frame read got %zu output beats, expected %d", got.size(), total);
        ok = false;
    }
    return ok;
}

// After a completed data frame: check DONE/BUSY/FRAME_COUNT, then W1C DONE.
static void check_frame_complete(const char* what) {
    wait_cycles(8);
    uint32_t s = read_status();
    g_checks++;
    if (s & ST_BUSY) fail_msg("%s: BUSY still set after frame", what);
    if (!(s & ST_DONE)) fail_msg("%s: DONE not set after frame", what);
    if (s & (ST_PROTO | ST_OVER | ST_UNDER | ST_ABORT))
        fail_msg("%s: unexpected error bits STATUS=0x%02x", what, s);
    g_fc_expected++;
    uint32_t fc = axil_read(CSR_FRAME_COUNT);
    check_eq_u64("FRAME_COUNT", fc, g_fc_expected);
    axil_write(CSR_STATUS, ST_DONE);
    wait_cycles(3);
    s = read_status();
    g_checks++;
    if (s & ST_DONE) fail_msg("%s: DONE not cleared by W1C", what);
}

// ============================================================================
// Tests
// ============================================================================
static void test_csr() {
    printf("[TEST] AXI4-Lite CSR: reset defaults / RW / WSTRB / RO / errors / AW-W order\n");
    check_eq_u64("CTRL reset", axil_read(CSR_CTRL), 0);
    check_eq_u64("STATUS reset", axil_read(CSR_STATUS), 0);
    check_eq_u64("CONF_THRESH reset", axil_read(CSR_CONF_THRESH), 8);
    check_eq_u64("BACKEND_CFG reset", axil_read(CSR_BACKEND_CFG), 3);
    check_eq_u64("FILL_MAX_DIST reset", axil_read(CSR_FILL_MAX_DIST), 0);
    check_eq_u64("FRAME_COUNT reset", axil_read(CSR_FRAME_COUNT), 0);
    uint32_t exp_cap0 = ((uint32_t)IMG_H_CFG << 16) | (uint32_t)IMG_W_CFG;
 uint32_t exp_cap1 = (0x01u << 24) | (0u << 16) | (4u << 8) | (uint32_t)SGM_MAX_DEPTH_W;
    uint32_t exp_cap2 = (0u << 16) | (4u << 8) | 8u;
    check_eq_u64("CAP0", axil_read(CSR_CAP0), exp_cap0);
    check_eq_u64("CAP1", axil_read(CSR_CAP1), exp_cap1);
    check_eq_u64("CAP2", axil_read(CSR_CAP2), exp_cap2);
    check_eq_u64("ERR_INFO reset", axil_read(CSR_ERR_INFO), 0);

    // RW + WSTRB
    axil_write(CSR_CONF_THRESH, 0xAB);
    check_eq_u64("CONF_THRESH RW", axil_read(CSR_CONF_THRESH), 0xAB);
    axil_write(CSR_CONF_THRESH, 0x11223344, 0xE);
    check_eq_u64("CONF_THRESH WSTRB upper ignored", axil_read(CSR_CONF_THRESH), 0xAB);
    axil_write(CSR_CONF_THRESH, 0x0000005A, 0x1);
    check_eq_u64("CONF_THRESH WSTRB byte0", axil_read(CSR_CONF_THRESH), 0x5A);
    axil_write(CSR_CONF_THRESH, 0xFFFFFFFF, 0xF);
    check_eq_u64("CONF_THRESH 8-bit", axil_read(CSR_CONF_THRESH), 0xFF);
    axil_write(CSR_CONF_THRESH, 0x00, 0x0);
    check_eq_u64("CONF_THRESH WSTRB=0", axil_read(CSR_CONF_THRESH), 0xFF);

    axil_write(CSR_BACKEND_CFG, 0xFFFFFFFF);
    check_eq_u64("BACKEND_CFG mask", axil_read(CSR_BACKEND_CFG), 0x0F);
    axil_write(CSR_BACKEND_CFG, 0x0, 0xE);
    check_eq_u64("BACKEND_CFG WSTRB", axil_read(CSR_BACKEND_CFG), 0x0F);
    axil_write(CSR_BACKEND_CFG, 0x05, 0x1);
    check_eq_u64("BACKEND_CFG byte0", axil_read(CSR_BACKEND_CFG), 0x05);

    axil_write(CSR_FILL_MAX_DIST, 0xFFFFFABC, 0x3);
    check_eq_u64("FILL_MAX_DIST mask", axil_read(CSR_FILL_MAX_DIST), 0xABC);
    axil_write(CSR_FILL_MAX_DIST, 0x12345000, 0xC);
    check_eq_u64("FILL_MAX_DIST WSTRB high ignored", axil_read(CSR_FILL_MAX_DIST), 0xABC);
    axil_write(CSR_FILL_MAX_DIST, 0x11, 0x1);
    check_eq_u64("FILL_MAX_DIST byte0", axil_read(CSR_FILL_MAX_DIST), 0xA11);
    axil_write(CSR_FILL_MAX_DIST, 0x500, 0x2);
    check_eq_u64("FILL_MAX_DIST byte1", axil_read(CSR_FILL_MAX_DIST), 0x511);

    // RO writes ignored, OKAY response
    uint32_t ro_addr[5] = {CSR_FRAME_COUNT, CSR_CAP0, CSR_CAP1, CSR_CAP2, CSR_ERR_INFO};
    uint32_t ro_before[5];
    for (int i = 0; i < 5; i++) ro_before[i] = axil_read(ro_addr[i]);
    for (int i = 0; i < 5; i++) {
        FutP f = axil_write_f(ro_addr[i], 0xDEADBEEF);
        check_eq_u64("RO write BRESP OKAY", f->axil_bresp, RESP_OKAY);
    }
    for (int i = 0; i < 5; i++)
        check_eq_u64("RO write ignored", axil_read(ro_addr[i]), ro_before[i]);

    // CTRL reserved bits / WSTRB must not trigger a pulse
    axil_write(CSR_CTRL, 0xFFFFFFF8);
    wait_cycles(4);
    check_eq_u64("CTRL read 0", axil_read(CSR_CTRL), 0);
    expect_status("CTRL reserved write no start", ST_BUSY | ST_PROTO, 0);

    // unaligned -> SLVERR, read data 0, write ignored
    uint32_t unaligned[] = {0x01, 0x02, 0x03, 0x05, 0x06, 0x07, 0x09, 0x0A, 0x0B,
                            0x0D, 0x15, 0x19, 0x1D, 0x21, 0x25};
    uint32_t conf_before = axil_read(CSR_CONF_THRESH);
    for (uint32_t a : unaligned) {
        uint8_t rr = 0;
        uint32_t d = axil_read(a, &rr);
        g_checks++;
        if (rr != RESP_SLVERR) fail_msg("unaligned read 0x%02x RRESP=0x%x", a, rr);
        if (d != 0) fail_msg("unaligned read 0x%02x RDATA=0x%x", a, d);
        FutP f = axil_write_f(a, 0xFFFFFFFF);
        g_checks++;
        if (f->axil_bresp != RESP_SLVERR) fail_msg("unaligned write 0x%02x BRESP=0x%x", a, f->axil_bresp);
    }
    check_eq_u64("unaligned writes ignored", axil_read(CSR_CONF_THRESH), conf_before);

    // aligned but unmapped -> SLVERR (per docs/INTERFACES.md)
    uint32_t unmapped[] = {0x28, 0x2C, 0x30, 0x40, 0x80, 0xFC};
    for (uint32_t a : unmapped) {
        uint8_t rr = 0;
        uint32_t d = axil_read(a, &rr);
        g_checks++;
        if (rr != RESP_SLVERR) fail_msg("unmapped read 0x%02x RRESP=0x%x", a, rr);
        if (d != 0) fail_msg("unmapped read 0x%02x RDATA=0x%x", a, d);
        FutP f = axil_write_f(a, 0x12345678);
        g_checks++;
        if (f->axil_bresp != RESP_SLVERR) fail_msg("unmapped write 0x%02x BRESP=0x%x", a, f->axil_bresp);
    }

    // AW/W order variations + random BREADY backpressure
    FutP f1 = axil_write_f(CSR_CONF_THRESH, 0x11, 0xF, /*aw_delay*/ 4, /*w_delay*/ 0, /*bready*/ 100);
    check_eq_u64("AXIL W-before-AW OK", f1->axil_bresp, RESP_OKAY);
    check_eq_u64("AXIL W-before-AW data", axil_read(CSR_CONF_THRESH), 0x11);
    FutP f2 = axil_write_f(CSR_CONF_THRESH, 0x22, 0xF, 0, 4, 100);
    check_eq_u64("AXIL AW-before-W OK", f2->axil_bresp, RESP_OKAY);
    check_eq_u64("AXIL AW-before-W data", axil_read(CSR_CONF_THRESH), 0x22);
    FutP f3 = axil_write_f(CSR_CONF_THRESH, 0x33, 0xF, 2, 1, 30);
    check_eq_u64("AXIL random BREADY OK", f3->axil_bresp, RESP_OKAY);
    check_eq_u64("AXIL random BREADY data", axil_read(CSR_CONF_THRESH, nullptr, 0, 30), 0x33);

    // restore defaults
    axil_write(CSR_CONF_THRESH, 8);
    axil_write(CSR_BACKEND_CFG, 3);
    axil_write(CSR_FILL_MAX_DIST, 0);
    wait_cycles(2);
}

static void test_start_abort_reset() {
    printf("[TEST] START / BUSY / START-while-busy / ABORT / SOFT_RESET\n");
    clear_status();
    // write INPUT before START -> SLVERR + ERR_PROTOCOL
    {
        std::vector<uint64_t> d(4, 0x1234);
        FutP f = issue_write(INPUT_BASE, 0x5, 3, d);
        wait_fut(f, "write before start");
        check_eq_u64("write before START BRESP", f->bresp, RESP_SLVERR);
        check_eq_u64("write before START BID", f->bid, 0x5);
        wait_cycles(6);
        expect_status("write before START flags", ST_OVER | ST_UNDER | ST_BUSY | ST_DONE, 0);
        expect_status("write before START ERR_PROTOCOL", ST_PROTO, ST_PROTO);
        clear_status();
    }
    // read OUTPUT before START -> SLVERR all beats + ERR_UNDERFLOW
    {
        FutP f = issue_read(OUTPUT_BASE, 0x6, 3);
        wait_fut(f, "read before start");
        g_checks++;
        if (f->rresp.size() != 4) fail_msg("read before START: %zu beats, expected 4", f->rresp.size());
        for (size_t i = 0; i < f->rresp.size(); i++)
            if (f->rresp[i] != RESP_SLVERR) fail_msg("read before START beat %zu RRESP=0x%x", i, f->rresp[i]);
        wait_cycles(6);
        expect_status("read before START flags", ST_UNDER | ST_PROTO | ST_BUSY | ST_DONE, ST_UNDER);
        clear_status();
    }

    // START accepted, BUSY rises
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "START");
    expect_status("after START", ST_BUSY | ST_PROTO | ST_DONE, ST_BUSY);

    // second START while busy -> ERR_PROTOCOL, still busy
    axil_write(CSR_CTRL, 1);
    wait_cycles(4);
    expect_status("START while busy", ST_BUSY | ST_PROTO | ST_ABORT | ST_DONE,
                  ST_BUSY | ST_PROTO);
    uint32_t errinfo = axil_read(CSR_ERR_INFO);
    check_eq_u64("ERR_INFO START-while-busy high nibble", (errinfo >> 28) & 0xF, 0xA);

    // W1C clears ERR_PROTOCOL only (BUSY is RO and stays)
    axil_write(CSR_STATUS, ST_PROTO);
    wait_cycles(3);
    expect_status("W1C ERR_PROTOCOL", ST_PROTO | ST_BUSY, ST_BUSY);

    // ABORT active frame -> ERR_FRAME_ABORT, idle, no DONE
    axil_write(CSR_CTRL, 4);
    wait_flush_settle();
    expect_status("ABORT active", ST_BUSY | ST_DONE | ST_ABORT | ST_PROTO | ST_OVER | ST_UNDER,
                  ST_ABORT);
    clear_status();
    expect_status("after ABORT clear", 0x3F, 0);
    check_eq_u64("FRAME_COUNT unchanged by abort", axil_read(CSR_FRAME_COUNT), g_fc_expected);

    // ABORT when idle: no-op (no ERR_FRAME_ABORT)
    axil_write(CSR_CTRL, 4);
    wait_flush_settle();
    expect_status("ABORT idle", 0x3F, 0);

    // SOFT_RESET: config retained, status cleared, datapath idle
    axil_write(CSR_CONF_THRESH, 0x2A);
    axil_write(CSR_BACKEND_CFG, 0x05);
    axil_write(CSR_FILL_MAX_DIST, 0x123);
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "START before SOFT_RESET");
    axil_write(CSR_CTRL, 2);
    wait_flush_settle();
    expect_status("SOFT_RESET status", 0x3F, 0);
    check_eq_u64("SOFT_RESET retains CONF_THRESH", axil_read(CSR_CONF_THRESH), 0x2A);
    check_eq_u64("SOFT_RESET retains BACKEND_CFG", axil_read(CSR_BACKEND_CFG), 0x05);
    check_eq_u64("SOFT_RESET retains FILL_MAX_DIST", axil_read(CSR_FILL_MAX_DIST), 0x123);
    check_eq_u64("SOFT_RESET retains FRAME_COUNT", axil_read(CSR_FRAME_COUNT), g_fc_expected);
    axil_write(CSR_CONF_THRESH, 8);
    axil_write(CSR_BACKEND_CFG, 3);
    axil_write(CSR_FILL_MAX_DIST, 0);

    // START after SOFT_RESET works, then abort cleanly
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "START after SOFT_RESET");
    axil_write(CSR_CTRL, 4);
    wait_flush_settle();
    expect_status("ABORT after SOFT_RESET", ST_BUSY | ST_ABORT, ST_ABORT);
    clear_status();
}

static void test_illegal_aw_ar() {
    printf("[TEST] AXI4-Full illegal AW / AR responses, W-before-AW, WLAST errors\n");
    struct BadW { uint32_t addr; int awsize; int awburst; int awlock; int awlen; const char* name; };
    const BadW badw[] = {
        {OUTPUT_BASE, 3, 1, 0, 1, "write to OUTPUT window"},
        {0x03000000u, 3, 1, 0, 1, "write unmapped"},
        {0x00000000u, 3, 1, 0, 1, "write unmapped 0x0"},
        {INPUT_BASE + 4, 3, 1, 0, 1, "write unaligned"},
        {INPUT_BASE, 2, 1, 0, 1, "AWSIZE=2"},
        {INPUT_BASE, 3, 0, 0, 1, "AWBURST=FIXED"},
        {INPUT_BASE, 3, 2, 0, 1, "AWBURST=WRAP"},
        {INPUT_BASE, 3, 1, 1, 1, "AWLOCK=1"},
        {0x01FFFFF8u, 3, 1, 0, 1, "write crosses INPUT window"},
    };
    int id = 1;
    for (const BadW& b : badw) {
        WriteOpts o;
        o.awsize = b.awsize;
        o.awburst = b.awburst;
        o.awlock = b.awlock;
        std::vector<uint64_t> d((size_t)b.awlen + 1, 0xABCD);
        FutP f = issue_write(b.addr, (uint32_t)id, b.awlen, d, o);
        wait_fut(f, b.name);
        g_checks++;
        if (f->bresp != RESP_SLVERR) fail_msg("%s: BRESP=0x%x expected SLVERR", b.name, f->bresp);
        if (f->bid != (uint8_t)id) fail_msg("%s: BID=0x%x expected 0x%x", b.name, f->bid, id & 0xF);
        wait_cycles(6);
        expect_status(b.name, ST_PROTO | ST_OVER | ST_UNDER | ST_DONE | ST_ABORT,
                      ST_PROTO);
        clear_status();
        id++;
    }
    // W-before-AW with an illegal AW (W buffered first, then AW rejected)
    {
        WriteOpts o;
        o.aw_delay = 8;
        std::vector<uint64_t> d(4, 0x11);
        FutP f = issue_write(0x03000000u, 0x7, 3, d, o);
        wait_fut(f, "W-before-AW illegal AW");
        check_eq_u64("W-before-AW illegal AW BRESP", f->bresp, RESP_SLVERR);
        wait_cycles(6);
        expect_status("W-before-AW illegal AW flag", ST_PROTO | ST_OVER, ST_PROTO);
        clear_status();
    }

    // WLAST position errors (idle: still SLVERR + ERR_PROTOCOL; alignment must survive)
    {
        // early WLAST: AWLEN=7 (8 beats expected) but only 2 beats sent, WLAST on 2nd
        std::vector<uint64_t> d(2, 0x55);
        FutP f = issue_write(INPUT_BASE, 0x8, 7, d);
        wait_fut(f, "early WLAST");
        check_eq_u64("early WLAST BRESP", f->bresp, RESP_SLVERR);
        wait_cycles(6);
        expect_status("early WLAST flag", ST_PROTO | ST_OVER | ST_UNDER, ST_PROTO);
        clear_status();
    }
    {
        // late WLAST: AWLEN=1 (2 beats) but 4 beats sent, WLAST on 4th
        std::vector<uint64_t> d(4, 0x66);
        FutP f = issue_write(INPUT_BASE, 0x9, 1, d);
        wait_fut(f, "late WLAST");
        check_eq_u64("late WLAST BRESP", f->bresp, RESP_SLVERR);
        wait_cycles(6);
        expect_status("late WLAST flag", ST_PROTO | ST_OVER | ST_UNDER, ST_PROTO);
        clear_status();
    }
    // W-before-AW legal-shaped idle write: W beats buffered, then AW rejected (+1)
    {
        WriteOpts o;
        o.aw_delay = 10;
        std::vector<uint64_t> d(4, 0x77);
        FutP f = issue_write(INPUT_BASE, 0xA, 3, d, o);
        wait_fut(f, "idle W-before-AW");
        check_eq_u64("idle W-before-AW BRESP", f->bresp, RESP_SLVERR);
        wait_cycles(6);
        expect_status("idle W-before-AW flag", ST_PROTO | ST_OVER, ST_PROTO);
        clear_status();
    }

    struct BadR { uint32_t addr; int arsize; int arburst; int arlock; int arlen; const char* name; };
    const BadR badr[] = {
        {INPUT_BASE, 3, 1, 0, 3, "read from INPUT window"},
        {0x03000000u, 3, 1, 0, 3, "read unmapped"},
        {0x00000000u, 3, 1, 0, 3, "read unmapped 0x0"},
        {OUTPUT_BASE + 4, 3, 1, 0, 3, "read unaligned"},
        {OUTPUT_BASE, 2, 1, 0, 3, "ARSIZE=2"},
        {OUTPUT_BASE, 3, 0, 0, 3, "ARBURST=FIXED"},
        {OUTPUT_BASE, 3, 2, 0, 3, "ARBURST=WRAP"},
        {OUTPUT_BASE, 3, 1, 1, 3, "ARLOCK=1"},
        {0x02FFFFF8u, 3, 1, 0, 1, "read crosses OUTPUT window"},
    };
    id = 1;
    for (const BadR& b : badr) {
        ReadOpts o;
        o.arsize = b.arsize;
        o.arburst = b.arburst;
        o.arlock = b.arlock;
        o.rready_prob = 60;
        FutP f = issue_read(b.addr, (uint32_t)id, b.arlen, o);
        wait_fut(f, b.name);
        int exp_beats = b.arlen + 1;
        g_checks++;
        if ((int)f->rresp.size() != exp_beats)
            fail_msg("%s: got %zu R beats, expected %d", b.name, f->rresp.size(), exp_beats);
        for (size_t i = 0; i < f->rresp.size(); i++)
            if (f->rresp[i] != RESP_SLVERR)
                fail_msg("%s: beat %zu RRESP=0x%x expected SLVERR", b.name, i, f->rresp[i]);
        wait_cycles(6);
        expect_status(b.name, ST_PROTO | ST_UNDER | ST_OVER | ST_DONE, ST_PROTO);
        clear_status();
        id++;
    }
}

static void test_wstrb_active_frame() {
    printf("[TEST] WSTRB error during active frame -> SLVERR + ERR_PROTOCOL, then ABORT\n");
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "WSTRB test START");
    WriteOpts o;
    o.wstrb_err_at = 1;
    o.wstrb_val = 0x7F;
    std::vector<uint64_t> d(4, 0x1234);
    FutP f = issue_write(INPUT_BASE, 0x3, 3, d, o);
    wait_fut(f, "WSTRB error burst");
    check_eq_u64("WSTRB error BRESP", f->bresp, RESP_SLVERR);
    wait_cycles(6);
    expect_status("WSTRB error flags", ST_PROTO | ST_OVER | ST_UNDER | ST_ABORT,
                  ST_PROTO);
    axil_write(CSR_CTRL, 4);
    wait_flush_settle();
    expect_status("WSTRB test abort", ST_BUSY | ST_ABORT | ST_PROTO, ST_ABORT | ST_PROTO);
    clear_status();
}

// ============================================================================
// DONE / BUSY / FRAME_COUNT timing at the final output beat
// (SPEC 3.5: DONE set and FRAME_COUNT incremented only when the last output
//  beat is accepted on the AXI R channel; BUSY stays 1 until then).
// Runs for the small configuration (32x12) only: it writes all inputs before
// reading any output, which fits the FIFOs for a small frame.
// ============================================================================
static void test_done_busy_timing() {
    printf("[TEST] DONE/BUSY/FRAME_COUNT timing at the final R-channel handshake\n");
    const int total = IMG_W_CFG * IMG_H_CFG;
    std::vector<uint16_t> pix((size_t)total);
    for (int i = 0; i < total; i++) {
        uint32_t l = (uint32_t)((i * 13 + 3) & 0xFF);
        uint32_t r = (uint32_t)((i * 53 + 7) & 0xFF);
        pix[(size_t)i] = (uint16_t)((r << 8) | l);
    }
    axil_write(CSR_CONF_THRESH, 8);
    axil_write(CSR_BACKEND_CFG, 3);
    axil_write(CSR_FILL_MAX_DIST, 0);
    clear_status();
    uint32_t fc0 = g_fc_expected;
    check_eq_u64("timing: FRAME_COUNT before frame", axil_read(CSR_FRAME_COUNT), fc0);
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "timing START");

    // ---- all W*H input beats (wait for every B response) ----
    {
        std::vector<int> wb = random_bursts(total, 64);
        int off = 0;
        std::vector<FutP> wf;
        for (int n : wb) {
            std::vector<uint64_t> d((size_t)n);
            for (int i = 0; i < n; i++) d[(size_t)i] = (uint64_t)pix[(size_t)(off + i)];
            wf.push_back(issue_write(INPUT_BASE, (uint32_t)(off & 0xF), n - 1, d));
            off += n;
        }
        for (auto& f : wf) {
            wait_fut(f, "timing input");
            g_checks++;
            if (f->bresp != RESP_OKAY) fail_msg("timing input BRESP=0x%x", f->bresp);
        }
    }

    // ---- read W*H-1 output beats ----
    int remaining = total - 1;
    while (remaining > 0) {
        int n = std::min(remaining, 1 + rng_range(64));
        if ((rng_next() % 4) == 0) n = std::min(remaining, 64);
        ReadOpts ro;
        ro.rready_prob = 80;
        FutP f = issue_read(OUTPUT_BASE, (uint32_t)(rng_next() & 0xF), n - 1, ro);
        wait_fut(f, "timing pre-read");
        g_checks++;
        if ((int)f->rresp.size() != n)
            fail_msg("timing pre-read got %zu beats, expected %d", f->rresp.size(), n);
        for (size_t i = 0; i < f->rresp.size(); i++) {
            if (f->rresp[i] != RESP_OKAY) fail_msg("timing pre-read RRESP=0x%x", f->rresp[i]);
        }
        remaining -= n;
    }
    wait_cycles(4);
    // ---- BEFORE the last R handshake: BUSY=1, DONE=0, FRAME_COUNT unchanged ----
    uint32_t st = read_status();
    g_checks++;
    if (!(st & ST_BUSY))
        fail_msg("timing: BUSY=0 before the last R handshake (STATUS=0x%02x)", st);
    if (st & ST_DONE)
        fail_msg("timing: DONE=1 before the last R handshake (STATUS=0x%02x)", st);
    if (st & 0x3C)
        fail_msg("timing: unexpected error bits before the final beat (STATUS=0x%02x)", st);
    check_eq_u64("timing: FRAME_COUNT before final beat", axil_read(CSR_FRAME_COUNT), fc0);

    // ---- present the final beat with RREADY forced low: RVALID held, no handshake ----
    // (also confirms that datapath.done having occurred does NOT set DONE/BUSY=0)
    g_rready_override = 0;
    ReadOpts ro;
    ro.rready_prob = 100;
    FutP lastf = issue_read(OUTPUT_BASE, 0x5, 0, ro);
    long rs0 = cov_r_stall;
    int guard = 0;
    while (cov_r_stall == rs0 && guard < 4000) { yield_cycle(); guard++; }
    g_checks++;
    if (cov_r_stall == rs0) fail_msg("timing: final RVALID was not presented while RREADY=0");
    g_checks++;
    if (lastf->done || !lastf->rdata.empty())
        fail_msg("timing: final R beat completed while RREADY was forced low");

    // While BUSY is still 1 (last beat pending): a new START must be rejected.
    axil_write(CSR_CTRL, 1);
    wait_cycles(4);
    st = read_status();
    g_checks++;
    if (!(st & ST_BUSY))
        fail_msg("timing: BUSY cleared while last R beat pending (STATUS=0x%02x)", st);
    if (!(st & ST_PROTO))
        fail_msg("timing: START while last beat pending did not set ERR_PROTOCOL (STATUS=0x%02x)", st);
    if (st & ST_DONE)
        fail_msg("timing: DONE set before last R handshake (STATUS=0x%02x)", st);
    uint32_t errinfo = axil_read(CSR_ERR_INFO);
    check_eq_u64("timing: ERR_INFO code START-while-busy", (errinfo >> 28) & 0xF, 0xA);
    check_eq_u64("timing: FRAME_COUNT still unchanged", axil_read(CSR_FRAME_COUNT), fc0);
    axil_write(CSR_STATUS, ST_PROTO);
    wait_cycles(3);
    st = read_status();
    g_checks++;
    if (!(st & ST_BUSY) || (st & ST_PROTO) || (st & ST_DONE))
        fail_msg("timing: state after W1C PROTO (STATUS=0x%02x)", st);
    g_checks++;
    if (lastf->done || !lastf->rdata.empty())
        fail_msg("timing: final beat completed while RREADY forced low (2)");
    check_eq_u64("timing: FRAME_COUNT still unchanged (2)", axil_read(CSR_FRAME_COUNT), fc0);

    // ---- release RREADY: final beat accepted -> DONE=1, BUSY=0, FRAME_COUNT+1 ----
    g_rready_override = 1;
    wait_fut(lastf, "timing final read");
    g_rready_override = -1;
    st = read_status();
    g_checks++;
    if (st & ST_BUSY)
        fail_msg("timing: BUSY still set after final R handshake (STATUS=0x%02x)", st);
    if (!(st & ST_DONE))
        fail_msg("timing: DONE not set after final R handshake (STATUS=0x%02x)", st);
    if (st & (ST_PROTO | ST_OVER | ST_UNDER | ST_ABORT))
        fail_msg("timing: unexpected error bits after final R handshake (STATUS=0x%02x)", st);
    g_fc_expected++;
    check_eq_u64("timing: FRAME_COUNT after final handshake", axil_read(CSR_FRAME_COUNT),
                 g_fc_expected);
    g_checks++;
    if (lastf->rresp.size() != 1 || lastf->rresp[0] != RESP_OKAY)
        fail_msg("timing: final R beat response is not a single OKAY");
    // clear DONE and confirm clean idle state
    axil_write(CSR_STATUS, ST_DONE);
    wait_cycles(3);
    expect_status("timing: after DONE W1C", 0x3F, 0);
}

static void test_frame_stub_suite() {
    printf("[TEST] stub data frames: W-before-AW / random bursts / backpressure / config sampling\n");
    const int total = IMG_W_CFG * IMG_H_CFG;   // small configuration: 32x12 = 384
    std::vector<uint16_t> pix((size_t)total);
    for (int i = 0; i < total; i++) {
        uint32_t l = (uint32_t)((i * 73 + 19) & 0xFF);
        uint32_t r = (uint32_t)(((i * 151 + 7) ^ 0xA5) & 0xFF);
        pix[(size_t)i] = (uint16_t)((r << 8) | l);
    }

    // ---- Frame 1: defaults, W-before-AW bursts, random gaps / rready ----
    axil_write(CSR_CONF_THRESH, 8);
    axil_write(CSR_BACKEND_CFG, 3);
    axil_write(CSR_FILL_MAX_DIST, 0);
    clear_status();
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "stub frame1 START");
    FrameOpts o1;
    o1.max_burst = 64;
    o1.w_before_aw_prob = 100;   // every burst sends W before AW
    o1.w_gap_prob = 20;
    o1.bready_prob = 70;
    o1.rready_prob = 60;
    o1.ar_delay_max = 2;
    std::vector<uint64_t> got;
    run_frame(pix, o1, got);
    std::vector<uint64_t> exp(total);
    for (int i = 0; i < total; i++) exp[(size_t)i] = stub_expected(pix[(size_t)i], 8, 3, 0);
    g_checks++;
    for (int i = 0; i < total; i++) {
        if (i < (int)got.size() && got[(size_t)i] != exp[(size_t)i]) {
            fail_msg("stub frame1 word %d: got 0x%016llx exp 0x%016llx", i,
                     (unsigned long long)got[(size_t)i], (unsigned long long)exp[(size_t)i]);
            break;
        }
    }
    check_frame_complete("stub frame1");

    // ---- Frame 2: config sampled at START; writes during BUSY don't affect it ----
    axil_write(CSR_CONF_THRESH, 0x40);
    axil_write(CSR_BACKEND_CFG, 0x0A);
    axil_write(CSR_FILL_MAX_DIST, 0x123);
    clear_status();
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "stub frame2 START");
    // overwrite CSR config while the frame is running (must not affect this frame)
    axil_write(CSR_CONF_THRESH, 8);
    axil_write(CSR_BACKEND_CFG, 3);
    axil_write(CSR_FILL_MAX_DIST, 0);
    FrameOpts o2;
    o2.max_burst = 32;
    o2.w_before_aw_prob = 40;
    o2.aw_delay_max = 2;
    o2.bready_prob = 80;
    o2.rready_prob = 75;
    got.clear();
    run_frame(pix, o2, got);
    for (int i = 0; i < total; i++) exp[(size_t)i] = stub_expected(pix[(size_t)i], 0x40, 0x0A, 0x123);
    for (int i = 0; i < total; i++) {
        if (i < (int)got.size() && got[(size_t)i] != exp[(size_t)i]) {
            fail_msg("stub frame2 (config sampling) word %d: got 0x%016llx exp 0x%016llx", i,
                     (unsigned long long)got[(size_t)i], (unsigned long long)exp[(size_t)i]);
            break;
        }
    }
    check_eq_u64("config write during BUSY applied to CSR", axil_read(CSR_CONF_THRESH), 8);
    check_frame_complete("stub frame2");

    // ---- Frame 3: heavy backpressure + small bursts + full 256-beat burst ----
    clear_status();
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "stub frame3 START");
    FrameOpts o3;
    o3.max_burst = 256;
    o3.w_before_aw_prob = 30;
    o3.aw_delay_max = 2;
    o3.w_gap_prob = 30;
    o3.bready_prob = 50;
    o3.rready_prob = 25;
    o3.ar_delay_max = 3;
    got.clear();
    run_frame(pix, o3, got);
    for (int i = 0; i < total; i++) exp[(size_t)i] = stub_expected(pix[(size_t)i], 8, 3, 0);
    for (int i = 0; i < total; i++) {
        if (i < (int)got.size() && got[(size_t)i] != exp[(size_t)i]) {
            fail_msg("stub frame3 word %d: got 0x%016llx exp 0x%016llx", i,
                     (unsigned long long)got[(size_t)i], (unsigned long long)exp[(size_t)i]);
            break;
        }
    }
    check_frame_complete("stub frame3");

    // ---- Frame 4: strictly sequential flow: all input writes (all B) first,
    //      then all output reads (small frame fits in the FIFOs) ----
    clear_status();
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "stub frame4 START");
    FrameOpts o4;
    o4.max_burst = 96;
    o4.w_before_aw_prob = 25;
    o4.aw_delay_max = 2;
    o4.w_gap_prob = 10;
    o4.bready_prob = 80;
    o4.rready_prob = 50;
    o4.sequential_writes_first = true;
    got.clear();
    run_frame(pix, o4, got);
    for (int i = 0; i < total; i++) exp[(size_t)i] = stub_expected(pix[(size_t)i], 8, 3, 0);
    for (int i = 0; i < total; i++) {
        if (i < (int)got.size() && got[(size_t)i] != exp[(size_t)i]) {
            fail_msg("stub frame4 (sequential) word %d: got 0x%016llx exp 0x%016llx", i,
                     (unsigned long long)got[(size_t)i], (unsigned long long)exp[(size_t)i]);
            break;
        }
    }
    check_frame_complete("stub frame4 sequential");
}

static void test_overflow_underflow() {
    printf("[TEST] input overflow and output underflow (partial burst + no-budget read)\n");
    const int total = IMG_W_CFG * IMG_H_CFG;
    std::vector<uint16_t> pix((size_t)total);
    for (int i = 0; i < total; i++) {
        uint32_t l = (uint32_t)((i * 37 + 5) & 0xFF);
        uint32_t r = (uint32_t)((i * 91 + 3) & 0xFF);
        pix[(size_t)i] = (uint16_t)((r << 8) | l);
    }
    std::vector<uint64_t> exp((size_t)total);
    for (int i = 0; i < total; i++) exp[(size_t)i] = stub_expected(pix[(size_t)i], 8, 3, 0);
    axil_write(CSR_CONF_THRESH, 8);
    axil_write(CSR_BACKEND_CFG, 3);
    axil_write(CSR_FILL_MAX_DIST, 0);
    clear_status();
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "overflow test START");
    std::vector<uint64_t> got;

    // ---- write exactly W*H input beats ----
    {
        std::vector<int> wb = random_bursts(total, 64);
        int off = 0;
        std::vector<FutP> wf;
        for (int n : wb) {
            std::vector<uint64_t> d((size_t)n);
            for (int i = 0; i < n; i++) d[(size_t)i] = (uint64_t)pix[(size_t)(off + i)];
            wf.push_back(issue_write(INPUT_BASE, (uint32_t)(off & 0xF), n - 1, d));
            off += n;
        }
        for (auto& f : wf) {
            wait_fut(f, "overflow test input");
            g_checks++;
            if (f->bresp != RESP_OKAY) fail_msg("valid input burst BRESP=0x%x", f->bresp);
        }
    }
    // ---- extra write burst while frame is active -> overflow ----
    {
        std::vector<uint64_t> d(8, 0xD00D);
        FutP f = issue_write(INPUT_BASE, 0xE, 7, d);
        wait_fut(f, "overflow burst");
        check_eq_u64("overflow burst BRESP", f->bresp, RESP_SLVERR);
        wait_cycles(6);
        expect_status("overflow flags", ST_OVER | ST_PROTO | ST_UNDER | ST_ABORT, ST_OVER);
        expect_status("overflow: still busy", ST_BUSY, ST_BUSY);
        clear_status();
    }
    // ---- read total-2 beats ----
    {
        int remain = total - 2;
        std::vector<FutP> rf;
        while (remain > 0) {
            int n = std::min(remain, 1 + rng_range(64));
            if ((rng_next() % 4) == 0) n = std::min(remain, 64);
            ReadOpts ro;
            ro.rready_prob = 80;
            rf.push_back(issue_read(OUTPUT_BASE, (uint32_t)(rng_next() & 0xF), n - 1, ro));
            remain -= n;
        }
        for (auto& f : rf) {
            wait_fut(f, "underflow pre-read");
            for (size_t i = 0; i < f->rdata.size(); i++) {
                got.push_back(f->rdata[i]);
                if (i < f->rresp.size() && f->rresp[i] != RESP_OKAY)
                    fail_msg("underflow pre-read RRESP=0x%x", f->rresp[i]);
            }
        }
    }
    check_eq_u64("pre-read output count", got.size(), total - 2);
    // ---- 4-beat read with only 2 beats of budget left: 2 OKAY + 2 SLVERR ----
    {
        ReadOpts ro;
        ro.rready_prob = 80;
        FutP f = issue_read(OUTPUT_BASE, 0x2, 3, ro);
        wait_fut(f, "partial underflow read");
        g_checks++;
        if (f->rresp.size() != 4) fail_msg("partial underflow read: %zu beats", f->rresp.size());
        for (size_t i = 0; i < f->rresp.size(); i++) {
            uint8_t exp_r = (i < 2) ? RESP_OKAY : RESP_SLVERR;
            if (f->rresp[i] != exp_r)
                fail_msg("partial underflow beat %zu RRESP=0x%x expected 0x%x", i, f->rresp[i], exp_r);
        }
        if (f->rdata.size() >= 2) {
            got.push_back(f->rdata[0]);
            got.push_back(f->rdata[1]);
        }
        wait_cycles(6);
        // DONE may already be set here (the datapath finished pushing all
        // outputs once enough beats were read out of the top-level FIFO).
        expect_status("underflow flags", ST_UNDER | ST_PROTO | ST_OVER, ST_UNDER);
        axil_write(CSR_STATUS, ST_PROTO | ST_OVER | ST_UNDER);
        wait_cycles(3);
    }
    // ---- read with no budget left: all SLVERR + ERR_UNDERFLOW ----
    {
        FutP f = issue_read(OUTPUT_BASE, 0x4, 1);
        wait_fut(f, "no-budget read");
        g_checks++;
        if (f->rresp.size() != 2) fail_msg("no-budget read: %zu beats", f->rresp.size());
        for (size_t i = 0; i < f->rresp.size(); i++)
            if (f->rresp[i] != RESP_SLVERR) fail_msg("no-budget read RRESP=0x%x", f->rresp[i]);
        wait_cycles(6);
        expect_status("no-budget read flag", ST_UNDER | ST_PROTO, ST_UNDER);
        axil_write(CSR_STATUS, ST_PROTO | ST_OVER | ST_UNDER);
        wait_cycles(3);
    }
    // ---- compare all outputs ----
    check_eq_u64("underflow test output count", got.size(), (size_t)total);
    for (int i = 0; i < total && i < (int)got.size(); i++) {
        if (got[(size_t)i] != exp[(size_t)i]) {
            fail_msg("overflow/underflow test word %d: got 0x%016llx exp 0x%016llx", i,
                     (unsigned long long)got[(size_t)i], (unsigned long long)exp[(size_t)i]);
            break;
        }
    }
    check_frame_complete("overflow/underflow frame");
}

static void test_inflight_soft_reset() {
    printf("[TEST] SOFT_RESET while a write burst is in flight (B error termination, flush, recovery)\n");
    const int total = IMG_W_CFG * IMG_H_CFG;
    const int burst = std::min(total, 100);
    std::vector<uint64_t> d((size_t)burst, 0x2222);
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "inflight write START");
    WriteOpts o;
    o.w_gap_prob = 60;
    o.bready_prob = 50;
    FutP wf = issue_write(INPUT_BASE, 0x1, burst - 1, d, o);
    wait_cycles(12);
    axil_write(CSR_CTRL, 2);   // SOFT_RESET while burst is in flight
    wait_fut(wf, "inflight write after SOFT_RESET");
    check_eq_u64("inflight write BRESP after SOFT_RESET", wf->bresp, RESP_SLVERR);
    wait_flush_settle();
    expect_status("inflight write SOFT_RESET status", 0x3F, 0);
    check_eq_u64("SOFT_RESET config retained", axil_read(CSR_CONF_THRESH), 8);
    // recovery: full frame with defaults
    std::vector<uint16_t> pix((size_t)total);
    for (int i = 0; i < total; i++) {
        uint32_t l = (uint32_t)((i * 11 + 1) & 0xFF);
        uint32_t r = (uint32_t)((i * 29 + 9) & 0xFF);
        pix[(size_t)i] = (uint16_t)((r << 8) | l);
    }
    FrameOpts fo;
    fo.max_burst = 64;
    fo.rready_prob = 70;
    clear_status();
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "recovery START after inflight SOFT_RESET");
    std::vector<uint64_t> got;
    run_frame(pix, fo, got);
    for (int i = 0; i < total && i < (int)got.size(); i++) {
        uint64_t e = stub_expected(pix[(size_t)i], 8, 3, 0);
        if (got[(size_t)i] != e) {
            fail_msg("recovery frame word %d: got 0x%016llx exp 0x%016llx", i,
                     (unsigned long long)got[(size_t)i], (unsigned long long)e);
            break;
        }
    }
    check_frame_complete("recovery frame after inflight SOFT_RESET");
}

static void test_inflight_read_abort() {
    printf("[TEST] ABORT while a read burst is in flight (RLAST termination, flush, recovery)\n");
    const int total = IMG_W_CFG * IMG_H_CFG;
    std::vector<uint16_t> pix((size_t)total);
    for (int i = 0; i < total; i++) {
        uint32_t l = (uint32_t)((i * 17 + 3) & 0xFF);
        uint32_t r = (uint32_t)((i * 43 + 5) & 0xFF);
        pix[(size_t)i] = (uint16_t)((r << 8) | l);
    }
    clear_status();
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "inflight read START");
    // write all inputs (reads are not issued yet; 512-deep buffering absorbs the frame)
    {
        std::vector<int> wb = random_bursts(total, 64);
        int off = 0;
        std::vector<FutP> wf;
        for (int n : wb) {
            std::vector<uint64_t> d((size_t)n);
            for (int i = 0; i < n; i++) d[(size_t)i] = (uint64_t)pix[(size_t)(off + i)];
            wf.push_back(issue_write(INPUT_BASE, (uint32_t)(off & 0xF), n - 1, d));
            off += n;
        }
        for (auto& f : wf) {
            wait_fut(f, "inflight read input");
            g_checks++;
            if (f->bresp != RESP_OKAY) fail_msg("inflight read input BRESP=0x%x", f->bresp);
        }
    }
    ReadOpts ro;
    ro.rready_prob = 15;
    FutP rf = issue_read(OUTPUT_BASE, 0x3, 63, ro);   // 64 beats, slow RREADY
    wait_cycles(12);
    axil_write(CSR_CTRL, 4);   // ABORT while read in flight
    wait_fut(rf, "inflight read after ABORT");
    g_checks++;
    if (rf->rresp.size() != 64) fail_msg("inflight read got %zu beats, expected 64", rf->rresp.size());
    bool any_err = false;
    for (size_t i = 0; i < rf->rresp.size(); i++)
        if (rf->rresp[i] == RESP_SLVERR) any_err = true;
    g_checks++;
    if (!any_err) fail_msg("inflight read: expected some SLVERR beats after ABORT");
    wait_flush_settle();
    expect_status("inflight read ABORT status", ST_BUSY | ST_DONE | ST_ABORT,
                  ST_ABORT);
    clear_status();

    // recovery frame
    FrameOpts fo;
    fo.max_burst = 64;
    fo.rready_prob = 80;
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "recovery START after inflight read ABORT");
    std::vector<uint64_t> got;
    run_frame(pix, fo, got);
    for (int i = 0; i < total && i < (int)got.size(); i++) {
        uint64_t e = stub_expected(pix[(size_t)i], 8, 3, 0);
        if (got[(size_t)i] != e) {
            fail_msg("recovery2 frame word %d: got 0x%016llx exp 0x%016llx", i,
                     (unsigned long long)got[(size_t)i], (unsigned long long)e);
            break;
        }
    }
    check_frame_complete("recovery frame after inflight read ABORT");
}

// ============================================================================
// Golden-vector data comparison (real datapath)
// ============================================================================
struct FieldMetrics {
    long long n = 0;
    long long mm_disp_int = 0, mm_conf = 0, mm_vr = 0, mm_vf = 0;
    long long mm_reserved = 0;
    long long over1_final = 0;
    long long over2_sub = 0;
    double mae_sub = 0, mae_final = 0;
    int max_sub = 0, max_final = 0;
    double mse_sub = 0, mse_final = 0;
    long long exact_word_mismatch = 0;
};

static FieldMetrics compare_golden(const std::vector<uint64_t>& exp,
                                   const std::vector<uint64_t>& got,
                                   const char* label) {
    FieldMetrics m;
    m.n = (long long)std::min(exp.size(), got.size());
    long long sum_sub = 0, sum_fin = 0;
    long long sum_sq_sub = 0, sum_sq_fin = 0;
    if (exp.size() != got.size()) {
        fail_msg("%s: output count %zu != expected %zu", label, got.size(), exp.size());
    }
    for (long long i = 0; i < m.n; i++) {
        uint64_t e = exp[(size_t)i], g = got[(size_t)i];
        if (e != g) m.exact_word_mismatch++;
        int e_di = (int)(e & 0xFFFF), g_di = (int)(g & 0xFFFF);
        int e_ds = (int)((e >> 16) & 0xFFFF), g_ds = (int)((g >> 16) & 0xFFFF);
        int e_cf = (int)((e >> 32) & 0xFF), g_cf = (int)((g >> 32) & 0xFF);
        int e_vr = (int)((e >> 40) & 1), g_vr = (int)((g >> 40) & 1);
        int e_vf = (int)((e >> 41) & 1), g_vf = (int)((g >> 41) & 1);
        int e_df = (int)((e >> 48) & 0xFFFF), g_df = (int)((g >> 48) & 0xFFFF);
        if ((g >> 42) & 0x3F) m.mm_reserved++;
        if (e_di != g_di) m.mm_disp_int++;
        if (e_cf != g_cf) m.mm_conf++;
        if (e_vr != g_vr) m.mm_vr++;
        if (e_vf != g_vf) m.mm_vf++;
        int d_sub = e_ds - g_ds; if (d_sub < 0) d_sub = -d_sub;
        int d_fin = e_df - g_df; if (d_fin < 0) d_fin = -d_fin;
        sum_sub += d_sub; sum_fin += d_fin;
        sum_sq_sub += (long long)d_sub * d_sub;
        sum_sq_fin += (long long)d_fin * d_fin;
        if (d_sub > m.max_sub) m.max_sub = d_sub;
        if (d_fin > m.max_final) m.max_final = d_fin;
        if (d_fin > 1) m.over1_final++;
        if (d_sub > 2) m.over2_sub++;
    }
    if (m.n > 0) {
        m.mae_sub = (double)sum_sub / (double)m.n;
        m.mae_final = (double)sum_fin / (double)m.n;
        m.mse_sub = (double)sum_sq_sub / (double)m.n;
        m.mse_final = (double)sum_sq_fin / (double)m.n;
    }
    printf("[%s] pixels=%lld exact_word_mismatch=%lld\n", label, m.n, m.exact_word_mismatch);
    printf("[%s] mismatches: disp_int=%lld confidence=%lld valid_raw=%lld valid_filled=%lld reserved_nonzero=%lld\n",
           label, m.mm_disp_int, m.mm_conf, m.mm_vr, m.mm_vf, m.mm_reserved);
    printf("[%s] disp_sub  : MAE=%.6f LSB max=%d LSB (>2 count=%lld) RMS=%.6f\n",
           label, m.mae_sub, m.max_sub, m.over2_sub, std::sqrt(m.mse_sub));
    printf("[%s] disp_final: MAE=%.6f LSB max=%d LSB (>1 count=%lld, ratio=%.4f%%) RMS=%.6f\n",
           label, m.mae_final, m.max_final, m.over1_final,
           m.n ? 100.0 * (double)m.over1_final / (double)m.n : 0.0, std::sqrt(m.mse_final));

    // SPEC 5.3 acceptance thresholds
    g_checks++;
    if (m.mm_disp_int != 0) fail_msg("%s: disp_int mismatches=%lld (must be 0)", label, m.mm_disp_int);
    if (m.mm_conf != 0) fail_msg("%s: confidence mismatches=%lld (must be 0)", label, m.mm_conf);
    if (m.mm_vr != 0) fail_msg("%s: valid_raw mismatches=%lld (must be 0)", label, m.mm_vr);
    if ((double)m.mm_vf > 0.001 * (double)m.n)
        fail_msg("%s: valid_filled mismatches=%lld (>0.1%%)", label, m.mm_vf);
    if (m.mae_sub > 1.0 || m.max_sub > 2)
        fail_msg("%s: disp_sub tolerance exceeded (MAE=%.4f max=%d)", label, m.mae_sub, m.max_sub);
    if (m.mae_final > 2.0 || m.max_final > 4 || (double)m.over1_final > 0.01 * (double)m.n)
        fail_msg("%s: disp_final tolerance exceeded (MAE=%.4f max=%d >1=%lld)",
                 label, m.mae_final, m.max_final, m.over1_final);
    if (m.mm_reserved != 0)
        fail_msg("%s: reserved bits [47:42] nonzero in %lld words", label, m.mm_reserved);
    return m;
}

static void test_golden_frame(const char* label, const char* pix_path, const char* exp_path,
                              const FrameOpts& fo) {
    printf("[TEST] golden frame '%s' pix=%s exp=%s\n", label, pix_path, exp_path);
    std::vector<uint64_t> pixv = load_hex(pix_path);
    std::vector<uint64_t> exp = load_hex(exp_path);
    const int total = IMG_W_CFG * IMG_H_CFG;
    g_checks++;
    if ((int)pixv.size() != total) {
        fail_msg("%s: pix file has %zu entries, expected %d", label, pixv.size(), total);
        return;
    }
    if ((int)exp.size() != total) {
        fail_msg("%s: exp file has %zu entries, expected %d", label, exp.size(), total);
        return;
    }
    std::vector<uint16_t> pix((size_t)total);
    for (int i = 0; i < total; i++) pix[(size_t)i] = (uint16_t)(pixv[(size_t)i] & 0xFFFFu);

    // default configuration explicitly programmed before START
    axil_write(CSR_CONF_THRESH, 8);
    axil_write(CSR_BACKEND_CFG, 3);
    axil_write(CSR_FILL_MAX_DIST, 0);
    clear_status();
    long long frame_cycles_start = (long long)g_cycle;
    axil_write(CSR_CTRL, 1);
    wait_busy_state(true, "golden frame START");
    std::vector<uint64_t> got;
    run_frame(pix, fo, got);
    long long frame_cycles = (long long)g_cycle - frame_cycles_start;
    compare_golden(exp, got, label);
    printf("[%s] frame cycles (START write -> golden compare): %lld (%.4f cycles/pixel)\n",
           label, frame_cycles, (double)frame_cycles / (double)total);
    wait_cycles(8);
    check_frame_complete(label);
}

// ============================================================================
// Controller task
// ============================================================================
static std::string g_label = "frame";
static std::string g_pix_path, g_exp_path;
static bool g_want_data = false;
static FrameOpts g_golden_opts;

static void controller_task() {
    if (g_stub) {
        test_csr();
        test_start_abort_reset();
        test_illegal_aw_ar();
        test_wstrb_active_frame();
        test_done_busy_timing();
        test_frame_stub_suite();
        test_overflow_underflow();
        test_inflight_soft_reset();
        test_inflight_read_abort();
    } else {
        test_csr();
        test_start_abort_reset();
        test_illegal_aw_ar();
        test_wstrb_active_frame();
        if (IMG_W_CFG * IMG_H_CFG <= 4096) test_done_busy_timing();
        if (g_want_data) {
            test_golden_frame(g_label.c_str(), g_pix_path.c_str(), g_exp_path.c_str(),
                              g_golden_opts);
            if (IMG_W_CFG * IMG_H_CFG <= 4096) {
                // small frame: also verify the strictly sequential write-then-read flow
                FrameOpts seq;
                seq.max_burst = 96;
                seq.w_before_aw_prob = 25;
                seq.aw_delay_max = 2;
                seq.bready_prob = 80;
                seq.rready_prob = 60;
                seq.sequential_writes_first = true;
                std::string l2 = g_label + "_sequential";
                test_golden_frame(l2.c_str(), g_pix_path.c_str(), g_exp_path.c_str(), seq);
            }
        }
    }
}

// ============================================================================
// Main
// ============================================================================
static void init_dut_inputs() {
    dut->aclk = 0;
    dut->sgm_clk = 0;
    dut->aresetn = 0;
    // AXI4-Full
    dut->s_axi_awid = 0; dut->s_axi_awaddr = 0; dut->s_axi_awlen = 0;
    dut->s_axi_awsize = 3; dut->s_axi_awburst = 1; dut->s_axi_awlock = 0;
    dut->s_axi_awcache = 0; dut->s_axi_awprot = 0; dut->s_axi_awqos = 0; dut->s_axi_awregion = 0;
    dut->s_axi_awvalid = 0;
    dut->s_axi_wdata = 0; dut->s_axi_wstrb = 0xFF; dut->s_axi_wlast = 0; dut->s_axi_wvalid = 0;
    dut->s_axi_bready = 0;
    dut->s_axi_arid = 0; dut->s_axi_araddr = 0; dut->s_axi_arlen = 0;
    dut->s_axi_arsize = 3; dut->s_axi_arburst = 1; dut->s_axi_arlock = 0;
    dut->s_axi_arcache = 0; dut->s_axi_arprot = 0; dut->s_axi_arqos = 0; dut->s_axi_arregion = 0;
    dut->s_axi_arvalid = 0;
    dut->s_axi_rready = 0;
    // AXI4-Lite
    dut->s_axil_awaddr = 0; dut->s_axil_awprot = 0; dut->s_axil_awvalid = 0;
    dut->s_axil_wdata = 0; dut->s_axil_wstrb = 0; dut->s_axil_wvalid = 0;
    dut->s_axil_bready = 0;
    dut->s_axil_araddr = 0; dut->s_axil_arprot = 0; dut->s_axil_arvalid = 0;
    dut->s_axil_rready = 0;
}

static void reset_dut(int cycles) {
    dut->aresetn = 0;
    dut->aclk = 0;
    dut->sgm_clk = 0;
    dut->eval();
    for (int i = 0; i < cycles; i++) {
        dut->aclk = 1; dut->eval();
        dut->aclk = 0; dut->eval();
        if ((i % 3) == 2) {
            dut->sgm_clk = !dut->sgm_clk;
            dut->eval();
        }
    }
    dut->aresetn = 1;
    dut->eval();
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    std::vector<std::string> extra_after_controller;
    int argi = 1;
    while (argi < argc) {
        std::string a = argv[argi];
        if (a == "--pix" && argi + 1 < argc) { g_pix_path = argv[++argi]; g_want_data = true; }
        else if (a == "--exp" && argi + 1 < argc) { g_exp_path = argv[++argi]; g_want_data = true; }
        else if (a == "--label" && argi + 1 < argc) { g_label = argv[++argi]; }
        else if (a == "--maxburst" && argi + 1 < argc) { g_golden_opts.max_burst = atoi(argv[++argi]); }
        else if (a == "--wbefore" && argi + 1 < argc) { g_golden_opts.w_before_aw_prob = atoi(argv[++argi]); }
        else if (a == "--wgap" && argi + 1 < argc) { g_golden_opts.w_gap_prob = atoi(argv[++argi]); }
        else if (a == "--bready" && argi + 1 < argc) { g_golden_opts.bready_prob = atoi(argv[++argi]); }
        else if (a == "--rready" && argi + 1 < argc) { g_golden_opts.rready_prob = atoi(argv[++argi]); }
        else if (a == "--awdelay" && argi + 1 < argc) { g_golden_opts.aw_delay_max = atoi(argv[++argi]); }
        else if (a == "--ardelay" && argi + 1 < argc) { g_golden_opts.ar_delay_max = atoi(argv[++argi]); }
        else if (a == "--seed" && argi + 1 < argc) { g_rng = (uint64_t)strtoull(argv[++argi], nullptr, 0) ^ 0x1234567ULL; }
        else if (a == "--maxcycles" && argi + 1 < argc) { g_max_cycles = strtoull(argv[++argi], nullptr, 0); }
        else { extra_after_controller.push_back(a); }
        argi++;
    }
    (void)extra_after_controller;
#ifdef STUB_DATAPATH
    g_stub = true;
#endif
    dut = new Vsgm_top;
    init_dut_inputs();
    reset_dut(8);

    // drivers first, then the controller
    spawn_task([]() {
        axil_drive();
        for (;;) { yield_cycle(); axil_update(); axil_drive(); }
    });
    spawn_task([]() {
        wr_drive();
        for (;;) { yield_cycle(); wr_update(); wr_drive(); }
    });
    spawn_task([]() {
        rd_drive();
        for (;;) { yield_cycle(); rd_update(); rd_drive(); }
    });
    g_controller = spawn_task([]() { controller_task(); });

    // run scheduler
    run_scheduler();

    printf("Scenario summary: cycles=%llu checks=%ld failures=%d\n",
           (unsigned long long)g_cycle, g_checks, g_fail);
    printf("Coverage: aw_stall=%ld w_stall=%ld ar_stall=%ld r_stall=%ld b_stall=%ld "
           "axil_b_stall=%ld axil_r_stall=%ld aw_total=%ld w_total=%ld b_total=%ld r_total=%ld\n",
           cov_aw_stall, cov_w_stall, cov_ar_stall, cov_r_stall, cov_b_stall,
           cov_axil_b_stall, cov_axil_r_stall, cov_aw_total, cov_w_total, cov_b_total, cov_r_total);
    if (g_fail == 0) printf("RESULT: PASS\n");
    else printf("RESULT: FAIL (%d failures)\n", g_fail);
    delete dut;
    return g_fail == 0 ? 0 : 1;
}
