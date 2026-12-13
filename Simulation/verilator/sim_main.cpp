// ============================================================================
// sim_main.cpp - Verilator harness for tb_sgm_new_4_img
//
// The Verilog testbench cannot drive a Verilator model (Verilator needs a C++
// top level), so this file reproduces its exact event order:
//
//   negedge : present the next census pair, capture disparity when href is high
//   posedge : register cmr_census_fifo_rd_en into the strobe used next negedge
//
// The stimulus / reference files are the same ones the Verilog testbench uses,
// and the output file has the same format, so all three simulators can be
// compared directly.
//
// Usage (from the Simulation directory, after building with run_verilator.sh):
//   ./obj_dir/Vsgm_new_4 [IMG_WIDTH] [IMG_HEIGHT]      (default 640 480)
// ============================================================================
#include "Vsgm_new_4.h"
#include "verilated.h"

#include <cstdio>
#include <cstdlib>
#include <vector>

static int    IMG_W   = 640;
static int    IMG_H   = 480;
static long   PIX_NUM = 0;

static std::vector<unsigned> load_hex(const char* path) {
    std::vector<unsigned> v;
    v.reserve((size_t)PIX_NUM);
    FILE* f = fopen(path, "r");
    if (!f) {
        fprintf(stderr, "cannot open %s\n", path);
        exit(1);
    }
    char buf[512];
    while (fgets(buf, sizeof(buf), f)) {
        char* p = buf;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '/' && *(p + 1) == '/') continue;   // comment line
        unsigned x = 0;
        if (sscanf(p, "%x", &x) == 1) v.push_back(x);
    }
    fclose(f);
    if ((long)v.size() < PIX_NUM) {
        fprintf(stderr, "%s: only %zu entries, need %ld\n", path, v.size(), PIX_NUM);
        exit(1);
    }
    return v;
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);

    if (argc > 1) IMG_W = atoi(argv[1]);
    if (argc > 2) IMG_H = atoi(argv[2]);
    PIX_NUM = (long)IMG_W * IMG_H;

    Vsgm_new_4* top = new Vsgm_new_4;

    std::vector<unsigned> left  = load_hex("../Verification_model/img_l_census.hex");
    std::vector<unsigned> right = load_hex("../Verification_model/img_r_census.hex");
    std::vector<unsigned> exp   = load_hex("../Verification_model/img_exp_disp.hex");
    std::vector<unsigned> got((size_t)PIX_NUM, 0);

    top->sgm_clk = 0;
    top->rst_n = 0;
    top->cmr_vsync_fifo_empty = 1;
    top->cmr1_line_fifo_empty = 1;
    top->cmr2_line_fifo_empty = 1;
    top->cmr1_census = 0;
    top->cmr2_census = 0;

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

        unsigned rd_en_snap = top->cmr_census_fifo_rd_en;   // pre-edge value
        top->sgm_clk = 1;
        top->eval();
        census_rd_strobe = top->rst_n ? (int)rd_en_snap : 0;
    };

    // reset for 10 cycles, then release and idle for 5
    for (int i = 0; i < 10; i++) cycle();
    top->rst_n = 1;
    for (int i = 0; i < 5; i++) cycle();

    // both line FIFOs hold data; pulse the vsync FIFO for two cycles
    top->cmr1_line_fifo_empty = 0;
    top->cmr2_line_fifo_empty = 0;
    top->cmr_vsync_fifo_empty = 0;
    cycle();
    cycle();
    top->cmr_vsync_fifo_empty = 1;

    long timeout_cnt = 0;
    while (out_index < PIX_NUM && timeout_cnt < 4 * PIX_NUM + 200000) {
        cycle();
        timeout_cnt++;
    }
    for (long i = 0; i < 50000; i++) cycle();

    // ------------------------------ compare ------------------------------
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

    FILE* f = fopen("../Verification_model/img_got_disp.hex", "w");
    if (!f) {
        fprintf(stderr, "cannot write img_got_disp.hex\n");
        exit(1);
    }
    for (long k = 0; k < PIX_NUM; k++) fprintf(f, "%04X\n", got[(size_t)k]);
    fclose(f);

    printf("============================================================\n");
    printf("  sgm_new_4 real-image check (Verilator) : W=%d H=%d\n", IMG_W, IMG_H);
    printf("  pixels captured           : %ld\n", out_index);
    printf("  disparity_hsync pulses    : %ld (expect %d)\n", hsync_cnt, IMG_H);
    printf("  disparity_vsync pulses    : %ld (expect 1)\n", vsync_cnt);
    printf("  mismatching pixels        : %ld / %ld\n", mismatch, PIX_NUM);
    printf("  mismatch rate             : %.3f %%\n", 100.0 * mismatch / PIX_NUM);
    printf("  MAE                       : %.4f\n", abs_sum / PIX_NUM);
    printf("  max abs error             : %u\n", max_err);
    if (mismatch == 0 && out_index == PIX_NUM && hsync_cnt == IMG_H && vsync_cnt == 1)
        printf("  RESULT: PASS (bit-exact)\n");
    else if (100.0 * mismatch / PIX_NUM <= 1.0 && out_index == PIX_NUM &&
             hsync_cnt == IMG_H && vsync_cnt == 1)
        printf("  RESULT: PASS (error <= 1%%)\n");
    else
        printf("  RESULT: FAIL\n");
    printf("============================================================\n");

    top->final();
    delete top;
    return 0;
}
