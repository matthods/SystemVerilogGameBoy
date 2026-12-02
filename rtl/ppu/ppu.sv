// ppu.sv
// Picture Processing Unit, STAGE 1: timing, registers, and interrupts.
// (It does not draw anything yet. The background renderer comes next.)
//
// WHAT IT DOES
//   - Counts "dots" (the Game Boy's 4.19 MHz picture clock) to produce the
//     screen timing: 456 dots per scanline, 154 scanlines per frame
//     (144 visible lines + 10 lines of vertical blank), 70,224 dots total.
//   - Holds the video registers at FF40-FF4B (LCDC, STAT, SCY, SCX, LY,
//     LYC, DMA, BGP, OBP0, OBP1, WY, WX).
//   - Raises two interrupt requests: VBlank and LCD STAT.
//
// WHY IT MATTERS EARLY: games and test ROMs wait in a loop for LY (the
// current line number) to reach 144, the start of vertical blank. If LY
// never changes, the CPU waits forever.
//
// SCANLINE MODES (shown in the low two bits of STAT)
//   mode 2  OAM scan      dots   0 -  79   (look for sprites on this line)
//   mode 3  drawing       dots  80 - 251   (fixed 172 dots here; real hardware varies)
//   mode 0  HBlank        dots 252 - 455   (rest of the line)
//   mode 1  VBlank        lines 144 - 153
//
// All state advances only when dot_ce is 1 (a one-clock pulse at the dot rate).
//
// REGISTER ACCESS: reg_addr is the offset from FF40 (0 = LCDC ... B = WX).
// reg_rdata is REGISTERED: it holds the value for the address seen in the
// previous clock, matching the bus's one-cycle read rule.

