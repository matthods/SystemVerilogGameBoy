// bus_system.sv
// The whole memory side of the Game Boy in one module:
//
//     CPU  <-->  bus_decoder  <-->  cart_rom, vram, wram, oam, hram
//                     |
//                     +--> I/O registers (FF00-FF7F) and IE (FFFF), owned by other blocks
//
// bus_decoder.sv only decides WHICH device an address belongs to.
// This module is the wrapper that also contains the devices and wires
// them to the decoder, so the rest of the design (CPU, PPU, I/O) just
// plugs into one module.
//
// TIMING RULE: reads take ONE clock cycle. The CPU holds an address in
// cycle N and gets the data in cycle N+1.
//   -> Devices outside this module (io_rdata, ie_rdata) must follow the
//      same rule: register the read data, so it still belongs to the
//      address from the previous cycle. A combinational read of io_addr
//      would return the WRONG data.
//
// Devices not built yet (cartridge RAM, the unusable area) read as 0xFF.
//
// OAM has two extra ports: the OAM DMA writes the sprite list into it, and
// the PPU's sprite engine reads it.

module bus_system #(
    parameter string ROM_INIT_FILE  = "rom.mem",
    parameter string VRAM_INIT_FILE = ""          // optional picture to preload into video RAM
)(
    input  logic        clk,

    // ---- CPU side ----
    input  logic [15:0] master_addr,
    input  logic        master_valid,   // CPU is using the bus this cycle
    input  logic        master_wr,      // 1 = write, 0 = read
    input  logic [7:0]  master_wdata,
    output logic [7:0]  master_rdata,

    // ---- PPU side: read-only second port into video RAM ----
    input  logic [12:0] ppu_vram_addr,
    output logic [7:0]  ppu_vram_rdata,

    // ---- PPU side: read-only second port into OAM (the sprite list) ----
    input  logic [7:0]  ppu_oam_addr,   // 0 - 159
    output logic [7:0]  ppu_oam_rdata,

    // ---- OAM DMA: writes the sprite list into OAM ----
    input  logic        dma_oam_we,
    input  logic [7:0]  dma_oam_addr,   // 0 - 159
    input  logic [7:0]  dma_oam_wdata,

    // ---- I/O registers, FF00-FF7F (joypad, timer, serial, PPU registers...) ----
    output logic [6:0]  io_addr,        // 0 = FF00, 0x40 = FF40, ...
    output logic        io_we,
    output logic [7:0]  io_wdata,
    input  logic [7:0]  io_rdata,       // must be registered (see TIMING RULE)

    // ---- Interrupt enable register, FFFF ----
    output logic        ie_we,
    output logic [7:0]  ie_wdata,
    input  logic [7:0]  ie_rdata,       // must be registered (see TIMING RULE)

    // Debug flag from the decoder (never fires with the standard map)
    output logic        decode_error
);

    localparam int NUM_SLAVES = 9;

    // Device indices. These MUST match the ones in bus_decoder.sv.
    localparam int SLAVE_ROM          = 0;
    localparam int SLAVE_VRAM         = 1;
    localparam int SLAVE_EXTERNAL_RAM = 2;
    localparam int SLAVE_WRAM         = 3;
    localparam int SLAVE_OAM          = 4;
    localparam int SLAVE_NOT_USABLE   = 5;
    localparam int SLAVE_IO           = 6;
    localparam int SLAVE_HRAM         = 7;
    localparam int SLAVE_IE           = 8;

    // ---------------------------------------------------------------
    // Decoder
    // ---------------------------------------------------------------
    logic [NUM_SLAVES-1:0]                 slave_sel;
    logic [NUM_SLAVES-1:0]                 slave_we;
    logic [15:0]                           slave_offset;
    logic [NUM_SLAVES-1:0][7:0]            slave_rdata;

    bus_decoder #(
        .NUM_SLAVES(NUM_SLAVES)
    ) decoder (
        .clk              (clk),
        .master_addr      (master_addr),
        .master_valid     (master_valid),
        .master_wr        (master_wr),
        .master_rdata     (master_rdata),
        .slave_sel        (slave_sel),
        .slave_we         (slave_we),
        .slave_offset_addr(slave_offset),
        .slave_rdata      (slave_rdata),
        .decode_error     (decode_error)
    );

    // ---------------------------------------------------------------
    // Memories
    // ---------------------------------------------------------------
    logic [7:0] rom_rdata, vram_rdata, wram_rdata, oam_rdata, hram_rdata;

    cart_rom #(
        .INIT_FILE(ROM_INIT_FILE)
    ) rom (
        .clk   (clk),
        .addr  (slave_offset[14:0]),
        .rdata (rom_rdata)
    );

    vram #(
        .INIT_FILE(VRAM_INIT_FILE)
    ) vram_i (
        .clk     (clk),
        .we_a    (slave_we[SLAVE_VRAM]),
        .addr_a  (slave_offset[12:0]),
        .wdata_a (master_wdata),
        .rdata_a (vram_rdata),
        .addr_b  (ppu_vram_addr),
        .rdata_b (ppu_vram_rdata)
    );

    wram wram_i (
        .clk   (clk),
        .we    (slave_we[SLAVE_WRAM]),
        .addr  (slave_offset[12:0]),
        .wdata (master_wdata),
        .rdata (wram_rdata)
    );

    oam oam_i (
        .clk       (clk),
        .cpu_we    (slave_we[SLAVE_OAM]),
        .cpu_addr  (slave_offset[7:0]),
        .cpu_wdata (master_wdata),
        .cpu_rdata (oam_rdata),
        .dma_we    (dma_oam_we),
        .dma_addr  (dma_oam_addr),
        .dma_wdata (dma_oam_wdata),
        .ppu_addr  (ppu_oam_addr),
        .ppu_rdata (ppu_oam_rdata)
    );

    hram hram_i (
        .clk   (clk),
        .we    (slave_we[SLAVE_HRAM]),
        .addr  (slave_offset[6:0]),
        .wdata (master_wdata),
        .rdata (hram_rdata)
    );

    // ---------------------------------------------------------------
    // Outputs to devices that live outside this module
    // ---------------------------------------------------------------
    assign io_addr  = slave_offset[6:0];
    assign io_we    = slave_we[SLAVE_IO];
    assign io_wdata = master_wdata;

    assign ie_we    = slave_we[SLAVE_IE];
    assign ie_wdata = master_wdata;

    // ---------------------------------------------------------------
    // Gather every device's read data into the decoder's vector
    // ---------------------------------------------------------------
    assign slave_rdata[SLAVE_ROM]          = rom_rdata;
    assign slave_rdata[SLAVE_VRAM]         = vram_rdata;
    assign slave_rdata[SLAVE_EXTERNAL_RAM] = 8'hFF;      // not built yet
    assign slave_rdata[SLAVE_WRAM]         = wram_rdata;
    assign slave_rdata[SLAVE_OAM]          = oam_rdata;
    assign slave_rdata[SLAVE_NOT_USABLE]   = 8'hFF;
    assign slave_rdata[SLAVE_IO]           = io_rdata;
    assign slave_rdata[SLAVE_HRAM]         = hram_rdata;
    assign slave_rdata[SLAVE_IE]           = ie_rdata;

endmodule