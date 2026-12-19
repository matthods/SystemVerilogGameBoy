// tb_timer.sv
// Self-checking testbench for rtl/io/timer.sv.
//
// Run from sim/ (scripts/clean_sim.bat removes the output):
//   xvlog -sv ../rtl/io/timer.sv tb_timer.sv
//   xelab tb_timer -s tb_timer_sim
//   xsim tb_timer_sim -runall
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_timer;
    logic       clk = 1'b0;
    logic       rst = 1'b1;
    logic       tick = 1'b0;
    logic       sel = 1'b0;
    logic [1:0] reg_addr = 2'd0;
    logic       we = 1'b0;
    logic [7:0] wdata = 8'h00;
    logic [7:0] rdata;
    logic       timer_irq;

    timer dut (.*);

    always #5 clk = ~clk;

    localparam logic [1:0] DIV = 2'd0, TIMA = 2'd1, TMA = 2'd2, TAC = 2'd3;

    int tests = 0, errors = 0;
    int irqs  = 0;

    always @(posedge clk) if (timer_irq) irqs++;

    task automatic check(input string what, input int got, input int exp);
        tests++;
        if (got !== exp) begin
            errors++;
            $display("FAIL %-24s got=%0d exp=%0d", what, got, exp);
        end
    endtask

    // Inputs change on the falling edge
    task automatic write(input logic [1:0] r, input logic [7:0] d);
        @(negedge clk);
        sel = 1'b1;  we = 1'b1;  reg_addr = r;  wdata = d;
        @(negedge clk);
        sel = 1'b0;  we = 1'b0;
    endtask

    task automatic check_reg(input string what, input logic [1:0] r, input logic [7:0] exp);
        @(negedge clk);
        sel = 1'b1;  reg_addr = r;
        @(negedge clk);
        sel = 1'b0;
        check(what, rdata, exp);
    endtask

    // n machine cycles, a few clocks apart
    task automatic ticks(input int n);
        repeat (n) begin
            @(negedge clk) tick = 1'b1;
            @(negedge clk) tick = 1'b0;
            repeat (2) @(negedge clk);
        end
    endtask

    task automatic reset();
        @(negedge clk) rst = 1'b1;
        repeat (2) @(negedge clk);
        rst  = 1'b0;
        irqs = 0;
    endtask

    initial begin
        static int period [4] = '{256, 4, 16, 64};      // ticks per count, by TAC[1:0]

        reset();
        check_reg("DIV after reset",  DIV,  8'h00);
        check_reg("TIMA after reset", TIMA, 8'h00);
        check_reg("TMA after reset",  TMA,  8'h00);
        check_reg("TAC after reset",  TAC,  8'hF8);

        write(TMA, 8'hA5);   check_reg("TMA readback",  TMA,  8'hA5);
        write(TIMA, 8'h3C);  check_reg("TIMA readback", TIMA, 8'h3C);
        write(TAC, 8'h06);   check_reg("TAC readback",  TAC,  8'hFE);

        // DIV counts every 64 ticks, and any write clears it
        reset();
        ticks(63);           check_reg("DIV 63 ticks",  DIV, 8'h00);
        ticks(1);            check_reg("DIV 64 ticks",  DIV, 8'h01);
        ticks(64 * 4);       check_reg("DIV 320 ticks", DIV, 8'h05);
        write(DIV, 8'h99);   check_reg("DIV cleared",   DIV, 8'h00);

        // Each rate
        for (int s = 0; s < 4; s++) begin
            reset();
            write(TAC, 8'h04 | s);
            ticks(period[s] - 1);
            check_reg($sformatf("rate %0d not yet", s), TIMA, 8'h00);
            ticks(1);
            check_reg($sformatf("rate %0d first", s), TIMA, 8'h01);
            ticks(period[s] * 9);
            check_reg($sformatf("rate %0d tenth", s), TIMA, 8'h0A);
        end

        // Disabled: DIV runs, TIMA does not
        reset();
        write(TAC, 8'h01);
        ticks(100);
        check_reg("disabled TIMA", TIMA, 8'h00);
        check_reg("disabled DIV",  DIV,  8'h01);

        // Overflow: reload from TMA, exactly one interrupt pulse
        reset();
        write(TMA, 8'hF0);
        write(TIMA, 8'hFE);
        write(TAC, 8'h05);
        ticks(4);
        check_reg("before overflow", TIMA, 8'hFF);
        check("no irq yet", irqs, 0);
        ticks(4);
        check_reg("reloaded", TIMA, 8'hF0);
        check("one irq", irqs, 1);
        ticks(4 * 16);
        check("irq every 16 counts", irqs, 2);

        // Hardware quirk: clearing DIV while the selected bit is high counts once
        reset();
        write(TAC, 8'h05);
        ticks(2);                       // counter[1] is now 1
        write(DIV, 8'h00);
        check_reg("DIV write count", TIMA, 8'h01);

        $display("tb_timer: %0d tests, %0d errors", tests, errors);
        if (errors == 0) $display("tb_timer: PASSED");
        else             $display("tb_timer: FAILED");
        $finish;
    end

endmodule