module ppu (
    input  logic       clk,
    input  logic       rst,          // active high
    input  logic       dot_ce,       // one pulse per dot

    // ---- Register interface (FF40-FF4B) ----
    input  logic [3:0] reg_addr,     // 0 = FF40 ... B = FF4B
    input  logic       reg_we,
    input  logic [7:0] reg_wdata,
    output logic [7:0] reg_rdata,

    // ---- Interrupt requests (one-clock pulses) ----
    output logic       vblank_irq,
    output logic       stat_irq,

    // ---- Status and register values, for the renderer ----
    output logic [7:0] ly,           // current scanline, 0 - 153
    output logic [8:0] dot_x,        // dot within the line, 0 - 455
    output logic [1:0] mode,         // 0 HBlank, 1 VBlank, 2 OAM scan, 3 drawing
    output logic [7:0] lcdc,         // FF40
    output logic [7:0] scy,          // FF42
    output logic [7:0] scx,          // FF43
    output logic [7:0] bgp,          // FF47
    output logic [7:0] obp0,         // FF48
    output logic [7:0] obp1,         // FF49
    output logic [7:0] wy,           // FF4A
    output logic [7:0] wx            // FF4B
);

    // Timing constants
    localparam int DOTS_PER_LINE = 456;
    localparam int TOTAL_LINES   = 154;
    localparam int VISIBLE_LINES = 144;
    localparam int OAM_DOTS      = 80;
    localparam int DRAW_DOTS     = 172;

    localparam logic [8:0] LAST_DOT  = 9'(DOTS_PER_LINE - 1);   // 455
    localparam logic [7:0] LAST_LINE = 8'(TOTAL_LINES - 1);     // 153
    localparam logic [7:0] VBLANK_LY = 8'(VISIBLE_LINES);       // 144
    localparam logic [8:0] DRAW_START = 9'(OAM_DOTS);                // 80
    localparam logic [8:0] HBLANK_START = 9'(OAM_DOTS + DRAW_DOTS);  // 252

    // Other registers
    logic [7:0] lyc;          // FF45
    logic [7:0] dma;          // FF46 (OAM DMA engine not built yet; value just stored)
    logic [3:0] stat_sel;     // STAT bits 6:3 = {LYC int, mode 2 int, mode 1 int, mode 0 int}

    wire lcd_on = lcdc[7];

    // ---------------------------------------------------------------
    // Scanline counters
    // ---------------------------------------------------------------
    always_ff @(posedge clk) begin
        vblank_irq <= 1'b0;                      // pulses last one clock

        if (rst) begin
            ly    <= 8'd0;
            dot_x <= 9'd0;
        end else if (!lcd_on) begin              // LCD off: counters held at the start
            ly    <= 8'd0;
            dot_x <= 9'd0;
        end else if (dot_ce) begin
            if (dot_x == LAST_DOT) begin
                dot_x <= 9'd0;
                ly    <= (ly == LAST_LINE) ? 8'd0 : ly + 8'd1;
                if (ly == VBLANK_LY - 8'd1) vblank_irq <= 1'b1;   // line 144 begins
            end else begin
                dot_x <= dot_x + 9'd1;
            end
        end
    end

    // ---------------------------------------------------------------
    // Mode (from the counters)
    // ---------------------------------------------------------------
    always_comb begin
        if (!lcd_on)                    mode = 2'd0;
        else if (ly >= VBLANK_LY)       mode = 2'd1;
        else if (dot_x < DRAW_START)    mode = 2'd2;
        else if (dot_x < HBLANK_START)  mode = 2'd3;
        else                            mode = 2'd0;
    end

    // ---------------------------------------------------------------
    // STAT interrupt
    // The request fires on the RISING EDGE of the OR of all enabled
    // conditions, so while one condition is still true, another becoming
    // true does not fire again (this is how the real hardware behaves).
    // ---------------------------------------------------------------
    wire lyc_flag = lcd_on && (ly == lyc);

    wire stat_line = lcd_on && (
          (stat_sel[3] && lyc_flag)       ||   // LY == LYC
          (stat_sel[2] && mode == 2'd2)   ||   // entering OAM scan
          (stat_sel[1] && mode == 2'd1)   ||   // entering VBlank
          (stat_sel[0] && mode == 2'd0));      // entering HBlank

    logic stat_line_q;

    always_ff @(posedge clk) begin
        if (rst) begin
            stat_line_q <= 1'b0;
            stat_irq    <= 1'b0;
        end else begin
            stat_line_q <= stat_line;
            stat_irq    <= stat_line & ~stat_line_q;
        end
    end

    // ---------------------------------------------------------------
    // Register writes
    // ---------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (rst) begin
            // Values the Game Boy has after its boot ROM finishes
            lcdc     <= 8'h91;       // LCD on, background on, tile data at 8000
            stat_sel <= 4'b0000;
            scy      <= 8'h00;
            scx      <= 8'h00;
            lyc      <= 8'h00;
            dma      <= 8'hFF;
            bgp      <= 8'hFC;
            obp0     <= 8'hFF;
            obp1     <= 8'hFF;
            wy       <= 8'h00;
            wx       <= 8'h00;
        end else if (reg_we) begin
            case (reg_addr)
                4'h0: lcdc     <= reg_wdata;
                4'h1: stat_sel <= reg_wdata[6:3];     // low bits and bit 7 are not writable
                4'h2: scy      <= reg_wdata;
                4'h3: scx      <= reg_wdata;
                // 4'h4 is LY: read-only, writes are ignored
                4'h5: lyc      <= reg_wdata;
                4'h6: dma      <= reg_wdata;
                4'h7: bgp      <= reg_wdata;
                4'h8: obp0     <= reg_wdata;
                4'h9: obp1     <= reg_wdata;
                4'hA: wy       <= reg_wdata;
                4'hB: wx       <= reg_wdata;
                default: ;
            endcase
        end
    end

    // ---------------------------------------------------------------
    // Register reads (registered)
    // ---------------------------------------------------------------
    always_ff @(posedge clk) begin
        case (reg_addr)
            4'h0:    reg_rdata <= lcdc;
            4'h1:    reg_rdata <= {1'b1, stat_sel, lyc_flag, mode};
            4'h2:    reg_rdata <= scy;
            4'h3:    reg_rdata <= scx;
            4'h4:    reg_rdata <= ly;
            4'h5:    reg_rdata <= lyc;
            4'h6:    reg_rdata <= dma;
            4'h7:    reg_rdata <= bgp;
            4'h8:    reg_rdata <= obp0;
            4'h9:    reg_rdata <= obp1;
            4'hA:    reg_rdata <= wy;
            4'hB:    reg_rdata <= wx;
            default: reg_rdata <= 8'hFF;
        endcase
    end

endmodule