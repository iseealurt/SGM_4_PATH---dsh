//============================================================================
// sim_datapath.cpp - Verilator harness for sgm_datapath
//
// Features:
//   * loads raw gray-pair input (16-bit hex) and drives in_valid with
//     optional random bubbles (valid/data held while stalled)
//   * optionally applies random out_ready backpressure
//   * checks output stability during stalls, exactly W*H inputs/outputs,
//     busy/done timing, abort + restart, mid-frame CSR changes (config must
//     stay latched from start)
//   * compares the 64-bit packed result field by field against a golden
//     file and reports mismatch counts, MAE, RMS, max error
//
// Usage (see run_datapath.sh):
//   sim_datapath [--pix f] [--exp f] [--got f] [--conf N] [--cfg N]
//                [--fmd N] [--bubble R] [--bp R] [--seed N]
//                [--abort-test] [--change-cfg] [--max-cycles N]
// R = probability 0..1 of an idle in_valid / stalled out_ready per cycle.
//============================================================================
#include "Vsgm_datapath.h"
#include "verilated.h"

#include <cstdio>
#include <cstdlib>
#include <cstdarg>
#include <cstring>
#include <cstdint>
#include <string>
#include <vector>
#include <random>
#include <cmath>

#ifndef DP_W
#define DP_W 640
#endif
#ifndef DP_H
#define DP_H 480
#endif

static constexpr int W = DP_W;
static constexpr int H = DP_H;
static constexpr long PIX_NUM = (long)W * H;

static std::vector<unsigned> load_hex32(const std::string& path) {
    std::vector<unsigned> v;
    FILE* f = fopen(path.c_str(), "r");
    if (!f) { fprintf(stderr, "cannot open %s\n", path.c_str()); exit(1); }
    char buf[512];
    while (fgets(buf, sizeof(buf), f)) {
        char* p = buf;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '\n' || *p == '\0' || (*p == '/' && p[1] == '/')) continue;
        unsigned x = 0;
        if (sscanf(p, "%x", &x) == 1) v.push_back(x);
    }
    fclose(f);
    return v;
}

static std::vector<unsigned long long> load_hex64(const std::string& path) {
    std::vector<unsigned long long> v;
    FILE* f = fopen(path.c_str(), "r");
    if (!f) { fprintf(stderr, "cannot open %s\n", path.c_str()); exit(1); }
    char buf[512];
    while (fgets(buf, sizeof(buf), f)) {
        char* p = buf;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '\n' || *p == '\0' || (*p == '/' && p[1] == '/')) continue;
        unsigned long long x = 0;
        if (sscanf(p, "%llx", &x) == 1) v.push_back(x);
    }
    fclose(f);
    return v;
}

struct Fields {
    unsigned disp_int, disp_sub, conf, valid_raw, valid_filled, rsv;
    unsigned disp_final;
    bool operator!=(const Fields& o) const {
        return disp_int != o.disp_int || disp_sub != o.disp_sub ||
               conf != o.conf || valid_raw != o.valid_raw ||
               valid_filled != o.valid_filled || rsv != o.rsv ||
               disp_final != o.disp_final;
    }
};

static Fields unpack(unsigned long long w) {
    Fields f;
    f.disp_int     = (unsigned)(w & 0xFFFFULL);
    f.disp_sub     = (unsigned)((w >> 16) & 0xFFFFULL);
    f.conf         = (unsigned)((w >> 32) & 0xFFULL);
    f.valid_raw    = (unsigned)((w >> 40) & 1ULL);
    f.valid_filled = (unsigned)((w >> 41) & 1ULL);
    f.rsv          = (unsigned)((w >> 42) & 0x3FULL);
    f.disp_final   = (unsigned)((w >> 48) & 0xFFFFULL);
    return f;
}

