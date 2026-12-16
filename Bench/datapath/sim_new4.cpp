//============================================================================
// sim_new4.cpp - Verilator harness for the legacy-port wrapper sgm_new_4.sv
//
// Reproduces the FIFO timing model of Bench/tb_sgm_new_4_algo.v and
// Bench/tb_sgm_new_4_img.v:
//   posedge : sample cmr_census_fifo_rd_en into strobe
//   negedge : present next census pair when strobe is set; capture disparity
//             when disparity_href is high
//
// Usage:
//   sim_new4 <left_census.hex> <right_census.hex> <exp_disp.hex> <got_disp.hex>
//            [img_w img_h]
// Exit code 0 when mismatch == 0 and captured/hsync/vsync counts match.
//============================================================================
#include "Vsgm_new_4.h"
#include "verilated.h"

#include <cstdio>
#include <cstdlib>
#include <vector>
#include <string>

#ifndef DP_W
#define DP_W 640
#endif
#ifndef DP_H
#define DP_H 480
#endif

static int IMG_W = DP_W;
static int IMG_H = DP_H;
static long PIX_NUM = 0;

static std::vector<unsigned> load_hex(const char* path) {
    std::vector<unsigned> v;
    FILE* f = fopen(path, "r");
    if (!f) { fprintf(stderr, "cannot open %s\n", path); exit(1); }
    char buf[512];
    while (fgets(buf, sizeof(buf), f)) {
        char* p = buf;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '/' && *(p + 1) == '/') continue;
        unsigned x = 0;
        if (sscanf(p, "%x", &x) == 1) v.push_back(x);
    }
    fclose(f);
    return v;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    if (argc < 5) {
        fprintf(stderr, "usage: %s left.hex right.hex exp.hex got.hex [W H]\n", argv[0]);
        return 1;
    }
    if (argc > 5) IMG_W = atoi(argv[5]);
    if (argc > 6) IMG_H = atoi(argv[6]);
    PIX_NUM = (long)IMG_W * IMG_H;

    std::vector<unsigned> left  = load_hex(argv[1]);
    std::vector<unsigned> right = load_hex(argv[2]);
    std::vector<unsigned> exp   = load_hex(argv[3]);
    if ((long)left.size() < PIX_NUM || (long)right.size() < PIX_NUM || (long)exp.size() < PIX_NUM) {
        fprintf(stderr, "input files too short (need %ld entries)\n", PIX_NUM);
        return 1;
    }
    std::vector<unsigned> got((size_t)PIX_NUM, 0);

    Vsgm_new_4* top = new Vsgm_new_4;
    top->sgm_clk = 0;
    top->rst_n = 0;
    top->cmr_vsync_fifo_empty = 1;
    top->cmr1_line_fifo_empty = 1;
    top->cmr2_line_fifo_empty = 1;
    top->cmr1_census = 0;
    top->cmr2_census = 0;
    top->eval();

    long rd_index = 0;
    long out_index = 0;
    long hsync_cnt = 0;
    long vsync_cnt = 0;
    int  census_rd_strobe = 0;

    auto cycle = [&]() {
        top->sgm_clk = 0;
        top->eval();
        if (!top->rst_n) {
            top->cmr1_census = 0;
            top->cmr2_census = 0;
            rd_index = 0;
            out_index = 0;
            hsync_cnt = 0;
            vsync_cnt = 0;
        } else {
            if (census_rd_strobe) {
                if (rd_index < PIX_NUM) {
                    top->cmr1_census = left[(size_t)rd_index];
                    top->cmr2_census = right[(size_t)rd_index];
                    rd_index++;
                } else {
                    top->cmr1_census = 0;
                    top->cmr2_census = 0;
                }
            }
            if (top->disparity_href && out_index < PIX_NUM) {
                got[(size_t)out_index] = top->disparity;
                out_index++;
            }
            if (top->disparity_hsync) hsync_cnt++;
            if (top->disparity_vsync) vsync_cnt++;
        }
        unsigned rd_en_snap = top->cmr_census_fifo_rd_en;
        top->sgm_clk = 1;
        top->eval();
        census_rd_strobe = top->rst_n ? (int)rd_en_snap : 0;
    };

    for (int i = 0; i < 10; i++) cycle();
    top->rst_n = 1;
    for (int i = 0; i < 5; i++) cycle();

    top->cmr1_line_fifo_empty = 0;
    top->cmr2_line_fifo_empty = 0;
    top->cmr_vsync_fifo_empty = 0;
    cycle();
    cycle();
    top->cmr_vsync_fifo_empty = 1;

    long timeout_cnt = 0;
    // The optimised core is 6 cycles/pixel (was 4), so allow enough time for
    // the legacy wrapper's FIFO and start-up latency.
    while (out_index < PIX_NUM && timeout_cnt < 8 * PIX_NUM + 200000) {
        cycle();
        timeout_cnt++;
    }
    for (long i = 0; i < 100; i++) cycle();

    long mismatch = 0;
    double abs_sum = 0.0;
    unsigned max_err = 0;
    for (long k = 0; k < PIX_NUM; k++) {
        if (got[(size_t)k] != exp[(size_t)k]) {
            mismatch++;
            if (mismatch <= 8)
                printf("[CMP] pixel %ld (r=%ld c=%ld): got=%u exp=%u\n",
                       k, k / IMG_W, k % IMG_W, got[(size_t)k], exp[(size_t)k]);
        }
        unsigned e = got[(size_t)k] > exp[(size_t)k] ? got[(size_t)k] - exp[(size_t)k]
                                                     : exp[(size_t)k] - got[(size_t)k];
        abs_sum += e;
        if (e > max_err) max_err = e;
    }

    FILE* f = fopen(argv[4], "w");
    if (!f) { fprintf(stderr, "cannot write %s\n", argv[4]); return 1; }
    for (long k = 0; k < PIX_NUM; k++) fprintf(f, "%04X\n", got[(size_t)k]);
    fclose(f);

    bool pass = (mismatch == 0 && out_index == PIX_NUM &&
                 hsync_cnt == IMG_H && vsync_cnt == 1);
    printf("sgm_new_4 wrapper check (Verilator): W=%d H=%d\n", IMG_W, IMG_H);
    printf("  pixels captured        : %ld\n", out_index);
    printf("  disparity_hsync pulses : %ld (expect %d)\n", hsync_cnt, IMG_H);
    printf("  disparity_vsync pulses : %ld (expect 1)\n", vsync_cnt);
    printf("  mismatching pixels     : %ld / %ld\n", mismatch, PIX_NUM);
    printf("  MAE                    : %.4f\n", abs_sum / PIX_NUM);
    printf("  max abs error          : %u\n", max_err);
    printf("  result                 : %s\n", pass ? "PASS (bit-exact)" : "FAIL");

    top->final();
    delete top;
    return pass ? 0 : 1;
}
