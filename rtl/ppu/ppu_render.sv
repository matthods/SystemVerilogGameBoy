// ppu_render.sv
// Written by: Matthew Hodorowski and Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/single.html#rendering-overview
//  - https://gbdev.io/pandocs/single.html#pixel-fifo
//  - https://gbdev.io/pandocs/single.html#lcd-control
// Description: Draws the picture for each visible line into the framebuffer:
//   1. bg_fetch draws the background and window (when the PPU enters drawing mode)
//   2. sprite_engine then draws the sprites on top
// It owns the framebuffer and shares the VRAM read port between the two.
//
// busy = 1 from the start of the background until the sprites are finished.
// AI Disclosure: GenAI was used for general troubleshooting.

module ppu_render (
    input  logic        clk,
    input  logic        rst,

    // From the PPU
    input  logic [1:0]  mode,
    input  logic [7:0]  ly,
    input  logic [7:0]  lcdc,
    input  logic [7:0]  scy,
    input  logic [7:0]  scx,
    input  logic [7:0]  bgp,
    input  logic [7:0]  obp0,
    input  logic [7:0]  obp1,
    input  logic [7:0]  wy,
    input  logic [7:0]  wx,

    // VRAM read port
    output logic [12:0] vram_addr,
    input  logic [7:0]  vram_rdata,

    // OAM read port
    output logic [7:0]  oam_addr,
    input  logic [7:0]  oam_rdata,

    // Framebuffer read port (the scaler reads the finished picture here)
    input  logic [14:0] fb_raddr,
    output logic [1:0]  fb_rdata,

    output logic        busy
);

    // ---- background ----
    logic [12:0] bg_vram_addr;
    logic        bg_we;
    logic [14:0] bg_waddr;
    logic [1:0]  bg_wdata;
    logic        bg_busy;
    logic        bgid_we;
    logic [7:0]  bgid_x;
    logic [1:0]  bgid_val;

    bg_fetch u_bg (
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
        .vram_addr  (bg_vram_addr),
        .vram_rdata (vram_rdata),
        .fb_we      (bg_we),
        .fb_waddr   (bg_waddr),
        .fb_wdata   (bg_wdata),
        .bgid_we    (bgid_we),
        .bgid_x     (bgid_x),
        .bgid_val   (bgid_val),
        .busy       (bg_busy)
    );

    // ---- sprites start the moment the background finishes ----
    logic bg_busy_q;
    always_ff @(posedge clk) bg_busy_q <= bg_busy;
    wire bg_done = bg_busy_q && !bg_busy;

    logic [12:0] spr_vram_addr;
    logic        spr_we;
    logic [14:0] spr_waddr;
    logic [1:0]  spr_wdata;
    logic        spr_busy;

    sprite_engine u_spr (
        .clk        (clk),
        .rst        (rst),
        .start      (bg_done),
        .ly         (ly),
        .lcdc       (lcdc),
        .bgp        (bgp),
        .obp0       (obp0),
        .obp1       (obp1),
        .bgid_we    (bgid_we),
        .bgid_x     (bgid_x),
        .bgid_val   (bgid_val),
        .oam_addr   (oam_addr),
        .oam_rdata  (oam_rdata),
        .vram_addr  (spr_vram_addr),
        .vram_rdata (vram_rdata),
        .fb_we      (spr_we),
        .fb_waddr   (spr_waddr),
        .fb_wdata   (spr_wdata),
        .busy       (spr_busy)
    );

    // ---- the two never run at the same time, so sharing is a simple switch ----
    assign vram_addr = bg_busy ? bg_vram_addr : spr_vram_addr;

    logic        fb_we;
    logic [14:0] fb_waddr;
    logic [1:0]  fb_wdata;

    assign fb_we    = bg_we | spr_we;
    assign fb_waddr = bg_we ? bg_waddr : spr_waddr;
    assign fb_wdata = bg_we ? bg_wdata : spr_wdata;

    framebuffer u_fb (
        .clk   (clk),
        .we    (fb_we),
        .waddr (fb_waddr),
        .wdata (fb_wdata),
        .raddr (fb_raddr),
        .rdata (fb_rdata)
    );

    assign busy = bg_busy | bg_done | spr_busy;

endmodule