enum Phase {
    PH_ABORT_START,   // assert start for the frame that will be aborted
    PH_ABORT_RUN,     // feed pixels, then assert abort
    PH_ABORT_CHK,     // cycle in which abort is high
    PH_ABORT_WAIT,    // a few idle cycles after abort
    PH_IDLE,          // idle before the real frame
    PH_RUN,           // real frame running
    PH_FINISH,        // after last output handshake
    PH_STOP
};

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);

    std::string pix_path, exp_path, got_path;
    int conf = 8, cfg = 3, fmd = 0;
    double bubble = 0.0, bp = 0.0;
    unsigned seed = 1;
    bool abort_test = false, change_cfg = false;
    long max_cycles = 12 * PIX_NUM + 200000;

    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        auto next = [&]() -> std::string {
            if (i + 1 >= argc) { fprintf(stderr, "missing arg for %s\n", a.c_str()); exit(1); }
            return argv[++i];
        };
        if (a == "--pix") pix_path = next();
        else if (a == "--exp") exp_path = next();
        else if (a == "--got") got_path = next();
        else if (a == "--conf") conf = atoi(next().c_str());
        else if (a == "--cfg") cfg = (int)strtol(next().c_str(), nullptr, 0);
        else if (a == "--fmd") fmd = atoi(next().c_str());
        else if (a == "--bubble") bubble = atof(next().c_str());
        else if (a == "--bp") bp = atof(next().c_str());
        else if (a == "--seed") seed = (unsigned)strtoul(next().c_str(), nullptr, 0);
        else if (a == "--abort-test") abort_test = true;
        else if (a == "--change-cfg") change_cfg = true;
        else if (a == "--max-cycles") max_cycles = atol(next().c_str());
        else { fprintf(stderr, "unknown arg %s\n", a.c_str()); exit(1); }
    }

    if (pix_path.empty()) { fprintf(stderr, "--pix required\n"); return 1; }
    std::vector<unsigned> pix = load_hex32(pix_path);
    if ((long)pix.size() < PIX_NUM) {
        fprintf(stderr, "%s: only %zu entries, need %ld\n", pix_path.c_str(), pix.size(), PIX_NUM);
        return 1;
    }
    std::vector<unsigned long long> exp;
    if (!exp_path.empty()) {
        exp = load_hex64(exp_path);
        if ((long)exp.size() < PIX_NUM) {
            fprintf(stderr, "%s: only %zu entries, need %ld\n", exp_path.c_str(), exp.size(), PIX_NUM);
            return 1;
        }
    }

    std::mt19937 rng(seed);
    std::uniform_real_distribution<double> uni(0.0, 1.0);

    Vsgm_datapath* top = new Vsgm_datapath;
    top->clk = 0;
    top->rst_n = 0;
    top->start = 0;
    top->__SYM__abort = 0;
    top->conf_thresh = (uint8_t)conf;
    top->backend_cfg = (uint8_t)cfg;
    top->fill_max_dist = (uint16_t)fmd;
    top->in_valid = 0;
    top->in_data = 0;
    top->out_ready = 0;
    top->eval();

    long errors = 0;
    auto err = [&](const char* fmt, ...) {
        if (errors < 12) {
            va_list ap;
            va_start(ap, fmt);
            vprintf(fmt, ap);
            va_end(ap);
        }
        errors++;
    };

    // ---- reset ----
    for (int i = 0; i < 10; i++) {
        top->clk = 1; top->eval();
        top->clk = 0; top->eval();
    }
    top->rst_n = 1;
    top->eval();
    for (int i = 0; i < 4; i++) {
        top->clk = 1; top->eval();
        top->clk = 0; top->eval();
    }
    if (top->busy || top->in_ready || top->out_valid || top->done)
        err("[ERR] reset state: busy=%d in_ready=%d out_valid=%d done=%d\n",
            top->busy, top->in_ready, top->out_valid, top->done);

    std::vector<unsigned long long> got;
    got.reserve((size_t)PIX_NUM);

    long inputs_accepted = 0;
    long outputs_handshaked = 0;
    long total_outputs_seen = 0;
    long done_pulses = 0;
    long cycles = 0;
    long start_cycle = -1, first_out_cycle = -1, last_out_cycle = -1;
    long input_done_cycle = -1;
    long last_out_fire_cycle = -1;
    long abort_cycle = -1;
    bool prev_out_stall = false;
    unsigned long long prev_out_data = 0;
    bool prev_out_valid = false;
    bool prev_out_ready = false;
    bool done_expect = false;
    bool frame_completed = false;
    bool started = false;
    bool cfg_changed = false;
    bool in_abort_chk = false;
    int abort_wait = 0;
    int finish_cycles = 0;
    long abort_inputs = 0;
    bool abort_issued = false;

    Phase phase = abort_test ? PH_ABORT_START : PH_IDLE;
    long idle_cycles = 0;

    for (cycles = 0; cycles < max_cycles; cycles++) {
        // ---- low phase: inputs for this cycle's posedge are already driven ----
        top->clk = 0;
        top->eval();

        bool pre_busy   = top->busy;
        bool pre_in_rdy = top->in_ready;
        bool pre_out_v  = top->out_valid;
        bool pre_done   = top->done;
        bool pre_abort  = top->__SYM__abort;
        unsigned long long pre_out_d = top->out_data;

        // output stability while stalled
        if (prev_out_stall && !pre_abort) {
            if (!pre_out_v || pre_out_d != prev_out_data)
                err("[ERR] cycle %ld: output changed during stall (valid=%d data=%016llx prev=%016llx)\n",
                    cycles, pre_out_v, pre_out_d, prev_out_data);
        }
        // done pulse exactly one cycle after the last output handshake
        if (done_expect) {
            if (!pre_done) { err("[ERR] cycle %ld: done missing after last output\n", cycles); }
            if (pre_busy)  { err("[ERR] cycle %ld: busy still high with done\n", cycles); }
            done_expect = false;
        } else if (pre_done) {
            err("[ERR] cycle %ld: spurious done pulse\n", cycles);
        }

        bool in_fire  = top->in_valid && pre_in_rdy && !pre_abort;
        bool out_fire = pre_out_v && top->out_ready && !pre_abort;
        long inputs_before = inputs_accepted;

        // ---- posedge ----
        top->clk = 1;
        top->eval();
        top->clk = 0;
        top->eval();

        if (pre_done) done_pulses++;
        if (in_fire) {
            inputs_accepted++;
            if (phase == PH_ABORT_RUN) abort_inputs++;
            if (inputs_accepted == PIX_NUM) input_done_cycle = cycles;
        }
        if (out_fire) {
            total_outputs_seen++;
            if (phase == PH_RUN || phase == PH_FINISH) {
                if ((long)got.size() < PIX_NUM) got.push_back(pre_out_d);
                outputs_handshaked++;
                if (first_out_cycle < 0) first_out_cycle = cycles;
                last_out_cycle = cycles;
                if (outputs_handshaked == PIX_NUM) {
                    frame_completed = true;
                    last_out_fire_cycle = cycles;
                    done_expect = true;
                }
            }
        }
        prev_out_stall = pre_out_v && !top->out_ready && !pre_abort;
        prev_out_data = pre_out_d;
        prev_out_valid = pre_out_v;
        prev_out_ready = top->out_ready;

        // ---- drive inputs for the next posedge ----
        top->start = 0;
        top->__SYM__abort = 0;

        switch (phase) {
        case PH_ABORT_START: {
            top->in_valid = 0;
            top->out_ready = 1;
            if (idle_cycles == 0) {
                top->start = 1;
                top->conf_thresh = (uint8_t)conf;
                top->backend_cfg = (uint8_t)cfg;
                top->fill_max_dist = (uint16_t)fmd;
                phase = PH_ABORT_RUN;
                idle_cycles++;
            }
            break;
        }
        case PH_ABORT_RUN: {
            if (pre_busy == false && idle_cycles > 1) {
                // busy rises after the start posedge; nothing else to check here
            }
            if (abort_inputs >= (long)(3 * W)) {
                if (!abort_issued) {
                    top->__SYM__abort = 1;
                    top->in_valid = 0;
                    top->out_ready = 1;
                    abort_issued = true;
                    abort_cycle = cycles;
                    phase = PH_ABORT_CHK;
                }
            } else {
                // drive input stream continuously
                if (top->in_valid && !in_fire) {
                    top->in_valid = 1; // hold
                } else if (inputs_accepted < PIX_NUM) {
                    top->in_valid = 1;
                    top->in_data = pix[(size_t)inputs_accepted];
                } else {
                    top->in_valid = 0;
                }
                top->out_ready = 1;
            }
            idle_cycles++;
            break;
        }
        case PH_ABORT_CHK: {
            // abort was high at the posedge just taken; state must be idle now
            if (top->busy || top->in_ready || top->out_valid || top->done)
                err("[ERR] cycle %ld: abort did not clear: busy=%d in_ready=%d out_valid=%d done=%d\n",
                    cycles, top->busy, top->in_ready, top->out_valid, top->done);
            top->__SYM__abort = 0;
            top->in_valid = 0;
            top->out_ready = 1;
            in_abort_chk = true;
            abort_wait = 4;
            // reset everything for the real frame
            inputs_accepted = 0;
            outputs_handshaked = 0;
            total_outputs_seen = 0;
            got.clear();
            frame_completed = false;
            prev_out_stall = false;
            phase = PH_ABORT_WAIT;
            break;
        }
        case PH_ABORT_WAIT: {
            top->in_valid = 0;
            top->out_ready = 1;
            abort_wait--;
            if (abort_wait <= 0) {
                phase = PH_IDLE;
                idle_cycles = 0;
            }
            break;
        }
        case PH_IDLE: {
            top->in_valid = 0;
            top->out_ready = 1;
            if (idle_cycles >= 3) {
                top->start = 1;
                top->conf_thresh = (uint8_t)conf;
                top->backend_cfg = (uint8_t)cfg;
                top->fill_max_dist = (uint16_t)fmd;
                start_cycle = cycles;
                started = true;
                phase = PH_RUN;
                idle_cycles = 0;
            } else {
                idle_cycles++;
            }
            break;
        }
        case PH_RUN: {
            if (!started) err("[ERR] internal: PH_RUN without start\n");
            // busy must be high while the frame is running
            if (!pre_busy && (cycles > start_cycle + 1))
                err("[ERR] cycle %ld: busy low during frame\n", cycles);
            // drive input stream with bubbles (hold valid/data while stalled)
            if (top->in_valid && !in_fire) {
                top->in_valid = 1; // keep data stable
            } else if (inputs_accepted < PIX_NUM && uni(rng) >= bubble) {
                top->in_valid = 1;
                top->in_data = pix[(size_t)inputs_accepted];
            } else {
                top->in_valid = 0;
            }
            top->out_ready = (uni(rng) >= bp) ? 1 : 0;
            if (change_cfg && !cfg_changed && cycles > start_cycle + 30) {
                top->conf_thresh = (uint8_t)(conf ^ 0x5A);
                top->backend_cfg = (uint8_t)(cfg ^ 0xF);
                top->fill_max_dist = (uint16_t)(fmd ^ 0x3FF);
                cfg_changed = true;
            }
            if (inputs_before >= PIX_NUM && pre_in_rdy)
                err("[ERR] cycle %ld: in_ready high after W*H inputs accepted\n", cycles);
            if (frame_completed) {
                phase = PH_FINISH;
                finish_cycles = 0;
                top->in_valid = 0;
                top->out_ready = 1;
            }
            break;
        }
        case PH_FINISH: {
            top->in_valid = 0;
            top->out_ready = 1;
            finish_cycles++;
            if (frame_completed && done_pulses == 0 && finish_cycles > 4)
                err("[ERR] no done pulse observed after frame completion\n");
            if (finish_cycles >= 6) {
                if (pre_out_v) err("[ERR] output valid after done\n");
                if (top->busy) err("[ERR] busy high after done\n");
                phase = PH_STOP;
            }
            break;
        }
        case PH_STOP:
        default:
            break;
        }

        if (phase == PH_STOP) break;
    }

    // ---- final checks ----
    if (inputs_accepted != PIX_NUM)
        err("[ERR] accepted inputs %ld, expected %ld\n", inputs_accepted, PIX_NUM);
    if (outputs_handshaked != PIX_NUM)
        err("[ERR] output handshakes %ld, expected %ld\n", outputs_handshaked, PIX_NUM);
    if (!frame_completed)
        err("[ERR] frame did not complete within %ld cycles\n", max_cycles);
    if (done_pulses != 1)
        err("[ERR] done pulse count %ld, expected 1\n", done_pulses);

    if (!got_path.empty()) {
        FILE* f = fopen(got_path.c_str(), "w");
        if (!f) { fprintf(stderr, "cannot write %s\n", got_path.c_str()); }
        else {
            for (size_t i = 0; i < got.size(); i++)
                fprintf(f, "%016llX\n", got[i]);
            fclose(f);
        }
    }

    // ---- compare ----
    long total_mis = 0;
    if (!exp.empty()) {
        long mis_int = 0, mis_conf = 0, mis_vraw = 0, mis_vfill = 0, mis_rsv = 0;
        long mis_sub = 0, mis_final = 0, final_gt1 = 0;
        double sum_sub = 0, sum_final = 0, sq_sub = 0, sq_final = 0;
        unsigned max_sub = 0, max_final = 0;
        for (long k = 0; k < PIX_NUM; k++) {
            Fields g = unpack(got[(size_t)k]);
            Fields e = unpack(exp[(size_t)k]);
            if (g.disp_int != e.disp_int) {
                mis_int++;
                if (mis_int <= 8)
                    printf("[CMP] pixel %ld (r=%ld c=%ld): disp_int got=%u exp=%u\n",
                           k, k / W, k % W, g.disp_int, e.disp_int);
            }
            if (g.conf != e.conf) mis_conf++;
            if (g.valid_raw != e.valid_raw) mis_vraw++;
            if (g.valid_filled != e.valid_filled) mis_vfill++;
            if (g.rsv != 0) mis_rsv++;
            if (g.disp_sub != e.disp_sub) {
                mis_sub++;
                double d = (double)g.disp_sub - (double)e.disp_sub;
                double ad = fabs(d);
                sum_sub += ad; sq_sub += d * d;
                if ((unsigned)ad > max_sub) max_sub = (unsigned)ad;
            }
            if (g.disp_final != e.disp_final) {
                mis_final++;
                double d = (double)g.disp_final - (double)e.disp_final;
                double ad = fabs(d);
                sum_final += ad; sq_final += d * d;
                unsigned adi = (unsigned)ad;
                if (adi > max_final) max_final = adi;
                if (adi > 1) final_gt1++;
            }
            if (g != e) total_mis++;
        }
        printf("  compare: word_mismatch=%ld/%ld  disp_int=%ld conf=%ld valid_raw=%ld valid_filled=%ld rsv=%ld  disp_sub=%ld  disp_final=%ld\n",
               total_mis, PIX_NUM, mis_int, mis_conf, mis_vraw, mis_vfill, mis_rsv, mis_sub, mis_final);
        printf("  disp_sub : mismatch=%ld MAE=%.4f RMS=%.4f max=%u LSB\n",
               mis_sub, sum_sub / PIX_NUM, sqrt(sq_sub / PIX_NUM), max_sub);
        printf("  disp_final: mismatch=%ld MAE=%.4f RMS=%.4f max=%u LSB  (>1LSB pixels=%ld)\n",
               mis_final, sum_final / PIX_NUM, sqrt(sq_final / PIX_NUM), max_final, final_gt1);
        if (total_mis != 0) errors++;
    }

    if (start_cycle >= 0 && first_out_cycle >= 0 && last_out_cycle > first_out_cycle) {
        printf("  cycles: start->last_out=%ld  first_out->last_out=%ld  steady=%.4f cyc/pix  total=%.4f cyc/pix\n",
               last_out_cycle - start_cycle,
               last_out_cycle - first_out_cycle,
               (double)(last_out_cycle - first_out_cycle) / (double)(PIX_NUM - 1),
               (double)(last_out_cycle - start_cycle) / (double)PIX_NUM);
    }
    if (input_done_cycle >= 0 && start_cycle >= 0)
        printf("  input: W*H accepted at cycle %ld (%.4f cyc/pix from start)\n",
               input_done_cycle, (double)(input_done_cycle - start_cycle) / (double)PIX_NUM);
    if (abort_test)
        printf("  abort test: abort asserted at cycle %ld, restart completed=%s\n",
               abort_cycle, frame_completed ? "yes" : "no");
    printf("  result: %s (errors=%ld, cycles=%ld)\n",
           errors == 0 ? "PASS" : "FAIL", errors, cycles);

    top->final();
    delete top;
    return errors == 0 ? 0 : 1;
}
