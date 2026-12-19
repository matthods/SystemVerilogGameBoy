// tb_gb_top_ppu.sv
// Runs the CPU on roms/mem/test_ppu.mem, a program that waits for the PPU:
//
//   0100  LDH A,(44)    A = LY, read from the PPU through the I/O router
//   0102  CP 90         is it 144 (start of vertical blank)?
//   0104  JR NZ,-6      not yet: read LY again
//   0106  LDH A,(0F)    A = IF, the interrupt flags
//   0108  LDH (82),A    save IF at FF82
//   010A  LD A,99
//   010C  LDH (81),A    write 99 to FF81 to show we got there
//   010E  JR -2         loop forever
//
// It checks that the CPU got past the wait (so LY really counted up to 144),
// and that the VBlank request showed up in IF (bit 0, so IF reads E1: the
// top three bits of IF read as 1).
// The wait takes about 144 scanlines = 1.6 million clocks, a few seconds to simulate.
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

module tb_gb_top_ppu;

    // Which program to run: test_ppu.mem uses LDH A,(44); test_ppu_alt.mem uses LD A,(FF44).
    localparam string ROM_FILE = "D:/VivadoProjects/SystemVerilogGameBoy/roms/mem/test_ppu.mem";

    // Prints a progress trace. Set to 0 once everything passes.
    localparam bit DEBUG = 1'b1;

    logic        clk = 1'b0;
    always #5 clk = ~clk;

    logic        resetn = 1'b0;
    logic [3:0]  sw     = 4'b0000;
    logic [15:0] led;
    logic [3:0]  vga_r, vga_g, vga_b;
    logic        vga_hs, vga_vs;

    gb_top #(.ROM_INIT_FILE(ROM_FILE), .VRAM_INIT_FILE("")) dut (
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

    // ---------------------------------------------------------------
    // Optional trace: shows what the CPU sees when it reads LY, and what
    // ends up in register A. If A does not follow LY, loading A failed.
    // ---------------------------------------------------------------
    if (DEBUG) begin : debug_trace
        int   ticks    = 0;
        int   ly_reads = 0;
        int   hits     = 0;
        logic rd_ly_q  = 1'b0;

        always @(posedge clk) begin
            ticks++;
            rd_ly_q <= dut.cpu_rd && (dut.cpu_addr == 16'hFF44);

            if (rd_ly_q) begin
                if (ly_reads < 4 || (dut.cpu_rdata == 8'h90 && hits < 3)) begin
                    $display("  [trace] clk %0d: CPU read LY and got %0d (%02h)", ticks, dut.cpu_rdata, dut.cpu_rdata);
                    if (dut.cpu_rdata == 8'h90) hits++;
                end
                ly_reads++;
            end

            if (ticks % 200000 == 0)
                $display("  [trace] clk %0d: LY = %0d, A = %02h, PC = %04h", ticks, dut.ppu_ly, dut.u_cpu.a_out, led);
        end
    end

    task automatic fail(input string msg);
        errors++;
        $display("  FAIL @ %0t: %s", $time, msg);
    endtask

    int guard;

    initial begin
        repeat (10) @(posedge clk);
        #1 resetn = 1'b1;

        // Wait for the program to reach the end (FF81 = 99)
        guard = 0;
        while (dut.u_bus.hram_i.mem[1] !== 8'h99 && guard < 3000000) begin
            @(posedge clk);
            guard++;
        end
        if (guard >= 3000000) fail("CPU never got past the LY wait (FF81 is not 99)");
        $display("Reached VBlank after %0d clocks (%0d ns of simulated time)", guard, guard * 10);

        repeat (5000) @(posedge clk);       // let it settle into the loop
        $display("Program counter (LEDs) = %04h", led);

        if (dut.u_bus.hram_i.mem[2] !== 8'hE1)
            fail($sformatf("IF saved at FF82 is %02h, expected E1 (VBlank bit set)", dut.u_bus.hram_i.mem[2]));
        if (led < 16'h010E || led > 16'h0112)
            fail($sformatf("program counter %04h is outside the final loop (010E-0112)", led));

        if (errors == 0) $display("PASS: CPU waited for LY = 144 and saw the VBlank interrupt flag");
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end

    initial begin
        #100_000_000;
        $display("TIMEOUT");
        $finish;
    end

endmodule