// Formal harness for the plaintext Pango module `ips2l_rst_sync_v1_3`
// (the 2-FF "reset synchronizer" used in ddr3_std.v: sig_async tied 1'b1).
//
// This is a FORMAL property harness, not RTL of the IP.  It is checked with
// Yosys `read_verilog -formal` + `write_smt2` + `yosys-smtbmc -s z3`.
//
// Properties (for every input sequence `rst_n`, up to the BMC depth):
//   P1  after any posedge with rst_n == 0: sig_synced == 0 and age == 0
//   P2  while rst_n stays 1: sig_synced == (age == 2)
//       => sig_synced is 0 on the first posedge after reset release and rises
//          only on the second posedge (two-flop synchronous release).
// The harness forces rst_n=0 on cycle 0 so the proof starts from reset state.
module formal_rst_sync_top (
    input wire clk,
    input wire rst_n
);
    wire sig_synced;

    ips2l_rst_sync_v1_3 #(.DATA_WIDTH(1), .DFT_VALUE(1'b0)) dut (
        .clk        (clk),
        .rst_n      (rst_n),
        .sig_async  (1'b1),
        .sig_synced (sig_synced)
    );

    // Reference "age" counter: number of consecutive posedges with rst_n=1
    // since the last reset, saturating at 2.
    reg [1:0] age;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) age <= 2'd0;
        else if (age != 2'd2) age <= age + 2'd1;
    end

    reg [3:0] cyc = 4'd0;
    always @(posedge clk) begin
        if (cyc != 4'hF) cyc <= cyc + 4'd1;
    end

    always @(posedge clk) begin
        if (cyc == 4'd0) assume (!rst_n);   // start from a reset cycle
        if (cyc != 4'd0) begin
            if (!rst_n) begin
                assert (sig_synced == 1'b0);
                assert (age == 2'd0);
            end else begin
                assert (sig_synced == (age == 2'd2));
            end
        end
    end
endmodule
