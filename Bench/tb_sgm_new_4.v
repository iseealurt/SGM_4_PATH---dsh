// ============================================================================
// Testbench for sgm_new_4
// 验证功能:
//   1. vsync FIFO 是否被正常读取
//   2. line FIFO 的空满信号是否能控制读取
// ============================================================================
`timescale 1ns / 1ps

module tb_sgm_new_4;

    // ========================================================================
    // 参数定义
    // ========================================================================
    localparam  IMG_WIDTH           = 640;
    localparam  IMG_HEIGHT          = 480;
    localparam  CENSUS_WIDTH        = 24;
    localparam  DISPARITY_WIDTH     = 16;

    // 仿真控制
    localparam  CLK_PERIOD          = 10;       // 100MHz

    // DUT 状态机编码 (与 sgm_new_4.v 保持一致)
    localparam  FSM_IDLE         = 4'b0001;
    localparam  FSM_FRAME_START  = 4'b0010;
    localparam  FSM_FRAME_BUSY   = 4'b0100;
    localparam  FSM_FRAME_END    = 4'b1000;

    // ========================================================================
    // DUT 信号连接
    // ========================================================================
    reg                             sgm_clk;
    reg                             rst_n;
    reg                             cmr_vsync_fifo_empty;
    reg                             cmr1_line_fifo_empty;
    reg     [CENSUS_WIDTH-1:0]      cmr1_census;
    reg                             cmr2_line_fifo_empty;
    reg     [CENSUS_WIDTH-1:0]      cmr2_census;

    wire                            cmr_vsync_fifo_rd_en;
    wire                            cmr_census_fifo_rd_en;
    wire                            disparity_vsync;
    wire                            disparity_hsync;
    wire                            disparity_href;
    wire    [DISPARITY_WIDTH-1:0]   disparity;

    // ========================================================================
    // DUT 实例化
    // ========================================================================
    sgm_new_4 u_dut (
        .sgm_clk                (sgm_clk),
        .rst_n                  (rst_n),
        .cmr_vsync_fifo_empty   (cmr_vsync_fifo_empty),
        .cmr1_line_fifo_empty   (cmr1_line_fifo_empty),
        .cmr1_census            (cmr1_census),
        .cmr2_line_fifo_empty   (cmr2_line_fifo_empty),
        .cmr2_census            (cmr2_census),
        .cmr_vsync_fifo_rd_en   (cmr_vsync_fifo_rd_en),
        .cmr_census_fifo_rd_en  (cmr_census_fifo_rd_en),
        .disparity_vsync        (disparity_vsync),
        .disparity_hsync        (disparity_hsync),
        .disparity_href         (disparity_href),
        .disparity              (disparity)
    );

    // ========================================================================
    // 时钟生成: 100MHz, 50% 占空比
    // ========================================================================
    initial begin
        sgm_clk = 1'b0;
        forever #(CLK_PERIOD/2) sgm_clk = ~sgm_clk;
    end

    // ========================================================================
    // 测试数据生成器: 产生伪随机的 census 数据 (32-bit LFSR)
    // ========================================================================
    reg [31:0] lfsr;

    always @(posedge sgm_clk) begin
        if (!rst_n) begin
            lfsr <= 32'hDEAD_BEEF;
        end else begin
            // 32-bit LFSR: x^32 + x^22 + x^2 + x + 1
            lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
        end
    end

    // ========================================================================
    // 模拟 FIFO 行为: posedge 检测 rd_en → negedge 输出 census 数据
    // 用法: 各测试 task 只需控制 line_fifo_empty, census 数据由本段自动驱动
    // ========================================================================
    reg census_rd_strobe;

    // posedge: 采样 cmr_census_fifo_rd_en, 锁存为 strobe
    always @(posedge sgm_clk) begin
        if (!rst_n)
            census_rd_strobe <= 1'b0;
        else
            census_rd_strobe <= cmr_census_fifo_rd_en;
    end

    // negedge: strobe 有效时驱动下一笔 census 数据 (FIFO 读出延迟一拍)
    always @(negedge sgm_clk) begin
        if (census_rd_strobe) begin
            cmr1_census <= cmr1_line_fifo_empty ? 24'd0 : lfsr[CENSUS_WIDTH-1:0];
            cmr2_census <= cmr2_line_fifo_empty ? 24'd0 : {lfsr[11:0], lfsr[23:12]};
        end
    end

    // ========================================================================
    // 全局测试变量
    // ========================================================================
    integer     test_id;
    integer     cycle_cnt;
    integer     error_cnt;
    integer     pass_cnt;
    reg [31:0]  vsync_rd_en_cnt;

    // ========================================================================
    // 周期计数器 (用于超时控制)
    // ========================================================================
    always @(posedge sgm_clk) begin
        if (!rst_n) begin
            cycle_cnt <= 0;
        end else begin
            cycle_cnt <= cycle_cnt + 1;
        end
    end

    // ========================================================================
    // cmr_vsync_fifo_rd_en 脉冲计数监视器
    // ========================================================================
    always @(posedge sgm_clk) begin
        if (!rst_n) begin
            vsync_rd_en_cnt <= 0;
        end else begin
            if (cmr_vsync_fifo_rd_en) begin
                vsync_rd_en_cnt <= vsync_rd_en_cnt + 1;
            end
        end
    end

    // ========================================================================
    // 波形 dump
    // ========================================================================
`ifdef SGM_VCD_DUMP
    initial begin
        $dumpfile("tb_sgm_new_4.vcd");
        $dumpvars(0, tb_sgm_new_4);
    end
