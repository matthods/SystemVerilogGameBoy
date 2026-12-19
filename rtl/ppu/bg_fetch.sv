// bg_fetch.sv
// Written by: Matthew Hodorowski and Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/single.html#vram-tile-data
//  - https://gbdev.io/pandocs/single.html#vram-tile-maps
//  - https://gbdev.io/pandocs/single.html#viewport-position-scrolling
//  - https://gbdev.io/pandocs/single.html#window-behavior
// Description: Background and window renderer. For each visible scanline it works out the 160 pixels of the background layer (with the window on top of it) and writes them into the framebuffer.
//
// AI Description:
// HOW THE GAME BOY STORES THE BACKGROUND
//   - The picture is built from 8x8-pixel TILES. A tile is 16 bytes: two bytes
//     per row. The first byte holds the low bit of each pixel's color number,
//     the second byte holds the high bit. A pixel's color number is 0 to 3.
//   - A TILE MAP is a 32x32 grid of tile numbers, one byte each. The screen
//     shows a 20x18 window of it, which SCX and SCY (scroll registers) move around.
//   - The BGP register turns a color number (0-3) into a shade (0-3).
//   - LCDC bits used here:
//        bit 0  background on/off
//        bit 3  tile map at 9C00 (1) or 9800 (0)
//        bit 4  tile data at 8000, numbered 0-255 (1),
//               or at 8800-97FF, numbered -128..127 around 9000 (0)
//        bit 5  window on/off
//        bit 6  window tile map at 9C00 (1) or 9800 (0)
//
// THE WINDOW is a second tile-map layer drawn over the background, often
// used for a status bar or score panel. It does not scroll: its top-left
// corner is at screen position (WX - 7, WY), and it covers everything to the
// right of and below that point.
//   - It turns on from the line where LY first equals WY, and stays on for
//     the rest of the frame even if WY changes afterwards.
//   - It has its OWN line counter: the row of the window drawn on a line is
//     how many lines the window has been drawn on so far this frame (not
//     LY - WY). Hiding it for a few lines (LCDC bit 5, or WX > 166) and
//     showing it again carries on where it left off.
//   - With the background off (LCDC bit 0 = 0) the window is off too: the
//     whole line is blank (this is how the original Game Boy behaves).
//
// HOW THIS MODULE WORKS
//   It starts when the PPU enters mode 3 (drawing) on a line, remembers the
//   register values, and then does one pixel at a time in six clock cycles:
//       read tile number from the map, read the tile's low byte, read the
//       high byte, pick the pixel's bits, apply the palette, write the pixel.
//   160 pixels x 6 clocks = 960 clocks, well within the ~4000 clocks of
//   drawing time per line, so it can simply run on the full 100 MHz clock.
//
// VRAM addresses here are offsets from 8000 (0000 - 1FFF).
//
// BGID OUTPUT: alongside each pixel it also sends out the pixel's color
// NUMBER (0-3, before the palette) for the sprite engine. Sprites marked
// "behind background" only show where this number is 0. With the background
// turned off it is always 0, so sprites are always in front.
//
// AI Disclosure: GenAI was used to assist in the module definition creation and for general troubleshooting.

