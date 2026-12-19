// tb_gb_top_sprites.sv
// Whole-system sprite test: OAM DMA -> OAM -> sprite engine -> framebuffer.
//
// The testbench puts tiles in VRAM and a sprite list in work RAM (C100). A
// small program then does what a game does:
//   1. Copy the DMA routine to HRAM and call it (C100-C19F -> OAM)
//   2. BGP = OBP0 = E4 (color n -> shade n), OBP1 = 1B (color n -> shade 3-n)
//   3. LCDC = 93: LCD on, background on, SPRITES ON, tiles at 8000
// After two whole frames, it checks pixels in the framebuffer.
//
// TILES
//   tile 0: all color 0 (the background everywhere)
//   tile 1: rows 0-3: colors 3 3 1 1 2 2 0 0 (left to right; 0 = see-through)
//           rows 4-7: all color 1
//   tile 2: all color 1 (one background tile, for the "behind" test)
//   tile 3: all color 3
//
// SPRITES (screen position = OAM X - 8, OAM Y - 16)
//   0  plain             line 10,  x 20
//   1  flipped X         line 10,  x 40
//   2  flipped Y         line 30,  x 20  (row 0 shows tile row 7)
//   3  palette OBP1      line 50,  x 20
//   4  behind background line 72,  x 76  (background tile 2 at x 80-87)
//   5  tile 1            line 100, x 20  \ overlap: the LOWER X (sprite 6)
//   6  tile 3            line 100, x 18  /  wins, though later in OAM
//   7-17 tile 3          line 120, x 0, 10, ... 100: only the first 10 drawn
//
// Run from sim/ (scripts/clean_sim.bat removes the output):
//   xvlog -sv <rtl files, as in scripts/run_blargg.bat> tb_gb_top_sprites.sv
//   xelab tb_gb_top_sprites -s tb_gb_top_sprites_sim
//   xsim tb_gb_top_sprites_sim -runall
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