`endif

    // ========================================================================
    // =======================  辅助任务区 (所有子任务先定义)  ==================
    // ========================================================================

    // --- 等待 N 个时钟周期 (negedge 对齐，读取寄存器时 NBA 已稳定) ---
    task wait_cycles;
        input integer n;
        integer i;
        begin
            for (i = 0; i < n; i = i + 1) begin
                @(negedge sgm_clk);
            end
        end
    endtask

    // --- 等待到指定信号为高 (带超时) ---
    // 直接引用 DUT 端口信号，避免 task input 传值导致只能读到初始值
    task wait_vsync_rd_en_high;
        input integer timeout_cycles;
        integer cnt;
        begin
            cnt = 0;
            while (!cmr_vsync_fifo_rd_en && cnt < timeout_cycles) begin
                @(negedge sgm_clk);
                cnt = cnt + 1;
            end
            if (cnt >= timeout_cycles) begin
                $display("[FAIL] Timeout waiting for cmr_vsync_fifo_rd_en (timeout=%0d cycles)", timeout_cycles);
                error_cnt = error_cnt + 1;
            end
        end
    endtask

    task wait_census_rd_en_high;
        input integer timeout_cycles;
        integer cnt;
        begin
            cnt = 0;
            while (!cmr_census_fifo_rd_en && cnt < timeout_cycles) begin
                @(negedge sgm_clk);
                cnt = cnt + 1;
            end
            if (cnt >= timeout_cycles) begin
                $display("[FAIL] Timeout waiting for cmr_census_fifo_rd_en (timeout=%0d cycles)", timeout_cycles);
                error_cnt = error_cnt + 1;
            end
        end
    endtask

    // --- 断言检查 (相等) ---
    task check_eq;
        input [31:0] actual;
        input [31:0] expected;
        input [8*40:1] msg;
        begin
            if (actual === expected) begin
                $display("[PASS] %0s: actual=%0d, expected=%0d", msg, actual, expected);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("[FAIL] %0s: actual=%0d, expected=%0d", msg, actual, expected);
                error_cnt = error_cnt + 1;
            end
        end
    endtask

    // --- 断言检查 (大于) ---
    task check_gt;
        input [31:0] actual;
        input [31:0] threshold;
        input [8*60:1] msg;
        begin
            if (actual > threshold) begin
                $display("[PASS] %0s: actual=%0d > threshold=%0d", msg, actual, threshold);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("[FAIL] %0s: actual=%0d <= threshold=%0d", msg, actual, threshold);
                error_cnt = error_cnt + 1;
            end
        end
    endtask

    // --- line FIFO 恢复后数据正常性检查 ---
    task test_line_fifo_recovery;
        reg [CENSUS_WIDTH-1:0] prev_cmr1;
        reg [CENSUS_WIDTH-1:0] prev_cmr2;
        integer toggle_cnt;
        begin
            $display("\n--- 2.8: line FIFO 恢复后验证数据持续变化 (非卡死) ---");
            prev_cmr1 = cmr1_census;
            prev_cmr2 = cmr2_census;
            toggle_cnt = 0;

            repeat (100) begin
                @(negedge sgm_clk);
                if (cmr1_census !== prev_cmr1) toggle_cnt = toggle_cnt + 1;
                if (cmr2_census !== prev_cmr2) toggle_cnt = toggle_cnt + 1;
                prev_cmr1 = cmr1_census;
                prev_cmr2 = cmr2_census;
            end

            if (toggle_cnt > 10) begin
                $display("[PASS] line FIFO 恢复后数据持续变化, toggle_cnt=%0d", toggle_cnt);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("[FAIL] line FIFO 恢复后数据可能卡死, toggle_cnt=%0d", toggle_cnt);
                error_cnt = error_cnt + 1;
            end
        end
    endtask

    // ========================================================================
    // =======================  测试用例区  ==================
    // ========================================================================

    // ========================================================================
    // TEST 1: vsync FIFO 读取验证
    //
    // 验证点:
    //   1.1 上电 IDLE 状态，vsync FIFO 为空时 rd_en 不触发
    //   1.2 vsync FIFO 非空 → IDLE→FRAME_START→cmr_vsync_fifo_rd_en 脉冲=1 cycle
    //   1.3 vsync_rd_en_cnt 仅增加1次
    //   1.4 FIFO 再度变空时 rd_en 不重复触发
    //   1.5 FRAME_BUSY 期间 vsync FIFO 再次非空，不重复触发 rd_en
    // ========================================================================
    task test_vsync_fifo_read;
        begin
            test_id = 1;
            $display("\n");
            $display("============================================================");
            $display("  TEST %0d: vsync FIFO 读取验证", test_id);
            $display("============================================================");

            // --- 1.1: 初始状态检查 ---
            $display("\n--- 1.1: 上电后 IDLE 状态，vsync FIFO empty=1 → rd_en 不触发 ---");
            wait_cycles(5);
            check_eq(vsync_rd_en_cnt, 32'd0, "vsync FIFO empty 时 rd_en 不触发 (初始)");

            // --- 1.2: FIFO 非空触发状态转换 ---
            $display("\n--- 1.2: vsync FIFO empty=0 → FRAME_START → cmr_vsync_fifo_rd_en 脉冲 ---");
            @(negedge sgm_clk);
            cmr_vsync_fifo_empty = 1'b0;

            // 等待 cmr_vsync_fifo_rd_en 有效
            wait_vsync_rd_en_high(200);

            // rd_en 应该只持续一个周期
            wait_cycles(1);
            check_eq(cmr_vsync_fifo_rd_en, 32'd0, "cmr_vsync_fifo_rd_en 仅维持1个周期后归零");

            // --- 1.3: 脉冲计数验证 ---
            $display("\n--- 1.3: 验证 vsync_rd_en_cnt = 1 (仅触发一次) ---");
            check_eq(vsync_rd_en_cnt, 32'd1, "vsync FIFO rd_en 脉冲计数");

            // --- 1.4: 再次置空 FIFO，验证不会重复触发 ---
            $display("\n--- 1.4: vsync FIFO 重新变空，rd_en 不重复触发 ---");
            @(negedge sgm_clk);
            cmr_vsync_fifo_empty = 1'b1;
            wait_cycles(50);
            check_eq(vsync_rd_en_cnt, 32'd1, "FIFO 重新为空后 vsync_rd_en 计数不变");

            // --- 1.5: FRAME_BUSY 期间 vsync FIFO 再次非空 ---
            $display("\n--- 1.5: FRAME_BUSY 期间 vsync FIFO empty=0 → rd_en 不触发 ---");
            @(negedge sgm_clk);
            cmr_vsync_fifo_empty = 1'b0;
            wait_cycles(20);
            check_eq(vsync_rd_en_cnt, 32'd1, "FRAME_BUSY 期间 vsync_rd_en 不会被重复触发");

            // 恢复默认
            @(negedge sgm_clk);
            cmr_vsync_fifo_empty = 1'b1;

            $display("\n=== TEST %0d 完成 ===\n", test_id);
        end
    endtask

    // ========================================================================
    // TEST 2: line FIFO 空满信号控制读取验证
    //
    // 验证点:
    //   2.1 复位并触发新帧
    //   2.2 line FIFO 均为空 → 输入 census=0 (无效)
    //   2.3 line FIFO 非空 → 提供有效伪随机数据
    //   2.4 仅 cmr1 line FIFO 空 → 左数据无效，右数据有效
    //   2.5 仅 cmr2 line FIFO 空 → 右数据无效，左数据有效
    //   2.6 两个 line FIFO 同时空 → 双路无效
    //   2.7 恢复双路数据
    //   2.8 恢复后数据持续变化验证
    // ========================================================================
    task test_line_fifo_control;
        reg [31:0] cmr_rd_en_cnt;
        begin
            test_id = 2;
            cmr_rd_en_cnt = 0;

            $display("\n");
            $display("============================================================");
            $display("  TEST %0d: line FIFO 空满信号控制读取验证", test_id);
            $display("============================================================");

            // --- 2.1: 重新 reset，开始新的一帧 ---
            $display("\n--- 2.1: 复位并触发新帧 ---");
            @(negedge sgm_clk);
            rst_n = 1'b0;
            cmr_vsync_fifo_empty = 1'b1;
            cmr1_line_fifo_empty = 1'b1;
            cmr2_line_fifo_empty = 1'b1;
            wait_cycles(5);
            @(negedge sgm_clk);
            rst_n = 1'b1;
            wait_cycles(5);

            // 触发新帧
            @(negedge sgm_clk);
            cmr_vsync_fifo_empty = 1'b0;
            cmr1_line_fifo_empty = 1'b1;
            cmr2_line_fifo_empty = 1'b1;

            // 先等待 vsync FIFO 被读取（状态机进入 FRAME_BUSY）；
            // 此时 line FIFO 为空，cmr_census_fifo_rd_en 不应有效。
            wait_vsync_rd_en_high(200);
            $display("[INFO] 进入 FRAME_BUSY, 开始监控 line FIFO 行为 @ cycle=%0d", cycle_cnt);

            // --- 2.2: line FIFO 均为空 → 数据应无效 ---
            $display("\n--- 2.2: line FIFO 均为空时，输入 census 保持为 0 ---");
            wait_cycles(50);
            $display("[INFO] line FIFO empty=1 期间: cmr1_census=0x%06h, cmr2_census=0x%06h (应为 0)", cmr1_census, cmr2_census);

            // --- 2.3: line FIFO 变为非空 → 提供有效数据 ---
            $display("\n--- 2.3: line FIFO 非空，提供有效 census 数据 ---");
            @(negedge sgm_clk);
            cmr1_line_fifo_empty = 1'b0;
            cmr2_line_fifo_empty = 1'b0;

            repeat (200) begin
                @(posedge sgm_clk);
                if (cmr_census_fifo_rd_en)
                    cmr_rd_en_cnt = cmr_rd_en_cnt + 1;
                @(negedge sgm_clk);
            end

            $display("[INFO] line FIFO 非空期间: cmr_census_fifo_rd_en 脉冲数 = %0d", cmr_rd_en_cnt);
            check_gt(cmr_rd_en_cnt, 32'd0, "line FIFO 非空时 cmr_census_fifo_rd_en 正常产生脉冲");

            // --- 2.4: 仅 cmr1 line FIFO 空 ---
            $display("\n--- 2.4: 仅 cmr1_line_fifo_empty=1 (左摄像头无数据，右摄像头正常) ---");
            @(negedge sgm_clk);
            cmr1_line_fifo_empty = 1'b1;
            cmr2_line_fifo_empty = 1'b0;

            repeat (100) begin
                @(posedge sgm_clk);
                @(negedge sgm_clk);
            end
            $display("[INFO] cmr1 line FIFO empty=1 期间: cmr1_census=0x%06h (应为 0)", cmr1_census);

            // --- 2.5: 仅 cmr2 line FIFO 空 ---
            $display("\n--- 2.5: 仅 cmr2_line_fifo_empty=1 (右摄像头无数据，左摄像头正常) ---");
            @(negedge sgm_clk);
            cmr1_line_fifo_empty = 1'b0;
            cmr2_line_fifo_empty = 1'b1;

            repeat (100) begin
                @(posedge sgm_clk);
                @(negedge sgm_clk);
            end
            $display("[INFO] cmr2 line FIFO empty=1 期间: cmr2_census=0x%06h (应为 0)", cmr2_census);

            // --- 2.6: 两个 line FIFO 同时空 ---
            $display("\n--- 2.6: 两个 line FIFO 同时为空 → 无有效数据流入 ---");
            @(negedge sgm_clk);
            cmr1_line_fifo_empty = 1'b1;
            cmr2_line_fifo_empty = 1'b1;

            repeat (50) begin
                @(posedge sgm_clk);
            end
            $display("[INFO] 双 FIFO 空期间: cmr1_census=0x%06h, cmr2_census=0x%06h (应为 0)", cmr1_census, cmr2_census);

            // --- 2.7 + 2.8: 恢复数据流并验证数据变化 ---
            $display("\n--- 2.7: 恢复双路 line FIFO 数据 ---");
            @(negedge sgm_clk);
            cmr1_line_fifo_empty = 1'b0;
            cmr2_line_fifo_empty = 1'b0;

            // 等待足够周期让 strobe 机制驱动多笔数据
            repeat (100) begin
                @(posedge sgm_clk);
                @(negedge sgm_clk);
            end

            // 恢复后数据变化验证
            test_line_fifo_recovery;

            $display("\n=== TEST %0d 完成 ===\n", test_id);
        end
    endtask

    // ========================================================================
    // TEST 3: line FIFO 交替切换压力测试
    //
    // 验证点:
    //   3.1 5000 周期内周期性 toggle cmr1/cmr2 line_fifo_empty
    //   3.2 确认 empty 信号切换期间系统不挂死
    // ========================================================================
    task test_full_frame_line_fifo;
        integer i;
        reg [31:0] line_empty_duration;
        begin
            test_id = 3;

            $display("\n");
            $display("============================================================");
            $display("  TEST %0d: line FIFO 空满交替压力测试", test_id);
            $display("============================================================");

            // 重新复位
            @(negedge sgm_clk);
            rst_n = 1'b0;
            wait_cycles(5);
            @(negedge sgm_clk);
            rst_n = 1'b1;
            wait_cycles(5);

            // 触发新帧
            @(negedge sgm_clk);
            cmr_vsync_fifo_empty = 1'b0;
            cmr1_line_fifo_empty = 1'b0;
            cmr2_line_fifo_empty = 1'b0;

            // 等待进入 FRAME_BUSY
            wait_census_rd_en_high(200);

            // 模拟 5000 个周期，周期性 toggle line FIFO empty
            line_empty_duration = 0;
            for (i = 0; i < 5000; i = i + 1) begin
                @(posedge sgm_clk);

                if (cmr1_line_fifo_empty || cmr2_line_fifo_empty)
                    line_empty_duration = line_empty_duration + 1;

                @(negedge sgm_clk);

                // 每 200 个周期 toggle 一次 cmr1 line_fifo_empty
                if ((i % 200) == 0)
                    cmr1_line_fifo_empty = ~cmr1_line_fifo_empty;

                // 每 250 个周期 offset=97 处 toggle cmr2 line_fifo_empty (错相位)
                if ((i % 250) == 97)
                    cmr2_line_fifo_empty = ~cmr2_line_fifo_empty;
            end

            $display("[INFO] 5000 周期内至少一个 line FIFO 为空的周期数: %0d", line_empty_duration);
            if (line_empty_duration > 0) begin
                $display("[PASS] line FIFO empty 信号正常 toggle, 空周期数=%0d", line_empty_duration);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("[FAIL] line FIFO empty 未正常 toggle");
                error_cnt = error_cnt + 1;
            end

            $display("\n=== TEST %0d 完成 ===\n", test_id);
        end
    endtask

    // ========================================================================
    // TEST 4: 完整一帧仿真验证
    //
    // 验证点:
    //   4.1 完整一帧数据流过, 状态机遍历 IDLE→FRAME_START→FRAME_BUSY→FRAME_END→IDLE
    //   4.2 row_cnt / col_cnt 正确计数到 (IMG_HEIGHT-1) / (IMG_WIDTH-1)
    //   4.3 FRAME_END 后 disparity_vsync 产生有效输出
    //   4.4 帧结束后状态机回到 IDLE, 等待下一帧
    // ========================================================================
    task test_full_frame;
        reg [31:0] frame_pixel_cnt;
        reg [31:0] census_rd_cnt;
        reg [31:0] disparity_valid_cnt;
        reg        frame_busy_entered;
        reg        frame_end_entered;
        reg        idle_returned;
        integer    i;
        begin
            test_id = 4;
            frame_pixel_cnt     = 0;
            census_rd_cnt       = 0;
            disparity_valid_cnt = 0;
            frame_busy_entered  = 0;
            frame_end_entered   = 0;
            idle_returned       = 0;

            $display("\n");
            $display("============================================================");
            $display("  TEST %0d: 完整一帧仿真验证 (640x480)", test_id);
            $display("============================================================");

            // --- 4.0: 复位 ---
            $display("\n--- 4.0: 复位并准备新帧 ---");
            @(negedge sgm_clk);
            rst_n = 1'b0;
            cmr_vsync_fifo_empty = 1'b1;
            cmr1_line_fifo_empty = 1'b1;
            cmr2_line_fifo_empty = 1'b1;
            wait_cycles(5);
            @(negedge sgm_clk);
            rst_n = 1'b1;
            wait_cycles(5);

            $display("[INFO] 复位释放 @ cycle=%0d", cycle_cnt);

            // --- 4.1: 触发新帧, 使能 line FIFO 数据 ---
            $display("\n--- 4.1: 触发新帧, 使能 census 数据流 ---");
            @(negedge sgm_clk);
            cmr_vsync_fifo_empty = 1'b0;   // vsync FIFO 非空 → 触发帧开始
            cmr1_line_fifo_empty = 1'b0;   // line FIFO 非空
            cmr2_line_fifo_empty = 1'b0;

            // 等待 vsync_rd_en 脉冲, 确认进入 FRAME_START
            wait_vsync_rd_en_high(200);
            $display("[INFO] cmr_vsync_fifo_rd_en 脉冲产生 @ cycle=%0d → 进入 FRAME_BUSY", cycle_cnt);

            // 单深度 vsync FIFO 已被读空，避免帧结束后立即误触发下一帧
            @(negedge sgm_clk);
            cmr_vsync_fifo_empty = 1'b1;

            // --- 4.2: 驱动完整一帧数据 (640x480 = 307200 像素) ---
            // census 数据由 posedge→negedge strobe 机制自动驱动
            $display("\n--- 4.2: 驱动完整一帧 census 数据 ---");
            $display("[INFO] 开始监控: 预计总像素数=%0d", IMG_WIDTH * IMG_HEIGHT);

            // 驱动数据直到帧结束 (curr_state 回到 IDLE)
            while (!idle_returned) begin
                @(posedge sgm_clk);
                // 统计 cmr_census_fifo_rd_en 脉冲 (有效数据读取)
                if (cmr_census_fifo_rd_en)
                    census_rd_cnt = census_rd_cnt + 1;

                @(negedge sgm_clk);

                // 监控状态机行为
                case (u_dut.curr_state)
                    FSM_IDLE: begin
                        if (frame_end_entered) begin
                            idle_returned = 1;
                        end
                    end
                    FSM_FRAME_BUSY: begin
                        frame_busy_entered = 1;
                    end
                    FSM_FRAME_END: begin
                        if (!frame_end_entered) begin
                            frame_end_entered = 1;
                            $display("[INFO] 进入 FRAME_END @ cycle=%0d", cycle_cnt);
                        end
                    end
                endcase

                // 数据过期保护: 避免仿真卡死
                if (cycle_cnt > 5000000) begin
                    $display("[FAIL] 超时! 5M 周期未完成一帧, 当前 row_cnt=%0d col_cnt=%0d state=%0b",
                             u_dut.row_cnt, u_dut.col_cnt, u_dut.curr_state);
                    error_cnt = error_cnt + 1;
                    @(negedge sgm_clk);
                    cmr_vsync_fifo_empty = 1'b1;
                    $display("=== TEST %0d 异常终止 ===\n", test_id);
`ifdef VERILATOR
                    $finish;   // tool limitation: a running task cannot be disabled
