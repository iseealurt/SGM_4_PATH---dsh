//============================================================================
// sim_census.cpp - Verilator harness for census_5x5_stream
//
// Drives raw gray pairs (with optional bubbles / output backpressure) and
// compares the stereo 24-bit census stream against reference Lc/Rc hex.
// Checks: exactly W*H outputs, output stability while stalled, boundary zeros
// and frame tail included in the W*H stream.
//============================================================================
#include "Vcensus_5x5_stream.h"
#include "verilated.h"

#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include <string>
#include <vector>
#include <random>

#ifndef DP_W
#define DP_W 640
#endif
#ifndef DP_H
#define DP_H 480
#endif

static constexpr int W = DP_W;
static constexpr int H = DP_H;
static constexpr long PIX_NUM = (long)W * H;

static std::vector<unsigned> load_hex(const std::string& path) {
    std::vector<unsigned> v;
    FILE* f = fopen(path.c_str(), "r");
    if (!f) { fprintf(stderr, "cannot open %s\n", path.c_str()); exit(1); }
    char buf[512];
    while (fgets(buf, sizeof(buf), f)) {
        char* p = buf;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '\n' || *p == '\0') continue;
        unsigned x = 0;
        if (sscanf(p, "%x", &x) == 1) v.push_back(x);
    }
    fclose(f);
    return v;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    std::string pix_path, exp_l_path, exp_r_path;
    double bubble = 0.0, bp = 0.0;
    unsigned seed = 1;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        auto next = [&]() -> std::string {
            if (i + 1 >= argc) { fprintf(stderr, "missing arg %s\n", a.c_str()); exit(1); }
            return argv[++i];
        };
        if (a == "--pix") pix_path = next();
        else if (a == "--exp-l") exp_l_path = next();
        else if (a == "--exp-r") exp_r_path = next();
        else if (a == "--bubble") bubble = atof(next().c_str());
        else if (a == "--bp") bp = atof(next().c_str());
        else if (a == "--seed") seed = (unsigned)strtoul(next().c_str(), nullptr, 0);
    }
    if (pix_path.empty() || exp_l_path.empty() || exp_r_path.empty()) {
        fprintf(stderr, "usage: %s --pix f --exp-l f --exp-r f [--bubble r] [--bp r] [--seed n]\n", argv[0]);
        return 1;
    }
    std::vector<unsigned> pix = load_hex(pix_path);
    std::vector<unsigned> exp_l = load_hex(exp_l_path);
    std::vector<unsigned> exp_r = load_hex(exp_r_path);
    if ((long)pix.size() < PIX_NUM || (long)exp_l.size() < PIX_NUM || (long)exp_r.size() < PIX_NUM) {
        fprintf(stderr, "input files too short\n");
        return 1;
    }

    std::mt19937 rng(seed);
    std::uniform_real_distribution<double> uni(0.0, 1.0);

    Vcensus_5x5_stream* top = new Vcensus_5x5_stream;
    top->clk = 0;
    top->rst_n = 0;
    top->frame_start = 0;
    top->__SYM__abort = 0;
    top->in_valid = 0;
    top->in_data = 0;
    top->out_ready = 0;
    top->eval();
    for (int i = 0; i < 6; i++) {
        top->clk = 1; top->eval();
        top->clk = 0; top->eval();
    }
    top->rst_n = 1;
    top->eval();
    for (int i = 0; i < 3; i++) { top->clk = 1; top->eval(); top->clk = 0; top->eval(); }

    long errors = 0;
    long accepted = 0, emitted = 0;
    long mis_l = 0, mis_r = 0;
    bool prev_stall = false;
    unsigned long long prev_data = 0;
    long cyc;

    // pulse frame_start for one cycle
    top->frame_start = 1;
    top->clk = 1; top->eval(); top->clk = 0; top->eval();
    top->frame_start = 0;
    top->eval();

    long max_cycles = 20 * PIX_NUM + 100000;
    for (cyc = 0; cyc < max_cycles; cyc++) {
        top->clk = 0;
        top->eval();
        bool pre_in_rdy = top->in_ready;
        bool pre_out_v  = top->out_valid;
        unsigned long long pre_data = ((unsigned long long)top->out_r_census << 24) | top->out_l_census;
        if (prev_stall && (!pre_out_v || pre_data != prev_data)) {
            if (errors < 10) printf("[ERR] cycle %ld census output changed during stall\n", cyc);
            errors++;
        }
        bool in_fire = top->in_valid && pre_in_rdy;
        bool out_fire = pre_out_v && top->out_ready;
        top->clk = 1; top->eval(); top->clk = 0; top->eval();
        if (in_fire) accepted++;
        if (out_fire) {
            if (emitted < PIX_NUM) {
                unsigned l = (unsigned)(pre_data & 0xFFFFFFULL);
                unsigned r = (unsigned)((pre_data >> 24) & 0xFFFFFFULL);
                if (l != exp_l[(size_t)emitted]) {
                    mis_l++;
                    if (mis_l <= 5)
                        printf("[CMP] census L pixel %ld (r=%ld c=%ld): got=%06X exp=%06X\n",
                               emitted, emitted / W, emitted % W, l, exp_l[(size_t)emitted]);
                }
                if (r != exp_r[(size_t)emitted]) {
                    mis_r++;
                    if (mis_r <= 5)
                        printf("[CMP] census R pixel %ld (r=%ld c=%ld): got=%06X exp=%06X\n",
                               emitted, emitted / W, emitted % W, r, exp_r[(size_t)emitted]);
                }
            }
            emitted++;
        }
        prev_stall = pre_out_v && !top->out_ready;
        prev_data = pre_data;

        // drive inputs
        if (top->in_valid && !in_fire) {
            top->in_valid = 1;
        } else if (accepted < PIX_NUM && uni(rng) >= bubble) {
            top->in_valid = 1;
            top->in_data = (uint16_t)pix[(size_t)accepted];
        } else {
            top->in_valid = 0;
        }
        top->out_ready = (uni(rng) >= bp) ? 1 : 0;
        if (emitted >= PIX_NUM && accepted >= PIX_NUM) break;
    }

    if (accepted != PIX_NUM) { printf("[ERR] accepted %ld expected %ld\n", accepted, PIX_NUM); errors++; }
    if (emitted != PIX_NUM) { printf("[ERR] emitted %ld expected %ld\n", emitted, PIX_NUM); errors++; }
    printf("census_5x5_stream check: W=%d H=%d bubble=%.2f bp=%.2f seed=%u\n", W, H, bubble, bp, seed);
    printf("  accepted=%ld emitted=%ld  mismatch L=%ld R=%ld  errors=%ld\n",
           accepted, emitted, mis_l, mis_r, errors);
    printf("  result: %s\n", (errors == 0 && mis_l == 0 && mis_r == 0) ? "PASS" : "FAIL");
    top->final();
    delete top;
    return (errors == 0 && mis_l == 0 && mis_r == 0) ? 0 : 1;
}