`timescale 1ns/1ps

module tb_gb_top_sprites;

    logic        clk    = 1'b0;
    logic        resetn = 1'b0;
    logic [15:0] led;
    logic [3:0]  vga_r, vga_g, vga_b;
    logic        vga_hs, vga_vs;

    always #5 clk = ~clk;

    // CE_DIV = 16: 3 times faster than the board, and still enough clocks per
    // line for the renderer to finish the background and the sprites
    gb_top #(
        .ROM_INIT_FILE  ("no_rom_file.mem"),
        .VRAM_INIT_FILE (""),
        .CE_DIV         (16)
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
    localparam logic [15:0] DONE_PC = 16'h0121;

    logic [7:0] program_code [$] = '{
        8'h31, 8'hFE, 8'hFF,        // 0100 ld sp,$FFFE
        8'h21, 8'h50, 8'h01,        // 0103 ld hl,$0150      (the DMA routine)
        8'h0E, 8'h80,               // 0106 ld c,$80
        8'h06, 8'h0A,               // 0108 ld b,10
        8'h2A,                      // 010A ld a,(hl+)
        8'hE2,                      // 010B ld ($FF00+c),a
        8'h0C,                      // 010C inc c
        8'h05,                      // 010D dec b
        8'h20, 8'hFA,               // 010E jr nz,$010A
        8'hCD, 8'h80, 8'hFF,        // 0110 call $FF80       C100-C19F -> OAM
        8'h3E, 8'hE4,               // 0113 ld a,$E4
        8'hE0, 8'h47,               // 0115 ldh ($47),a      BGP
        8'hE0, 8'h48,               // 0117 ldh ($48),a      OBP0
        8'h3E, 8'h1B,               // 0119 ld a,$1B
        8'hE0, 8'h49,               // 011B ldh ($49),a      OBP1
        8'h3E, 8'h93,               // 011D ld a,$93
        8'hE0, 8'h40,               // 011F ldh ($40),a      LCDC: sprites on
        8'h18, 8'hFE                // 0121 jr $0121
    };

    logic [7:0] dma_routine [$] = '{
        8'h3E, 8'hC1,               // FF80 ld a,$C1
        8'hE0, 8'h46,               // FF82 ldh ($46),a
        8'h3E, 8'h28,               // FF84 ld a,40
        8'h3D,                      // FF86 dec a
        8'h20, 8'hFD,               // FF87 jr nz,$FF86
        8'hC9                       // FF89 ret
    };

    // ---------------- Memory contents ----------------
    task automatic put_tile_row(input int tile, input int row, input logic [7:0] lo, input logic [7:0] hi);
        dut.u_bus.vram_i.mem[tile * 16 + row * 2]     = lo;
        dut.u_bus.vram_i.mem[tile * 16 + row * 2 + 1] = hi;
    endtask

    int n_sprites = 0;

    // Add a sprite to the list in work RAM (C100 + 4n): screen x, y
    task automatic add_sprite(input int x, input int y, input logic [7:0] tile, input logic [7:0] attr);
        dut.u_bus.wram_i.mem[13'h0100 + n_sprites * 4 + 0] = 8'(y + 16);
        dut.u_bus.wram_i.mem[13'h0100 + n_sprites * 4 + 1] = 8'(x + 8);
        dut.u_bus.wram_i.mem[13'h0100 + n_sprites * 4 + 2] = tile;
        dut.u_bus.wram_i.mem[13'h0100 + n_sprites * 4 + 3] = attr;
        n_sprites++;
    endtask

    initial begin
        #1;
        for (int i = 0; i < 32768; i++) dut.u_bus.rom.mem[i] = 8'h00;
        foreach (program_code[i]) dut.u_bus.rom.mem[16'h0100 + i] = program_code[i];
        foreach (dma_routine[i])  dut.u_bus.rom.mem[16'h0150 + i] = dma_routine[i];

        // VRAM: tiles, and a map of tile 0 with one tile 2
        for (int i = 0; i < 8192; i++) dut.u_bus.vram_i.mem[i] = 8'h00;
        for (int r = 0; r < 8; r++) begin
            if (r < 4) put_tile_row(1, r, 8'hF0, 8'hCC);   // 3 3 1 1 2 2 0 0
            else       put_tile_row(1, r, 8'hFF, 8'h00);   // all 1
            put_tile_row(2, r, 8'hFF, 8'h00);              // all 1
            put_tile_row(3, r, 8'hFF, 8'hFF);              // all 3
        end
        dut.u_bus.vram_i.mem[13'h1800 + 9 * 32 + 10] = 8'd2;   // map row 9, column 10: x 80-87, y 72-79

        // Sprite list (OAM bytes not set stay 0: Y = 0 is off screen)
        for (int i = 0; i < 160; i++) dut.u_bus.wram_i.mem[13'h0100 + i] = 8'h00;
        add_sprite(20, 10,  8'd1, 8'h00);     // 0 plain
        add_sprite(40, 10,  8'd1, 8'h20);     // 1 flip X
        add_sprite(20, 30,  8'd1, 8'h40);     // 2 flip Y
        add_sprite(20, 50,  8'd1, 8'h10);     // 3 OBP1
        add_sprite(76, 72,  8'd1, 8'h80);     // 4 behind background
        add_sprite(20, 100, 8'd1, 8'h00);     // 5 overlap, higher X
        add_sprite(18, 100, 8'd3, 8'h00);     // 6 overlap, lower X: wins
        for (int i = 0; i < 11; i++)
            add_sprite(i * 10, 120, 8'd3, 8'h00);   // 7-17: 11 on one line
    end

    // ---------------- Checks ----------------
    int tests = 0, errors = 0;
    bit reached_end = 0;

    always @(posedge clk) if (led == DONE_PC) reached_end = 1;

    function automatic logic [1:0] pixel(input int x, input int y);
        return dut.u_render.u_fb.mem[y * 160 + x];
    endfunction

    // Check 8 pixels starting at (x, y). Shades are given as a hex string,
    // left to right, e.g. "33112200"
    task automatic expect_row(input string what, input int x, input int y, input string shades);
        string got = "";
        for (int i = 0; i < shades.len(); i++)
            got = {got, $sformatf("%0d", pixel(x + i, y))};
        tests++;
        if (got != shades) begin
            errors++;
            $display("FAIL %-34s line %0d x %0d: got %s expected %s", what, y, x, got, shades);
        end
    endtask

    task automatic wait_frame_start();
        wait (dut.ppu_ly == 8'd1);
        wait (dut.ppu_ly == 8'd0);
    endtask

    initial begin
        repeat (10) @(posedge clk);
        resetn = 1'b1;

        fork
            wait (reached_end);
            repeat (5_000_000) @(posedge clk);
        join_any
        disable fork;
        if (!reached_end) $display("FAIL program never reached its final loop (PC = %04h)", led);

        // Two whole frames with sprites on, then look at the picture in VBlank
        wait_frame_start();
        wait_frame_start();
        wait (dut.ppu_ly == 8'd144);

        //                                          x    y    shades, left to right
        expect_row("plain sprite",                 20,  10,  "33112200");
        expect_row("flipped X",                    40,  10,  "00221133");
        expect_row("flipped Y: top row",           20,  30,  "11111111");
        expect_row("flipped Y: bottom row",        20,  37,  "33112200");
        expect_row("palette OBP1",                 20,  50,  "00221100");
        expect_row("behind background",            76,  72,  "33111111");
        expect_row("overlap: lower X wins",        18, 100,  "3333333300");
        expect_row("10 per line: sprites 1-10",     0, 120,  "33333333003333333300");
        expect_row("10 per line: sprite 10",       90, 120,  "3333333300");
        expect_row("10 per line: 11th not drawn", 100, 120,  "00000000");
        expect_row("plain sprite, last row",       20,  17,  "11111111");
        expect_row("nothing below the sprite",     20,  18,  "00000000");
        expect_row("nothing left of the sprite",   12,  10,  "00000000");
        expect_row("background tile 2 elsewhere",  84,  74,  "1111");

        $display("tb_gb_top_sprites: %0d tests, %0d errors", tests, errors);
        $finish;
    end

endmodule
