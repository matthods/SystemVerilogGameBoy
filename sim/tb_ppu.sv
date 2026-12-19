// tb_ppu.sv
// Self-checking testbench for rtl/ppu/ppu.sv (timing, registers, interrupts).
// dot_ce pulses once every DOT_DIV clocks (like in gb_top, but faster).
//
// What it tests:
//   1. Register values after reset
//   2. Three full frames, checked dot by dot: dot counter, LY, mode, and
//      the VBlank interrupt (exactly one pulse per frame, at line 144)
//   3. LCD off (LCDC bit 7 = 0) holds LY at 0 with no interrupts; LCD on restarts it
//   4. STAT interrupts: LY=LYC, HBlank, OAM scan, and VBlank sources, and the
//      LYC flag in the STAT register
//   5. Register read/write: writable and read-only bits, unused addresses
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

module tb_ppu;

    localparam int DOT_DIV = 3;

    logic clk = 1'b0;
    always #5 clk = ~clk;

    logic       rst      = 1'b1;
    logic       run_dots = 1'b0;
    int         div      = 0;
    logic       dot_ce;

    always_ff @(posedge clk) begin
        if (rst || !run_dots)        div <= 0;
        else if (div == DOT_DIV - 1) div <= 0;
        else                         div <= div + 1;
    end
    assign dot_ce = run_dots && (div == DOT_DIV - 1);

    logic [3:0] reg_addr  = 4'h0;
    logic       reg_we    = 1'b0;
    logic [7:0] reg_wdata = 8'h00;
    logic [7:0] reg_rdata;
    logic       vblank_irq, stat_irq;
    logic [7:0] ly, lcdc, scy, scx, bgp, obp0, obp1, wy, wx;
    logic [8:0] dot_x;
    logic [1:0] mode;

    ppu dut (
        .clk        (clk),
        .rst        (rst),
        .dot_ce     (dot_ce),
        .reg_addr   (reg_addr),
        .reg_we     (reg_we),
        .reg_wdata  (reg_wdata),
        .reg_rdata  (reg_rdata),
        .vblank_irq (vblank_irq),
        .stat_irq   (stat_irq),
        .ly         (ly),
        .dot_x      (dot_x),
        .mode       (mode),
        .lcdc       (lcdc),
        .scy        (scy),
        .scx        (scx),
        .bgp        (bgp),
        .obp0       (obp0),
        .obp1       (obp1),
        .wy         (wy),
        .wx         (wx)
    );

    // ---------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------
    int errors = 0;

    task automatic fail(input string msg);
        errors++;
        if (errors <= 10) $display("  FAIL @ %0t: %s", $time, msg);
    endtask

    task automatic wr(input logic [3:0] a, input logic [7:0] d);
        reg_addr = a; reg_wdata = d; reg_we = 1'b1;
        @(posedge clk); #1;
        reg_we = 1'b0;
    endtask

    task automatic rd(input logic [3:0] a, output logic [7:0] d);
        reg_addr = a;
        @(posedge clk); #1;          // registered read: data is valid one clock later
        d = reg_rdata;
    endtask

    task automatic expect_reg(input logic [3:0] a, input logic [7:0] exp, input string what);
        logic [7:0] got;
        rd(a, got);
        if (got !== exp) fail($sformatf("%s: read %02h, expected %02h", what, got, exp));
    endtask

    // Wait until LY reaches a line (with a time limit)
    task automatic wait_ly(input int target);
        int guard = 0;
        while (ly !== target[7:0]) begin
            @(posedge clk); #1;
            guard++;
            if (guard > 400000) begin
                fail($sformatf("timed out waiting for LY = %0d", target));
                break;
            end
        end
    endtask

    // Reference for the mode, written with plain numbers
    function automatic logic [1:0] exp_mode(input int l, input int d);
        if      (l >= 144) return 2'd1;
        else if (d < 80)   return 2'd2;
        else if (d < 252)  return 2'd3;
        else               return 2'd0;
    endfunction

    // Count pulses
    int vblank_cycles = 0;
    int stat_at_ly [256];

    always @(posedge clk) begin
        if (vblank_irq) vblank_cycles++;
        if (stat_irq)   stat_at_ly[ly]++;
    end

    task automatic clear_counts();
        for (int i = 0; i < 256; i++) stat_at_ly[i] = 0;
    endtask

    logic [7:0] v;

    // ---------------------------------------------------------------
    // Tests
    // ---------------------------------------------------------------
    initial begin
        clear_counts();
        repeat (3) @(posedge clk);
        #1 rst = 1'b0;

        // ---- Test 1: reset values (dots not running yet) ----
        $display("TEST 1: register values after reset");
        expect_reg(4'h0, 8'h91, "LCDC");
        expect_reg(4'h1, 8'h86, "STAT (line 0, OAM scan, LY = LYC)");
        expect_reg(4'h2, 8'h00, "SCY");
        expect_reg(4'h3, 8'h00, "SCX");
        expect_reg(4'h4, 8'h00, "LY");
        expect_reg(4'h5, 8'h00, "LYC");
        expect_reg(4'h7, 8'hFC, "BGP");
        expect_reg(4'h8, 8'hFF, "OBP0");
        expect_reg(4'h9, 8'hFF, "OBP1");
        expect_reg(4'hA, 8'h00, "WY");
        expect_reg(4'hB, 8'h00, "WX");

        // ---- Test 2: three full frames, dot by dot ----
        $display("TEST 2: three frames of timing");
        run_dots = 1'b1;
        for (int n = 1; n <= 3 * 70224; n++) begin
            int e_dot, e_ly;
            repeat (DOT_DIV) @(posedge clk); #1;
            e_dot = n % 456;
            e_ly  = (n / 456) % 154;
            if (dot_x !== e_dot[8:0]) fail($sformatf("step %0d: dot %0d, expected %0d", n, dot_x, e_dot));
            if (ly    !== e_ly[7:0])  fail($sformatf("step %0d: LY %0d, expected %0d", n, ly, e_ly));
            if (mode  !== exp_mode(e_ly, e_dot))
                fail($sformatf("step %0d: line %0d dot %0d: mode %0d, expected %0d", n, e_ly, e_dot, mode, exp_mode(e_ly, e_dot)));
            if (vblank_irq !== (e_ly == 144 && e_dot == 0))
                fail($sformatf("step %0d: VBlank pulse wrong at line %0d dot %0d", n, e_ly, e_dot));
            if (stat_irq !== 1'b0)
                fail($sformatf("step %0d: STAT interrupt fired with nothing enabled", n));
            if (errors > 10) break;
        end
        if (vblank_cycles != 3) fail($sformatf("%0d VBlank clock-cycles in 3 frames, expected 3 (one clock each)", vblank_cycles));

        // ---- Test 3: LCD off and on ----
        $display("TEST 3: LCD off and on");
        begin
            int vb_before;
            vb_before = vblank_cycles;
            wr(4'h0, 8'h11);                               // LCD off
            repeat (2) @(posedge clk); #1;
            if (ly !== 8'd0 || dot_x !== 9'd0 || mode !== 2'd0) fail("LCD off: LY, dot, and mode should be 0");
            repeat (5000) begin
                @(posedge clk); #1;
                if (ly !== 8'd0) begin fail("LCD off: LY changed"); break; end
            end
            rd(4'h1, v);
            if (v[2:0] !== 3'b000) fail($sformatf("LCD off: STAT low bits %03b, expected 000", v[2:0]));
            if (vblank_cycles != vb_before) fail("LCD off: VBlank fired");
            wr(4'h0, 8'h91);                               // LCD on
            wait_ly(3);
            if (ly !== 8'd3) fail("LCD back on: LY did not count");
        end

        // ---- Test 4: STAT interrupts ----
        $display("TEST 4: STAT interrupts");

        // (a) LY = LYC
        clear_counts();
        wr(4'h5, 8'd10);                                   // LYC = 10
        wr(4'h1, 8'h40);                                   // enable the LYC interrupt
        wait_ly(10);
        repeat (200) @(posedge clk); #1;
        rd(4'h1, v);
        if (v[2] !== 1'b1)       fail("STAT bit 2 should be 1 on line 10 (LY = LYC)");
        if (v[6:3] !== 4'b1000)  fail($sformatf("STAT enable bits %04b, expected 1000", v[6:3]));
        wait_ly(11);
        repeat (200) @(posedge clk); #1;
        rd(4'h1, v);
        if (v[2] !== 1'b0)       fail("STAT bit 2 should be 0 on line 11");
        if (stat_at_ly[10] != 1) fail($sformatf("LYC interrupt: %0d pulses on line 10, expected 1", stat_at_ly[10]));
        if (stat_at_ly[11] != 0 || stat_at_ly[9] != 0) fail("LYC interrupt fired on the wrong line");

        // (b) HBlank
        clear_counts();
        wr(4'h1, 8'h08);
        wait_ly(45);
        for (int l = 20; l <= 44; l++)
            if (stat_at_ly[l] != 1) fail($sformatf("HBlank interrupt: %0d pulses on line %0d, expected 1", stat_at_ly[l], l));

        // (c) OAM scan
        clear_counts();
        wr(4'h1, 8'h20);
        wait_ly(60);
        for (int l = 47; l <= 59; l++)
            if (stat_at_ly[l] != 1) fail($sformatf("OAM interrupt: %0d pulses on line %0d, expected 1", stat_at_ly[l], l));

        // (d) VBlank (one pulse when line 144 starts, none during the rest of VBlank)
        clear_counts();
        wr(4'h1, 8'h10);
        wait_ly(150);
        if (stat_at_ly[144] != 1) fail($sformatf("VBlank STAT interrupt: %0d pulses on line 144, expected 1", stat_at_ly[144]));
        for (int l = 145; l <= 149; l++)
            if (stat_at_ly[l] != 0) fail($sformatf("VBlank STAT interrupt fired again on line %0d", l));
        for (int l = 61; l <= 143; l++)
            if (stat_at_ly[l] != 0) fail($sformatf("VBlank STAT interrupt fired early on line %0d", l));

        // ---- Test 5: register read and write ----
        $display("TEST 5: register read/write");
        wr(4'h2, 8'h12); expect_reg(4'h2, 8'h12, "SCY");
        wr(4'h3, 8'h34); expect_reg(4'h3, 8'h34, "SCX");
        wr(4'h5, 8'h56); expect_reg(4'h5, 8'h56, "LYC");
        wr(4'h6, 8'h55); expect_reg(4'h6, 8'h55, "DMA");
        wr(4'h7, 8'hE4); expect_reg(4'h7, 8'hE4, "BGP");
        wr(4'h8, 8'hD2); expect_reg(4'h8, 8'hD2, "OBP0");
        wr(4'h9, 8'hB1); expect_reg(4'h9, 8'hB1, "OBP1");
        wr(4'hA, 8'h77); expect_reg(4'hA, 8'h77, "WY");
        wr(4'hB, 8'h07); expect_reg(4'hB, 8'h07, "WX");

        wr(4'h4, 8'hFF);                                   // LY is read-only
        rd(4'h4, v);
        if (v === 8'hFF || v > 8'd153) fail("writing LY must be ignored");

        wr(4'h1, 8'hFF);                                   // only STAT bits 6:3 are writable
        rd(4'h1, v);
        if (v[7] !== 1'b1 || v[6:3] !== 4'hF) fail($sformatf("STAT after writing FF: %02h", v));
        wr(4'h1, 8'h00);
        rd(4'h1, v);
        if (v[7] !== 1'b1 || v[6:3] !== 4'h0) fail($sformatf("STAT after writing 00: %02h", v));

        expect_reg(4'hC, 8'hFF, "unused address FF4C");
        expect_reg(4'hF, 8'hFF, "unused address FF4F");

        // ---- Summary ----
        if (errors == 0) $display("PASS: all tests passed");
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end

    initial begin
        #100_000_000;
        $display("TIMEOUT");
        $finish;
    end

endmodule