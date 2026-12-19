// tb_joypad.sv
// Self-checking testbench for rtl/io/joypad.sv.
//
// Run from sim/ (scripts/clean_sim.bat removes the output):
//   xvlog -sv ../rtl/io/joypad.sv tb_joypad.sv
//   xelab tb_joypad -s tb_joypad_sim
//   xsim tb_joypad_sim -runall
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_joypad;
    logic       clk = 1'b0;
    logic       rst = 1'b1;
    logic       sel = 1'b0;
    logic       we = 1'b0;
    logic [7:0] wdata = 8'h00;
    logic [7:0] rdata;
    logic [7:0] buttons = 8'h00;
    logic       joypad_irq;

    joypad dut (.*);

    always #5 clk = ~clk;

    // Button bits: {Start, Select, B, A, Down, Up, Left, Right}
    localparam logic [7:0] RIGHT = 8'h01, LEFT = 8'h02, UP = 8'h04, DOWN = 8'h08;
    localparam logic [7:0] A     = 8'h10, B    = 8'h20, SELECT = 8'h40, START = 8'h80;

    // Row selects written to P1
    localparam logic [7:0] SEL_DIR    = 8'h20;   // bit 4 = 0
    localparam logic [7:0] SEL_ACTION = 8'h10;   // bit 5 = 0
    localparam logic [7:0] SEL_BOTH   = 8'h00;
    localparam logic [7:0] SEL_NONE   = 8'h30;

    int tests = 0, errors = 0;
    int irqs  = 0;

    always @(posedge clk) if (joypad_irq) irqs++;

    task automatic check(input string what, input int got, input int exp);
        tests++;
        if (got !== exp) begin
            errors++;
            $display("FAIL %-36s got=%02h exp=%02h", what, got, exp);
        end
    endtask

    task automatic write_p1(input logic [7:0] v);
        @(negedge clk);
        sel = 1'b1; we = 1'b1; wdata = v;
        @(negedge clk);
        sel = 1'b0; we = 1'b0;
    endtask

    // rdata is registered and the buttons pass through 2 flip-flops: wait a few clocks
    task automatic read_p1(output logic [7:0] v);
        repeat (4) @(negedge clk);
        v = rdata;
    endtask

    task automatic press(input logic [7:0] b);
        @(negedge clk);
        buttons = b;
    endtask

    task automatic expect_p1(input string what, input logic [7:0] exp);
        logic [7:0] v;
        read_p1(v);
        check(what, v, exp);
    endtask

    task automatic expect_irqs(input string what, input int exp);
        repeat (4) @(negedge clk);
        check(what, irqs, exp);
        irqs = 0;
    endtask

    initial begin
        repeat (3) @(negedge clk);
        rst = 1'b0;

        // ---- After reset: both rows selected, nothing pressed ----
        expect_p1("reset value 0xCF", 8'hCF);

        // ---- Direction row ----
        write_p1(SEL_DIR);
        expect_p1("dir row, nothing pressed", 8'hEF);
        irqs = 0;
        press(RIGHT);
        expect_p1("dir row, Right", 8'hEE);
        expect_irqs("irq on Right press", 1);
        press(RIGHT | UP);
        expect_p1("dir row, Right+Up", 8'hEA);
        expect_irqs("irq on Up press", 1);
        press(LEFT | DOWN);
        expect_p1("dir row, Left+Down", 8'hE5);
        press(8'h00);
        expect_p1("dir row, released", 8'hEF);
        expect_irqs("Left+Down press only (release: none)", 1);

        // Action buttons are invisible in the direction row
        press(A | B | SELECT | START);
        expect_p1("dir row ignores action buttons", 8'hEF);
        expect_irqs("no irq for unselected row", 0);
        press(8'h00);

        // ---- Action row ----
        write_p1(SEL_ACTION);
        expect_p1("action row, nothing pressed", 8'hDF);
        press(A);
        expect_p1("action row, A", 8'hDE);
        press(B);
        expect_p1("action row, B", 8'hDD);
        press(SELECT);
        expect_p1("action row, Select", 8'hDB);
        press(START);
        expect_p1("action row, Start", 8'hD7);
        expect_irqs("4 action presses", 4);
        press(RIGHT | LEFT | UP | DOWN);
        expect_p1("action row ignores directions", 8'hDF);
        expect_irqs("no irq for unselected row", 0);
        press(8'h00);

        // ---- Both rows: a bit is 0 if either button is pressed ----
        write_p1(SEL_BOTH);
        press(RIGHT | B);
        expect_p1("both rows, Right+B", 8'hCC);
        expect_irqs("both rows irq", 1);
        press(8'h00);

        // ---- Neither row ----
        write_p1(SEL_NONE);
        press(8'hFF);
        expect_p1("no row selected", 8'hFF);
        expect_irqs("no irq with no row", 0);

        // Selecting a row while a button is held makes a bit fall: irq
        write_p1(SEL_DIR);
        expect_p1("select row with buttons held", 8'hE0);
        expect_irqs("irq when row selected while held", 1);
        press(8'h00);

        // ---- Only bits 5:4 are writable ----
        write_p1(8'hFF);
        expect_p1("write 0xFF keeps only bits 5:4", 8'hFF);
        write_p1(8'h0F);
        expect_p1("write 0x0F keeps only bits 5:4", 8'hCF);

        // ---- Writes without sel are ignored ----
        @(negedge clk); we = 1'b1; wdata = 8'h30;
        @(negedge clk); we = 1'b0;
        expect_p1("write without sel ignored", 8'hCF);

        // ---- Reset puts the select back ----
        write_p1(SEL_NONE);
        @(negedge clk); rst = 1'b1;
        @(negedge clk); rst = 1'b0;
        expect_p1("reset restores 0xCF", 8'hCF);

        $display("tb_joypad: %0d tests, %0d errors", tests, errors);
        $finish;
    end

endmodule
