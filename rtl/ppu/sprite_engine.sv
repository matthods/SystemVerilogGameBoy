// sprite_engine.sv
// Draws the sprites (the Game Boy calls them "objects") onto a scanline, on
// top of the background that bg_fetch has just drawn.
//
// THE RULES IT FOLLOWS
//   - OAM holds 40 sprites. A sprite is on a line if the line passes through
//     its 8 (or 16, if LCDC bit 2 is set) rows. Only the FIRST 10 sprites
//     (in OAM order) on a line are drawn; the rest are skipped.
//   - A sprite pixel with color number 0 is transparent.
//   - Where sprites overlap, the one with the LOWER X position wins; if they
//     have the same X, the one earlier in OAM wins.
//   - If a sprite has the "behind background" attribute, the background shows
//     through wherever the background pixel's color number is not 0.
//   - Attributes: flip horizontally, flip vertically, palette OBP0 or OBP1.
//   - 8x16 sprites (LCDC bit 2) use tile numbers with the lowest bit ignored.
//   - Sprite tiles always come from 8000 (numbered 0-255).
//
// HOW IT WORKS (one line at a time, after the background is drawn)
//   1. SCAN: read the Y byte of all 40 sprites and note the first 10 that
//      cross this line, along with which row of the sprite is on the line.
//   2. For each noted sprite: read its X, tile, and attributes from OAM,
//      read that row of the tile from VRAM, then paint up to 8 pixels.
//   Painting a pixel writes straight into the framebuffer. For each screen
//   column it remembers the X of the sprite that painted it, so a sprite
//   with a higher X cannot paint over a sprite with a lower X.
//
// Shares the VRAM read port and the framebuffer write port with bg_fetch;
// ppu_render makes sure they never run at the same time.