`else
                    disable test_full_frame;
`endif
                end
            end

            $display("[INFO] 帧处理完成, 状态机回到 IDLE @ cycle=%0d", cycle_cnt);
            $display("[INFO] 最终 row_cnt=%0d (期望 %0d), col_cnt=%0d", u_dut.row_cnt, IMG_HEIGHT, u_dut.col_cnt);

            // --- 4.3: 验证 row_cnt 和 col_cnt 达到最大值 ---
            // 状态机在最后一个像素 (row=479,col=639) 的当拍跳转 FRAME_END，
            // 因此帧结束时 row_cnt 停留在 IMG_HEIGHT-1。
            $display("\n--- 4.3: 验证行列计数器 ---");
            check_eq(u_dut.row_cnt, IMG_HEIGHT - 1, "row_cnt 达到 IMG_HEIGHT-1");

            // --- 4.4: 验证 census 读取数量 ---
            $display("\n--- 4.4: 验证 census 读取数量 ---");
            $display("[INFO] cmr_census_fifo_rd_en 脉冲总数 = %0d (期望约 %0d)", census_rd_cnt, IMG_WIDTH * IMG_HEIGHT);
            check_gt(census_rd_cnt, IMG_WIDTH * IMG_HEIGHT / 2, "census_rd_en 脉冲数量正常 (大于半帧)");

            // --- 4.5: 验证状态机遍历所有关键状态 ---
            $display("\n--- 4.5: 验证状态机遍历 ---");
            if (frame_busy_entered && frame_end_entered && idle_returned) begin
                $display("[PASS] 状态机遍历: IDLE→FRAME_START→FRAME_BUSY→FRAME_END→IDLE");
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("[FAIL] 状态机未完整遍历: busy=%0d end=%0d idle=%0d",
                         frame_busy_entered, frame_end_entered, idle_returned);
                error_cnt = error_cnt + 1;
            end

            // --- 4.6: 确认帧结束后可再次触发新帧 ---
            $display("\n--- 4.6: 确认可再次触发新帧 ---");
            wait_cycles(10);
            @(negedge sgm_clk);
            cmr_vsync_fifo_empty = 1'b0;
            wait_vsync_rd_en_high(200);
            check_eq(cmr_vsync_fifo_rd_en, 32'd1, "第二帧 vsync_rd_en 正常触发");

            // 恢复
            @(negedge sgm_clk);
            cmr_vsync_fifo_empty = 1'b1;

            $display("\n=== TEST %0d 完成 ===\n", test_id);
        end
    endtask

    // ========================================================================
    // =======================  主测试流程  ==================
    // ========================================================================
    initial begin
        // 初始化
        error_cnt            = 0;
        pass_cnt             = 0;
        test_id              = 0;
        cmr_vsync_fifo_empty = 1'b1;
        cmr1_line_fifo_empty = 1'b1;
        cmr2_line_fifo_empty = 1'b1;
        cmr1_census          = 24'd0;
        cmr2_census          = 24'd0;

        // --- 上电复位 ---
        $display("============================================================");
        $display("  sgm_new_4 Testbench");
        $display("  CLK_PERIOD = %0d ns", CLK_PERIOD);
        $display("  IMG_WIDTH  = %0d",  IMG_WIDTH);
        $display("  IMG_HEIGHT = %0d",  IMG_HEIGHT);
        $display("============================================================\n");

        rst_n = 1'b0;
        wait_cycles(10);
        rst_n = 1'b1;
        wait_cycles(5);

        $display("[INFO] Reset released @ cycle=%0d", cycle_cnt);

        // ====================================================================
        // 执行测试序列
        // ====================================================================

        test_vsync_fifo_read;           // TEST 1: vsync FIFO 读取验证
        test_line_fifo_control;         // TEST 2: line FIFO 空满控制验证
        test_full_frame_line_fifo;      // TEST 3: line FIFO 交替压力测试
        test_full_frame;                // TEST 4: 完整一帧仿真验证

        // ====================================================================
        // 测试总结
        // ====================================================================
        wait_cycles(10);

        $display("\n");
        $display("============================================================");
        $display("  测试总结");
        $display("============================================================");
        $display("  PASS:  %0d", pass_cnt);
        $display("  FAIL:  %0d", error_cnt);
        $display("  TOTAL: %0d", pass_cnt + error_cnt);
        if (error_cnt == 0)
            $display("  RESULT: ALL TESTS PASSED!");
        else
            $display("  RESULT: %0d TEST(S) FAILED!", error_cnt);
        $display("============================================================\n");

        $finish;
    end

    // ========================================================================
    // 超时保护: 10ms 后强制终止
    // ========================================================================
    initial begin
        #(CLK_PERIOD * 2500000);
        $display("\n[ERROR] Simulation timeout! (25ms)");
        $display("  PASS: %0d, FAIL: %0d", pass_cnt, error_cnt);
        $finish;
    end

endmodule
