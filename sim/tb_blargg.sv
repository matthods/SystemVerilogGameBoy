// tb_blargg.sv
// Runs one of Blargg's cpu_instrs test ROMs on the whole Game Boy (gb_top) and
// prints what the ROM sends out of the serial port. The test ends when the
// ROM prints "Passed" or "Failed", or after MAX_CYCLES CPU steps.
//
// Use scripts/run_blargg.bat, which converts the ROM and runs this:
//   scripts\run_blargg.bat 01          (one test)
//   scripts\run_blargg.bat all         (all 11)
//
// Or by hand from sim/ (ROM_FILE is a .mem file made by rom2mem.py -w 1):
//   xvlog -sv <rtl files> tb_blargg.sv
//   xelab tb_blargg -s tb_blargg_sim -generic_top "ROM_FILE=\"blargg_01.mem\""
//   xsim tb_blargg_sim -runall
// (from PowerShell, put --% right after xelab so the quotes survive)
//
// SPEED: gb_top runs with CE_DIV = 4 (12 times faster than the board) and short
// serial transfers. The timer and PPU keep the same speed relative to the CPU.
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_blargg #(
    parameter string ROM_FILE   = "blargg_01.mem",
    parameter int    MAX_CYCLES = 100_000_000      // CPU steps (cpu_ce pulses) before giving up
);

    localparam int CE_DIV = 4;

    logic        clk    = 1'b0;
    logic        resetn = 1'b0;
    logic [15:0] led;
    logic [3:0]  vga_r, vga_g, vga_b;
    logic        vga_hs, vga_vs;

    always #5 clk = ~clk;

    gb_top #(
        .ROM_INIT_FILE (ROM_FILE),
        .CE_DIV        (CE_DIV),
        .SERIAL_TICKS  (16)
    ) dut (
        .CLK100MHZ  (clk),
        .CPU_RESETN (resetn),
        .SW         (16'h0000),
        .BTNU       (1'b0), // not pressed
        .BTND       (1'b0),
        .BTNL       (1'b0),
        .BTNR       (1'b0),
        .BTNC       (1'b0),
        .PS2_CLK    (1'b1), // keyboard idle
        .PS2_DATA   (1'b1),
        .UART_TXD_IN (1'b1),      // serial cable idle (no game being loaded)
        .LED        (led),
        .VGA_R      (vga_r),
        .VGA_G      (vga_g),
        .VGA_B      (vga_b),
        .VGA_HS     (vga_hs),
        .VGA_VS     (vga_vs)
    );

    // ---------------- Serial output ----------------
    string     text = "";       // everything printed so far
    logic      done = 1'b0;     // "Passed" or "Failed" has appeared
    logic      passed;

    function automatic logic ends_with(input string s, input string tail);
        if (s.len() < tail.len()) return 1'b0;
        return s.substr(s.len() - tail.len(), s.len() - 1) == tail;
    endfunction

    always @(posedge clk) begin
        if (dut.serial_tx_valid) begin
            $write("%c", dut.serial_tx_data);
            $fflush();
            text = {text, string'(dut.serial_tx_data)};
            if (!done && ends_with(text, "Passed")) begin done = 1'b1; passed = 1'b1; end
            if (!done && ends_with(text, "Failed")) begin done = 1'b1; passed = 1'b0; end
        end
    end

    // ---------------- Run ----------------
    longint cycles = 0;

    always @(posedge clk) if (dut.cpu_ce && resetn) cycles++;

    initial begin
        $display("tb_blargg: running %s", ROM_FILE);
        $display("----------------------------------------");
        repeat (10) @(posedge clk);
        resetn = 1'b1;

        wait (done || cycles >= MAX_CYCLES);

        // A failing test may print more after "Failed" (a test number); catch it
        if (done && !passed) repeat (2_000_000) @(posedge clk);

        $display("");
        $display("----------------------------------------");
        if (done && passed)  $display("tb_blargg: PASSED (%0d CPU steps)", cycles);
        else if (done)       $display("tb_blargg: FAILED (%0d CPU steps)", cycles);
        else                 $display("tb_blargg: TIMEOUT after %0d CPU steps, PC = %04h", cycles, led);
        $finish;
    end

endmodule