module sprite_engine (
    input  logic        clk,
    input  logic        rst,

    input  logic        start,        // one-clock pulse: the background for this line is done
    input  logic [7:0]  ly,
    input  logic [7:0]  lcdc,
    input  logic [7:0]  bgp,
    input  logic [7:0]  obp0,
    input  logic [7:0]  obp1,

    // Background color numbers for this line (written by bg_fetch)
    input  logic        bgid_we,
    input  logic [7:0]  bgid_x,
    input  logic [1:0]  bgid_val,

    // OAM read port (one clock of latency)
    output logic [7:0]  oam_addr,
    input  logic [7:0]  oam_rdata,

    // VRAM read port (one clock of latency)
    output logic [12:0] vram_addr,
    input  logic [7:0]  vram_rdata,

    // Framebuffer write port
    output logic        fb_we,
    output logic [14:0] fb_waddr,
    output logic [1:0]  fb_wdata,

    output logic        busy
);

    typedef enum logic [3:0] {
        S_IDLE,
        S_SCAN_A,     // ask for sprite n's Y byte
        S_SCAN_B,     // Y arrives: does the sprite cross this line?
        S_F0,         // ask for X
        S_F1,         // X arrives; ask for tile number
        S_F2,         // tile arrives; ask for attributes
        S_F3,         // attributes arrive
        S_TLO,        // ask for the tile row's low byte
        S_THI,        // ask for the high byte; the low byte arrives
        S_TGOT,       // the high byte arrives
        S_PIX,        // paint the 8 pixels, one per clock
        S_NEXT
    } state_t;

    state_t state;

    // Values saved when the line starts
    logic [7:0] ly_l, lcdc_l, bgp_l, obp0_l, obp1_l;

    // Scan results: up to 10 sprites on this line
    logic [5:0] sel_idx [0:9];     // OAM index
    logic [3:0] sel_row [0:9];     // which row of the sprite is on this line
    logic [3:0] count;
    logic [5:0] scan_idx;
    logic [3:0] k;                 // which selected sprite we are drawing

    // The sprite being drawn
    logic [7:0] spr_x, tile, attr, lo, hi;
    logic [2:0] px;

    // Background color numbers for the line, and which sprite painted each column
    logic [1:0]   bg_id [0:159];
    logic [159:0] own_valid;
    logic [7:0]   own_x [0:159];

    always_ff @(posedge clk) begin
        if (bgid_we) bg_id[bgid_x] <= bgid_val;
    end

    // ---------------------------------------------------------------
    // Does the sprite whose Y byte is arriving cross this line?
    // ---------------------------------------------------------------
    wire signed [10:0] row_s = $signed({3'b000, ly_l}) + 11'sd16 - $signed({3'b000, oam_rdata});
    wire hit = (row_s >= 11'sd0) && (row_s < (lcdc_l[2] ? 11'sd16 : 11'sd8));
    wire [3:0] count_next = (hit && count < 4'd10) ? count + 4'd1 : count;

    // ---------------------------------------------------------------
    // Which row of which tile? (vertical flip and 8x16 handled here)
    // ---------------------------------------------------------------
    wire [3:0]  row_cur  = sel_row[k];
    wire [3:0]  row_eff  = attr[6] ? ((lcdc_l[2] ? 4'd15 : 4'd7) - row_cur) : row_cur;
    wire [7:0]  tile_num = lcdc_l[2] ? {tile[7:1], row_eff[3]} : tile;
    wire [12:0] lo_addr  = {1'b0, tile_num, row_eff[2:0], 1'b0};

    // ---------------------------------------------------------------
    // Memory addresses
    // ---------------------------------------------------------------
    always_comb begin
        case (state)
            S_SCAN_A: oam_addr = {scan_idx, 2'b00};
            S_F0:     oam_addr = {sel_idx[k], 2'b01};
            S_F1:     oam_addr = {sel_idx[k], 2'b10};
            S_F2:     oam_addr = {sel_idx[k], 2'b11};
            default:  oam_addr = 8'h00;
        endcase

        case (state)
            S_THI:   vram_addr = lo_addr + 13'd1;
            default: vram_addr = lo_addr;
        endcase
    end

    // ---------------------------------------------------------------
    // Painting one pixel
    // ---------------------------------------------------------------
    wire signed [9:0] sx = $signed({2'b00, spr_x}) - 10'sd8 + $signed({7'b0000000, px});
    wire        on_screen = (sx >= 10'sd0) && (sx < 10'sd160);
    wire [7:0]  xi        = sx[7:0];

    wire [2:0]  bit_n     = attr[5] ? px : (3'd7 - px);
    wire [1:0]  spr_id    = {hi[bit_n], lo[bit_n]};

    wire        free      = !own_valid[xi] || (spr_x < own_x[xi]);
    wire        paint     = (state == S_PIX) && on_screen && (spr_id != 2'd0) && free;

    wire [7:0]  pal       = attr[4] ? obp1_l : obp0_l;
    wire [1:0]  spr_shade = pal[{spr_id, 1'b0} +: 2];

    wire [1:0]  bgid      = bg_id[xi];
    wire [1:0]  bg_shade  = bgp_l[{bgid, 1'b0} +: 2];
    wire        behind    = attr[7] && (bgid != 2'd0);

    assign fb_we    = paint;
    assign fb_waddr = {ly_l, 7'b0} + {2'b0, ly_l, 5'b0} + {7'b0, xi};
    assign fb_wdata = behind ? bg_shade : spr_shade;
    assign busy     = (state != S_IDLE);

    // ---------------------------------------------------------------
    // Control
    // ---------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (rst) begin
            state     <= S_IDLE;
            own_valid <= '0;
        end else begin
            case (state)
                S_IDLE: if (start && lcdc[1]) begin       // LCDC bit 1: sprites enabled
                    ly_l      <= ly;
                    lcdc_l    <= lcdc;
                    bgp_l     <= bgp;
                    obp0_l    <= obp0;
                    obp1_l    <= obp1;
                    own_valid <= '0;
                    scan_idx  <= 6'd0;
                    count     <= 4'd0;
                    state     <= S_SCAN_A;
                end

                S_SCAN_A: state <= S_SCAN_B;

                S_SCAN_B: begin
                    if (hit && count < 4'd10) begin
                        sel_idx[count] <= scan_idx;
                        sel_row[count] <= row_s[3:0];
                        count          <= count + 4'd1;
                    end
                    if (scan_idx == 6'd39) begin
                        k     <= 4'd0;
                        state <= (count_next == 4'd0) ? S_IDLE : S_F0;
                    end else begin
                        scan_idx <= scan_idx + 6'd1;
                        state    <= S_SCAN_A;
                    end
                end

                S_F0: state <= S_F1;

                S_F1: begin
                    spr_x <= oam_rdata;
                    state <= S_F2;
                end

                S_F2: begin
                    tile  <= oam_rdata;
                    state <= S_F3;
                end

                S_F3: begin
                    attr  <= oam_rdata;
                    state <= S_TLO;
                end

                S_TLO: state <= S_THI;

                S_THI: begin
                    lo    <= vram_rdata;
                    state <= S_TGOT;
                end

                S_TGOT: begin
                    hi    <= vram_rdata;
                    px    <= 3'd0;
                    state <= S_PIX;
                end

                S_PIX: begin
                    if (paint) begin
                        own_valid[xi] <= 1'b1;
                        own_x[xi]     <= spr_x;
                    end
                    if (px == 3'd7) state <= S_NEXT;
                    else            px    <= px + 3'd1;
                end

                S_NEXT: begin
                    if (k + 4'd1 == count) begin
                        state <= S_IDLE;
                    end else begin
                        k     <= k + 4'd1;
                        state <= S_F0;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule