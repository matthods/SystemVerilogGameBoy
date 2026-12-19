// tb_serial.sv
// Self-checking testbench for rtl/io/serial.sv.
//
// Run from sim/ (scripts/clean_sim.bat removes the output):
//   xvlog -sv ../rtl/io/serial.sv tb_serial.sv
//   xelab tb_serial -s tb_serial_sim
//   xsim tb_serial_sim -runall
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_serial;
    localparam int XFER = 16;       // short transfers keep the test quick

    logic       clk = 1'b0;
    logic       rst = 1'b1;
    logic       tick = 1'b0;
    logic       sb_sel = 1'b0, sc_sel = 1'b0, we = 1'b0;
    logic [7:0] wdata = 8'h00, rdata;
    logic       serial_irq, tx_valid;
    logic [7:0] tx_data;

    serial #(.TRANSFER_TICKS(XFER)) dut (.*);

    always #5 clk = ~clk;

    int tests = 0, errors = 0;
    int irqs = 0, txs = 0;
    logic [7:0] last_tx;

    always @(posedge clk) begin
        if (serial_irq) irqs++;
        if (tx_valid) begin
            txs++;
            last_tx = tx_data;
        end
    end

    task automatic check(input string what, input int got, input int exp);
        tests++;
        if (got !== exp) begin
            errors++;
            $display("FAIL %-24s got=%0h exp=%0h", what, got, exp);
        end
    endtask

    task automatic write_sb(input logic [7:0] d);
        @(negedge clk);  sb_sel = 1'b1;  we = 1'b1;  wdata = d;
        @(negedge clk);  sb_sel = 1'b0;  we = 1'b0;
    endtask

    task automatic write_sc(input logic [7:0] d);
        @(negedge clk);  sc_sel = 1'b1;  we = 1'b1;  wdata = d;
        @(negedge clk);  sc_sel = 1'b0;  we = 1'b0;
    endtask

    task automatic read_sb(input string what, input logic [7:0] exp);
        @(negedge clk);  sb_sel = 1'b1;
        @(negedge clk);  sb_sel = 1'b0;
        check(what, rdata, exp);
    endtask

    task automatic read_sc(input string what, input logic [7:0] exp);
        @(negedge clk);  sc_sel = 1'b1;
        @(negedge clk);  sc_sel = 1'b0;
        check(what, rdata, exp);
    endtask

    task automatic ticks(input int n);
        repeat (n) begin
            @(negedge clk) tick = 1'b1;
            @(negedge clk) tick = 1'b0;
            repeat (2) @(negedge clk);
        end
    endtask

    initial begin
        repeat (3) @(negedge clk);
        rst = 1'b0;

        read_sb("SB after reset", 8'h00);
        read_sc("SC after reset", 8'h7E);

        // A normal transfer, as Blargg's ROMs do it
        write_sb(8'h41);
        read_sb("SB readback", 8'h41);
        write_sc(8'h81);
        read_sc("SC busy", 8'hFF);
        ticks(XFER - 1);
        check("not done yet", txs, 0);
        read_sc("SC still busy", 8'hFF);
        ticks(1);
        repeat (2) @(negedge clk);
        check("one byte sent", txs, 1);
        check("byte value", last_tx, 8'h41);
        check("one irq", irqs, 1);
        read_sc("SC done", 8'h7F);
        read_sb("SB after transfer", 8'hFF);

        // Back to back, and SB changing after the start does not change the byte
        write_sb(8'h5A);
        write_sc(8'h81);
        write_sb(8'h00);
        ticks(XFER);
        repeat (2) @(negedge clk);
        check("second byte", last_tx, 8'h5A);
        check("two bytes", txs, 2);
        check("two irqs", irqs, 2);

        // External clock: never finishes
        write_sb(8'h77);
        write_sc(8'h80);
        read_sc("SC external", 8'hFE);
        ticks(XFER * 3);
        check("no external send", txs, 2);
        read_sc("SC still waiting", 8'hFE);

        // Writing bit 7 = 0 aborts a running transfer
        write_sc(8'h81);
        ticks(XFER / 2);
        write_sc(8'h01);
        ticks(XFER * 2);
        check("abort: no send", txs, 2);
        check("abort: no irq", irqs, 2);
        read_sc("SC aborted", 8'h7F);

        $display("tb_serial: %0d tests, %0d errors", tests, errors);
        if (errors == 0) $display("tb_serial: PASSED");
        else             $display("tb_serial: FAILED");
        $finish;
    end

endmodule
