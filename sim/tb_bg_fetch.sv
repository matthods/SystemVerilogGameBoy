// tb_bg_fetch.sv
// Checks the background renderer (bg_fetch) against an independent software
// model. VRAM is filled with pseudo-random bytes (so tiles and maps are random),
// then for several register settings every line 0-143 is rendered, and every one
// of the 23,040 framebuffer pixels is compared with the model.
//
// Scenarios cover: scrolling (including wrap-around at 256), both tile maps,
// both tile data modes (unsigned from 8000, signed around 9000), different
// palettes, and the background switched off.
//
// WINDOW scenarios cover: full screen, partly off the left edge (WX < 7),
// one pixel wide (WX = 166), off (WX = 167), both window maps, the window
// switched off for some lines and on again (its own line counter must carry
// on, not jump to LY - WY), WY changed after the window has started, and the
// background off (the window is off too).
//
// This uses the real vram and framebuffer modules too, so it also checks that
// the renderer's read timing matches VRAM's one-clock read latency.
//
// AI Disclosure: GenAI was used to significantly improve the testing capabilities of this testbench.

module tb_bg_fetch;

    logic clk = 1'b0;
    always #5 clk = ~clk;

    logic       rst  = 1'b1;
    logic [1:0] mode = 2'd0;
    logic [7:0] ly = 8'd0, lcdc = 8'd0, scy = 8'd0, scx = 8'd0, bgp = 8'd0;
    logic [7:0] wy = 8'd0, wx = 8'd0;
    logic       bgid_we;
    logic [7:0] bgid_x;
    logic [1:0] bgid_val;

    logic [12:0] vram_addr;
    logic [7:0]  vram_rdata_a_unused;
    logic [7:0]  vram_rdata;
    logic        vram_we    = 1'b0;
    logic [12:0] vram_waddr = 13'd0;
    logic [7:0]  vram_wdata = 8'd0;

    logic        fb_we;
    logic [14:0] fb_waddr;
    logic [1:0]  fb_wdata;
    logic [14:0] fb_raddr = 15'd0;
    logic [1:0]  fb_rdata;
    logic        busy;

    vram vram_i (
        .clk     (clk),
        .we_a    (vram_we),
        .addr_a  (vram_waddr),
        .wdata_a (vram_wdata),
        .rdata_a (vram_rdata_a_unused),
        .addr_b  (vram_addr),
        .rdata_b (vram_rdata)
    );

    framebuffer fb_i (
        .clk   (clk),
        .we    (fb_we),
        .waddr (fb_waddr),
        .wdata (fb_wdata),
        .raddr (fb_raddr),
        .rdata (fb_rdata)
    );

    bg_fetch dut (
        .clk        (clk),
        .rst        (rst),
        .mode       (mode),
        .ly         (ly),
        .lcdc       (lcdc),
        .scy        (scy),
        .scx        (scx),
        .bgp        (bgp),
        .wy         (wy),
        .wx         (wx),
        .vram_addr  (vram_addr),
        .vram_rdata (vram_rdata),
        .fb_we      (fb_we),
        .fb_waddr   (fb_waddr),
        .fb_wdata   (fb_wdata),
        .bgid_we    (bgid_we),
        .bgid_x     (bgid_x),
        .bgid_val   (bgid_val),
        .busy       (busy)
    );

    // ---------------------------------------------------------------
    // Software model
    // ---------------------------------------------------------------
    logic [7:0] vram_model [0:8191];

    // win_row: which row of the window this line shows, or -1 for no window
    function automatic logic [1:0] ref_shade(
        input int x, input int line,
        input logic [7:0] lc, input logic [7:0] sx, input logic [7:0] sy, input logic [7:0] bg,
        input int win_row, input logic [7:0] wxv
    );
        int bx, by, map_off, idx, tile_off, row, lo, hi, bitn, color;
        if (!lc[0]) return 2'd0;
        if (win_row >= 0 && x + 7 >= int'(wxv)) begin
            bx      = x + 7 - int'(wxv);
            by      = win_row;
            map_off = (lc[6] ? 'h1C00 : 'h1800) + (by / 8) * 32 + (bx / 8);
        end else begin
            bx      = (x + int'(sx)) % 256;
            by      = (line + int'(sy)) % 256;
            map_off = (lc[3] ? 'h1C00 : 'h1800) + (by / 8) * 32 + (bx / 8);
        end
        idx     = vram_model[map_off];
        if (lc[4]) tile_off = idx * 16;
        else       tile_off = 'h1000 + ((idx >= 128) ? idx - 256 : idx) * 16;
        row     = by % 8;
        lo      = vram_model[tile_off + row * 2];
        hi      = vram_model[tile_off + row * 2 + 1];
        bitn    = 7 - (bx % 8);
        color   = ((hi >> bitn) & 1) * 2 + ((lo >> bitn) & 1);
        return 2'((bg >> (color * 2)) & 3);
    endfunction

    int errors = 0;

    task automatic fail(input string msg);
        errors++;
        if (errors <= 10) $display("  FAIL @ %0t: %s", $time, msg);
    endtask

    // Small deterministic random number generator
    function automatic logic [31:0] next_rand(input logic [31:0] s);
        logic [31:0] t;
        t = s;
        t = t ^ (t << 13);
        t = t ^ (t >> 17);
        t = t ^ (t << 5);
        return t;
    endfunction

    // ---------------------------------------------------------------
    // Scenarios: lcdc, scx, scy, bgp, wx, wy
    //   s_off: the window bit is cleared for lines 40-59
    //   s_wy2: WY becomes this from line 50 on
    // The first 5 have the window bit (LCDC bit 5) off: WX/WY must not matter.
    // ---------------------------------------------------------------
    localparam int NUM_SCN = 14;
    //                              0      1      2       3      4      5      6      7      8      9      10     11     12     13
    logic [7:0] s_lcdc [NUM_SCN] = '{8'h91, 8'h91, 8'h81, 8'h99, 8'h90, 8'hF1, 8'hB9, 8'hE1, 8'hF1, 8'hF1, 8'hF1, 8'hB1, 8'hF0, 8'hF1};
    logic [7:0] s_scx  [NUM_SCN] = '{8'd0,  8'd13, 8'd250, 8'd7,  8'd5,  8'd0,  8'd33, 8'd9,  8'd0,  8'd0,  8'd17, 8'd0,  8'd0,  8'd3};
    logic [7:0] s_scy  [NUM_SCN] = '{8'd0,  8'd77, 8'd200, 8'd3,  8'd9,  8'd0,  8'd21, 8'd250,8'd0,  8'd0,  8'd5,  8'd0,  8'd0,  8'd2};
    logic [7:0] s_bgp  [NUM_SCN] = '{8'hE4, 8'h1B, 8'hE4, 8'hD2, 8'hE4, 8'hE4, 8'h1B, 8'hE4, 8'hE4, 8'hE4, 8'hE4, 8'hD2, 8'hE4, 8'hE4};
    logic [7:0] s_wx   [NUM_SCN] = '{8'd7,  8'd7,  8'd30,  8'd7,  8'd7,  8'd7,  8'd87, 8'd3,  8'd166,8'd167,8'd50, 8'd20, 8'd7,  8'd60};
    logic [7:0] s_wy   [NUM_SCN] = '{8'd0,  8'd0,  8'd10,  8'd0,  8'd0,  8'd0,  8'd60, 8'd100,8'd143,8'd10, 8'd20, 8'd30, 8'd0,  8'd200};
    bit         s_off  [NUM_SCN] = '{0,     0,     0,      0,     0,     0,     0,     0,     0,     0,     1,     0,     0,     0};
    logic [7:0] s_wy2  [NUM_SCN] = '{8'd0,  8'd0,  8'd10,  8'd0,  8'd0,  8'd0,  8'd60, 8'd100,8'd143,8'd10, 8'd20, 8'd255,8'd0,  8'd200};

    // The model's window bookkeeping, per line (from the rules, not the RTL)
    int         line_win_row [144];
    logic [7:0] line_lcdc    [144];

    logic [31:0] rng;
    int          max_busy;
    int          busy_clks;

    initial begin
        rng = 32'h1234ABCD;
        repeat (3) @(posedge clk);
        #1 rst = 1'b0;

        // ---- Fill VRAM with random bytes through the CPU port ----
        $display("Filling VRAM with random data");
        for (int i = 0; i < 8192; i++) begin
            rng           = next_rand(rng);
            vram_model[i] = rng[15:8];
            vram_we       = 1'b1;
            vram_waddr    = i[12:0];
            vram_wdata    = rng[15:8];
            @(posedge clk); #1;
        end
        vram_we = 1'b0;

        max_busy = 0;

        for (int s = 0; s < NUM_SCN; s++) begin
            $display("SCENARIO %0d: LCDC=%02h SCX=%0d SCY=%0d BGP=%02h WX=%0d WY=%0d", s, s_lcdc[s], s_scx[s], s_scy[s], s_bgp[s], s_wx[s], s_wy[s]);
            lcdc = s_lcdc[s]; scx = s_scx[s]; scy = s_scy[s]; bgp = s_bgp[s]; wx = s_wx[s];

            // ---- Render every visible line, the way the PPU would trigger it ----
            begin
                bit wy_seen;
                int win_lines;
                wy_seen   = 0;
                win_lines = 0;
                for (int line = 0; line < 144; line++) begin
                    // This line's registers
                    lcdc = s_lcdc[s];
                    if (s_off[s] && line >= 40 && line < 60) lcdc[5] = 1'b0;
                    wy = (line >= 50) ? s_wy2[s] : s_wy[s];
                    line_lcdc[line] = lcdc;

                    // Model: the window starts on the line where LY == WY, then
                    // counts only the lines it is actually drawn on
                    if (line == int'(wy)) wy_seen = 1;
                    if (lcdc[0] && lcdc[5] && wy_seen && wx <= 8'd166) begin
                        line_win_row[line] = win_lines;
                        win_lines++;
                    end else begin
                        line_win_row[line] = -1;
                    end
                end
            end

            for (int line = 0; line < 144; line++) begin
                lcdc = line_lcdc[line];
                wy   = (line >= 50) ? s_wy2[s] : s_wy[s];
                ly   = line[7:0];
                mode = 2'd2;                       // OAM scan
                repeat (3) @(posedge clk); #1;
                mode = 2'd3;                       // drawing begins: the renderer starts
                @(posedge clk); #1;
                busy_clks = 0;
                while (busy && busy_clks < 5000) begin
                    @(posedge clk); #1;
                    busy_clks++;
                end
                if (busy_clks >= 5000) fail($sformatf("line %0d: renderer never finished", line));
                if (busy_clks > max_busy) max_busy = busy_clks;
                mode = 2'd0;                       // HBlank
                repeat (2) @(posedge clk); #1;
            end

            // ---- Compare the whole framebuffer with the model ----
            for (int line = 0; line < 144; line++) begin
                for (int x = 0; x < 160; x++) begin
                    logic [1:0] exp_px;
                    fb_raddr = 15'(line * 160 + x);
                    @(posedge clk); #1;
                    exp_px = ref_shade(x, line, line_lcdc[line], s_scx[s], s_scy[s], s_bgp[s],
                                       line_win_row[line], s_wx[s]);
                    if (fb_rdata !== exp_px)
                        fail($sformatf("scenario %0d, line %0d, x %0d: pixel %0d, expected %0d", s, line, x, fb_rdata, exp_px));
                    if (errors > 10) break;
                end
                if (errors > 10) break;
            end
        end

        $display("Longest line render: %0d clocks (budget about 4000)", max_busy);
        if (max_busy > 1500) fail("rendering a line takes too long");

        if (errors == 0) $display("PASS: background and window renderer matches the model");
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end

    initial begin
        #800_000_000;
        $display("TIMEOUT");
        $finish;
    end

endmodule