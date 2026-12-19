// tb_gb_top_dma.sv
// Whole-system test of OAM DMA: runs a small program on gb_top that does what
// a game does every frame, then checks OAM and the bus.
//
// THE PROGRAM (hand assembled, loaded into the ROM at 0x0100):
//   1. Fill C100-C19F with (low address byte) XOR 5A: the "shadow" sprite list
//   2. Write 77 to FE00 by hand (the DMA must overwrite it)
//   3. Copy the usual 10-byte DMA routine into HRAM at FF80 and call it:
//        ld a,$C1 / ldh ($46),a / ld a,40 / .wait: dec a / jr nz,.wait / ret
//   4. Read OAM back with the CPU into C200-C29F
//   5. Write 33 to FE9F by hand, then loop forever at 0x0137
//
// CHECKS: OAM holds the copy (and the hand-written 33), the CPU read the same
// bytes back, the DMA made exactly 160 reads, never on a clock the CPU used
// the bus, and took about 160 machine cycles.
//
// Run from sim/ (scripts/clean_sim.bat removes the output):
//   xvlog -sv <rtl files, as in scripts/run_blargg.bat> tb_gb_top_dma.sv
//   xelab tb_gb_top_dma -s tb_gb_top_dma_sim
//   xsim tb_gb_top_dma_sim -runall
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_gb_top_dma;

    logic        clk    = 1'b0;
    logic        resetn = 1'b0;
    logic [15:0] led;
    logic [3:0]  vga_r, vga_g, vga_b;
    logic        vga_hs, vga_vs;

    always #5 clk = ~clk;

    // The ROM is loaded by this testbench, so no ROM file is needed
    gb_top #(
        .ROM_INIT_FILE  ("no_rom_file.mem"),
        .VRAM_INIT_FILE (""),
        .CE_DIV         (4)
    ) dut (
        .CLK100MHZ  (clk),
        .CPU_RESETN (resetn),
        .SW         (16'h0000),
        .BTNU       (1'b0),
        .BTND       (1'b0),
        .BTNL       (1'b0),
        .BTNR       (1'b0),
        .BTNC       (1'b0),
        .PS2_CLK    (1'b1),
        .PS2_DATA   (1'b1),
        .UART_TXD_IN (1'b1),      // serial cable idle (no game being loaded)
        .LED        (led),
        .VGA_R      (vga_r),
        .VGA_G      (vga_g),
        .VGA_B      (vga_b),
        .VGA_HS     (vga_hs),
        .VGA_VS     (vga_vs)
    );

    // ---------------- The program ----------------
    localparam logic [15:0] DONE_PC = 16'h0137;

    logic [7:0] program_code [$] = '{
        8'h31, 8'hFE, 8'hFF,        // 0100 ld sp,$FFFE
        8'h21, 8'h00, 8'hC1,        // 0103 ld hl,$C100
        8'h06, 8'hA0,               // 0106 ld b,160
        8'h7D,                      // 0108 ld a,l
        8'hEE, 8'h5A,               // 0109 xor $5A
        8'h22,                      // 010B ld (hl+),a
        8'h05,                      // 010C dec b
        8'h20, 8'hF9,               // 010D jr nz,$0108
        8'h3E, 8'h77,               // 010F ld a,$77
        8'hEA, 8'h00, 8'hFE,        // 0111 ld ($FE00),a
        8'h21, 8'h50, 8'h01,        // 0114 ld hl,$0150      (the DMA routine)
        8'h0E, 8'h80,               // 0117 ld c,$80
        8'h06, 8'h0A,               // 0119 ld b,10
        8'h2A,                      // 011B ld a,(hl+)
        8'hE2,                      // 011C ld ($FF00+c),a
        8'h0C,                      // 011D inc c
        8'h05,                      // 011E dec b
        8'h20, 8'hFA,               // 011F jr nz,$011B
        8'hCD, 8'h80, 8'hFF,        // 0121 call $FF80
        8'h21, 8'h00, 8'hFE,        // 0124 ld hl,$FE00
        8'h11, 8'h00, 8'hC2,        // 0127 ld de,$C200
        8'h06, 8'hA0,               // 012A ld b,160
        8'h2A,                      // 012C ld a,(hl+)
        8'h12,                      // 012D ld (de),a
        8'h13,                      // 012E inc de
        8'h05,                      // 012F dec b
        8'h20, 8'hFA,               // 0130 jr nz,$012C
        8'h3E, 8'h33,               // 0132 ld a,$33
        8'hEA, 8'h9F, 8'hFE,        // 0134 ld ($FE9F),a
        8'h18, 8'hFE                // 0137 jr $0137
    };

    logic [7:0] dma_routine [$] = '{    // copied to FF80 by the program
        8'h3E, 8'hC1,               // FF80 ld a,$C1
        8'hE0, 8'h46,               // FF82 ldh ($46),a     start the DMA
        8'h3E, 8'h28,               // FF84 ld a,40
        8'h3D,                      // FF86 dec a
        8'h20, 8'hFD,               // FF87 jr nz,$FF86     wait 160 machine cycles
        8'hC9                       // FF89 ret
    };

    initial begin
        #1;
        for (int i = 0; i < 32768; i++) dut.u_bus.rom.mem[i] = 8'h00;
        foreach (program_code[i]) dut.u_bus.rom.mem[16'h0100 + i] = program_code[i];
        foreach (dma_routine[i])  dut.u_bus.rom.mem[16'h0150 + i] = dma_routine[i];
    end

    // ---------------- Watch the DMA ----------------
    int dma_reads   = 0;
    int collisions  = 0;        // DMA read on a clock the CPU used the bus
    int dma_ticks   = 0;        // machine cycles while the DMA was active
    bit reached_end = 0;        // the PC got to the final loop

    always @(posedge clk) begin
        if (dut.dma_bus_rd) dma_reads++;
        if (dut.dma_bus_rd && (dut.cpu_rd || dut.cpu_wr)) collisions++;
        if (dut.dma_active && dut.mcycle_tick) dma_ticks++;
        if (led == DONE_PC) reached_end = 1;
    end

    // ---------------- Checks ----------------
    int tests = 0, errors = 0;

    task automatic check(input string what, input int got, input int exp);
        tests++;
        if (got !== exp) begin
            errors++;
            $display("FAIL %-40s got=%0d (%02h) exp=%0d (%02h)", what, got, got, exp, exp);
        end
    endtask

    function automatic logic [7:0] pattern(input int i);
        return 8'(i) ^ 8'h5A;
    endfunction

    initial begin
        int bad_oam, bad_copy;

        repeat (10) @(posedge clk);
        resetn = 1'b1;

        fork
            wait (reached_end);
            repeat (2_000_000) @(posedge clk);
        join_any
        disable fork;
        repeat (20) @(posedge clk);

        check("program reached the final loop", reached_end, 1);

        bad_oam = 0;
        for (int i = 0; i < 159; i++)
            if (dut.u_bus.oam_i.mem[i] !== pattern(i)) bad_oam++;
        check("OAM bytes 0-158 hold the copy", bad_oam, 0);
        check("OAM byte 0: DMA overwrote the 77", dut.u_bus.oam_i.mem[0], pattern(0));
        check("OAM byte 159: written by hand after", dut.u_bus.oam_i.mem[159], 8'h33);

        bad_copy = 0;
        for (int i = 0; i < 160; i++)
            if (dut.u_bus.wram_i.mem[13'h0200 + i] !== pattern(i)) bad_copy++;
        check("CPU read OAM back correctly (C200)", bad_copy, 0);

        check("DMA bus reads", dma_reads, 160);
        check("DMA reads on CPU bus clocks", collisions, 0);
        tests++;
        if (dma_ticks < 159 || dma_ticks > 163) begin
            errors++;
            $display("FAIL DMA took %0d machine cycles (expect about 160)", dma_ticks);
        end
        check("DMA finished", dut.dma_active, 0);

        $display("tb_gb_top_dma: %0d tests, %0d errors", tests, errors);
        $finish;
    end

endmodule