module bg_fetch (
    input  logic        clk,
    input  logic        rst,

    // From the PPU
    input  logic [1:0]  mode,         // 3 = drawing
    input  logic [7:0]  ly,           // current line
    input  logic [7:0]  lcdc,
    input  logic [7:0]  scy,
    input  logic [7:0]  scx,
    input  logic [7:0]  bgp,
    input  logic [7:0]  wy,           // window top (screen line)
    input  logic [7:0]  wx,           // window left + 7

    // VRAM read port (one clock of latency)
    output logic [12:0] vram_addr,
    input  logic [7:0]  vram_rdata,

    // Framebuffer write port
    output logic        fb_we,
    output logic [14:0] fb_waddr,     // line * 160 + x
    output logic [1:0]  fb_wdata,     // shade 0 (lightest) to 3 (darkest)

    // Background color numbers, for the sprite engine
    output logic        bgid_we,
    output logic [7:0]  bgid_x,       // screen column, 0-159
    output logic [1:0]  bgid_val,     // color number 0-3 (before the palette)

    output logic        busy
);

    typedef enum logic [2:0] {
        S_IDLE,
        S_MAP,      // ask for the tile number
        S_IDX,      // tile number arrives
        S_LO,       // ask for the tile's low byte
        S_HI,       // ask for the high byte; the low byte arrives
        S_PIX,      // the high byte arrives
        S_WRITE     // write the finished pixel
    } state_t;

    state_t state;

    logic [7:0] x;                    // screen column being drawn, 0-159
    logic [7:0] ly_l, scy_l, scx_l, lcdc_l, bgp_l, wx_l;   // values saved at line start
    logic [7:0] tile_idx, lo, hi;
    logic [1:0] mode_q;

    wire start = (mode == 2'd3) && (mode_q != 2'd3) && (state == S_IDLE);

    // Window: decided once per line, when the line starts
    logic       wy_hit;         // LY has equalled WY this frame
    logic [7:0] win_count;      // lines the window has been drawn on this frame
    logic       win_line;       // the window is drawn on the current line
    logic [7:0] win_row;        // which row of the window this line shows

    // What the line about to start will use (line 0 starts a new frame)
    wire       wy_hit_next = ((ly != 8'd0) && wy_hit) || (ly == wy);
    wire [7:0] count_now   = (ly == 8'd0) ? 8'd0 : win_count;
    wire       win_next    = lcdc[0] && lcdc[5] && wy_hit_next && (wx <= 8'd166);

    // Is the pixel at column x inside the window? (x + 7 >= WX)
    wire       in_win = win_line && ({1'b0, x} + 9'd7 >= {1'b0, wx_l});
    wire [7:0] win_x  = x + 8'd7 - wx_l;

    // Which tile-map pixel this screen pixel shows
    // Background: position inside the 256x256 map (wraps around at 256)
    wire [7:0] bg_x = x + scx_l;
    wire [7:0] bg_y = ly_l + scy_l;

    wire [7:0] map_x = in_win ? win_x   : bg_x;
    wire [7:0] map_y = in_win ? win_row : bg_y;

    // Tile map address: base + row * 32 + column
    wire [12:0] map_base = in_win ? (lcdc_l[6] ? 13'h1C00 : 13'h1800)
                                  : (lcdc_l[3] ? 13'h1C00 : 13'h1800);
    wire [12:0] map_addr = map_base | {3'b000, map_y[7:3], map_x[7:3]};

    // Tile data address: first byte of the pixel row inside the tile
    wire [12:0] tile_base = lcdc_l[4] ? {1'b0, tile_idx, 4'b0000}
                                      : (13'h1000 + {tile_idx[7], tile_idx, 4'b0000});
    wire [12:0] lo_addr   = tile_base + {9'b0, map_y[2:0], 1'b0};

    always_comb begin
        case (state)
            S_MAP:   vram_addr = map_addr;
            S_HI:    vram_addr = lo_addr + 13'd1;
            default: vram_addr = lo_addr;     // S_LO (and don't-care otherwise)
        endcase
    end

    // Pick this pixel's two bits (the leftmost pixel is bit 7)
    wire [2:0] bit_n    = 3'd7 - map_x[2:0];
    wire [1:0] color_id = {hi[bit_n], lo[bit_n]};
    wire [1:0] shade    = bgp_l[{color_id, 1'b0} +: 2];

    assign fb_we    = (state == S_WRITE);
    assign fb_waddr = {ly_l, 7'b0} + {2'b0, ly_l, 5'b0} + {7'b0, x};   // ly*160 + x
    assign fb_wdata = lcdc_l[0] ? shade : 2'd0;                         // background off = blank
    assign busy     = (state != S_IDLE);

    assign bgid_we  = fb_we;
    assign bgid_x   = x;
    assign bgid_val = lcdc_l[0] ? color_id : 2'd0;

    always_ff @(posedge clk) begin
        mode_q <= mode;

        if (rst) begin
            state     <= S_IDLE;
            x         <= 8'd0;
            wy_hit    <= 1'b0;
            win_count <= 8'd0;
            win_line  <= 1'b0;
        end else begin
            case (state)
                S_IDLE: if (start) begin
                    ly_l      <= ly;
                    scy_l     <= scy;
                    scx_l     <= scx;
                    lcdc_l    <= lcdc;
                    bgp_l     <= bgp;
                    wx_l      <= wx;
                    wy_hit    <= wy_hit_next;
                    win_line  <= win_next;
                    win_row   <= count_now;
                    win_count <= count_now + (win_next ? 8'd1 : 8'd0);
                    x         <= 8'd0;
                    state     <= S_MAP;
                end

                S_MAP: state <= S_IDX;

                S_IDX: begin
                    tile_idx <= vram_rdata;
                    state    <= S_LO;
                end

                S_LO: state <= S_HI;

                S_HI: begin
                    lo    <= vram_rdata;
                    state <= S_PIX;
                end

                S_PIX: begin
                    hi    <= vram_rdata;
                    state <= S_WRITE;
                end

                S_WRITE: begin
                    if (x == 8'd159) begin
                        state <= S_IDLE;
                    end else begin
                        x     <= x + 8'd1;
                        state <= S_MAP;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule