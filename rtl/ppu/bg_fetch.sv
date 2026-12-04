// bg_fetch.sv
// Background renderer. For each visible scanline it works out the 160 pixels
// of the background layer and writes them into the framebuffer.
//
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

    // VRAM read port (one clock of latency)
    output logic [12:0] vram_addr,
    input  logic [7:0]  vram_rdata,

    // Framebuffer write port
    output logic        fb_we,
    output logic [14:0] fb_waddr,     // line * 160 + x
    output logic [1:0]  fb_wdata,     // shade 0 (lightest) to 3 (darkest)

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
    logic [7:0] ly_l, scy_l, scx_l, lcdc_l, bgp_l;   // values saved at line start
    logic [7:0] tile_idx, lo, hi;
    logic [1:0] mode_q;

    wire start = (mode == 2'd3) && (mode_q != 2'd3) && (state == S_IDLE);

    // Position inside the 256x256 background (wraps around at 256)
    wire [7:0] bg_x = x + scx_l;
    wire [7:0] bg_y = ly_l + scy_l;

    // Tile map address: base + row * 32 + column
    wire [12:0] map_base = lcdc_l[3] ? 13'h1C00 : 13'h1800;
    wire [12:0] map_addr = map_base | {3'b000, bg_y[7:3], bg_x[7:3]};

    // Tile data address: first byte of the pixel row inside the tile
    wire [12:0] tile_base = lcdc_l[4] ? {1'b0, tile_idx, 4'b0000}
                                      : (13'h1000 + {tile_idx[7], tile_idx, 4'b0000});
    wire [12:0] lo_addr   = tile_base + {9'b0, bg_y[2:0], 1'b0};

    always_comb begin
        case (state)
            S_MAP:   vram_addr = map_addr;
            S_HI:    vram_addr = lo_addr + 13'd1;
            default: vram_addr = lo_addr;     // S_LO (and don't-care otherwise)
        endcase
    end

    // Pick this pixel's two bits (the leftmost pixel is bit 7)
    wire [2:0] bit_n    = 3'd7 - bg_x[2:0];
    wire [1:0] color_id = {hi[bit_n], lo[bit_n]};
    wire [1:0] shade    = bgp_l[{color_id, 1'b0} +: 2];

    assign fb_we    = (state == S_WRITE);
    assign fb_waddr = {ly_l, 7'b0} + {2'b0, ly_l, 5'b0} + {7'b0, x};   // ly*160 + x
    assign fb_wdata = lcdc_l[0] ? shade : 2'd0;                         // background off = blank
    assign busy     = (state != S_IDLE);

    always_ff @(posedge clk) begin
        mode_q <= mode;

        if (rst) begin
            state <= S_IDLE;
            x     <= 8'd0;
        end else begin
            case (state)
                S_IDLE: if (start) begin
                    ly_l   <= ly;
                    scy_l  <= scy;
                    scx_l  <= scx;
                    lcdc_l <= lcdc;
                    bgp_l  <= bgp;
                    x      <= 8'd0;
                    state  <= S_MAP;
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