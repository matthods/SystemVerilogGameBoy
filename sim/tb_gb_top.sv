// tb_gb_top.sv
// Runs the real CPU on a tiny program (roms/mem/test_program.mem) and checks
// the result. The program is:
//
//   0100  LD A,42        A = 0x42
//   0102  LD (C000),A    write 0x42 to work RAM
//   0105  LD A,00        clear A
//   0107  LD A,(C000)    read it back: A = 0x42 again
//   010A  LDH (80),A     write A to FF80 (high RAM)
//   010C  JR -2          loop forever
//
// (A JP 0100 at address 0000 makes it work whether the CPU resets to 0000 or 0100.)
// If the CPU, bus, and clock enable all work together, work RAM and high RAM
// both end up holding 0x42 and the program counter sits in the JR loop.
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

module tb_gb_top;

    logic        clk = 1'b0;
    always #5 clk = ~clk;

    logic        resetn = 1'b0;
    logic [3:0]  sw     = 4'b0000;
    logic [15:0] led;
    logic [3:0]  vga_r, vga_g, vga_b;
    logic        vga_hs, vga_vs;

    gb_top #(.ROM_INIT_FILE("D:/VivadoProjects/SystemVerilogGameBoy/roms/mem/test_program.mem"), .VRAM_INIT_FILE("")) dut (
        .CLK100MHZ  (clk),
        .CPU_RESETN (resetn),
        .SW         ({12'h000, sw}),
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

    int errors = 0;

    task automatic fail(input string msg);
        errors++;
        $display("  FAIL @ %0t: %s", $time, msg);
    endtask

    initial begin
        repeat (10) @(posedge clk);
        #1 resetn = 1'b1;                       // release reset

        // The program needs about 2,000 clocks; allow plenty
        repeat (30000) @(posedge clk);

        $display("Program counter (LEDs) = %04h", led);

        if (dut.u_bus.wram_i.mem[0] !== 8'h42)
            fail($sformatf("work RAM C000 holds %02h, expected 42", dut.u_bus.wram_i.mem[0]));
        if (dut.u_bus.hram_i.mem[0] !== 8'h42)
            fail($sformatf("high RAM FF80 holds %02h, expected 42", dut.u_bus.hram_i.mem[0]));

        // The CPU should now be stuck in the JR loop at 010C
        for (int i = 0; i < 2000; i++) begin
            @(posedge clk);
            if (led < 16'h010C || led > 16'h010E) begin
                fail($sformatf("program counter %04h is outside the JR loop (010C-010E)", led));
                break;
            end
        end

        if (errors == 0) $display("PASS: CPU ran the test program through the bus");
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end

    initial begin
        #20_000_000;
        $display("TIMEOUT");
        $finish;
    end

endmodule