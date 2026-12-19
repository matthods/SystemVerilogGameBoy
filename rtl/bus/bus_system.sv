// bus_system.sv
// Written by: Matthew Hodorowski and Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/single.html#memory-map
//  - https://docs.amd.com/v/u/en-US/ug473_7Series_Memory_Resources
//  - https://docs.amd.com/r/en-US/ug901-vivado-synthesis
// The whole memory side of the Game Boy in one module:
//
//     CPU  <-->  bus_decoder  <-->  cart_rom (+ cart_mapper), cart_ram, vram, wram, oam, hram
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
// CARTRIDGE: cart_rom holds the game in 16 KB banks and cart_mapper.sv (MBC1,
// MBC3 or MBC5) switches them: writes to 0000-7FFF go to the mapper. cart_ram
// is the RAM on the cartridge; on MBC3 the clock registers also show up at
// A000-BFFF.
// ROM_BANKS and RAM_BANKS are the SIZE OF THE MEMORIES; what kind of cartridge
// the game in them is (chip, size, RAM) comes in on the cfg_* inputs, from
// cart_config.sv, so a game can be swapped at run time. The ROM can be rewritten
// through the load_* port (rom_loader.sv).
// The unusable area (FEA0-FEFF) reads as 0xFF.
//
// OAM has two extra ports: the OAM DMA writes the sprite list into it, and
// the PPU's sprite engine reads it.

module bus_system #(
    parameter string ROM_INIT_FILE  = "rom.mem",
    parameter string VRAM_INIT_FILE = "",         // optional picture to preload into video RAM
    parameter int    ROM_BANKS      = 2,          // size of the ROM memory, 16 KB banks (power of 2, 2 = 32 KB)
    parameter int    RAM_BANKS      = 0,          // size of the cartridge RAM, 8 KB banks (0, 1, 2, 4, 8 or 16)
    parameter int    CLK_HZ         = 100_000_000 // clk frequency, for the MBC3 clock
)(
    input  logic        clk,
    input  logic        rst,            // puts the bank switching back to power-on state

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

    // ---- The cartridge: what kind it is (from cart_config.sv) ----
    input  logic [2:0]  cfg_mbc_type,   // 0 none, 1 MBC1, 3 MBC3, 5 MBC5
    input  logic [8:0]  cfg_rom_mask,   // ROM banks in the game - 1
    input  logic        cfg_ram_present,
    input  logic [3:0]  cfg_ram_mask,   // RAM banks in the game - 1

    // ---- ROM loader: rewrites the ROM, and clears the cartridge RAM for the new game ----
    input  logic                           load_we,
    input  logic [$clog2(ROM_BANKS)+13:0]  load_addr,
    input  logic [7:0]                     load_data,
    input  logic                           ram_clear,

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
    logic [7:0] rom_rdata, vram_rdata, wram_rdata, oam_rdata, hram_rdata, cart_ram_rdata;

    // The mapper sees writes to 0000-7FFF; the ROM ignores them
    logic [8:0] rom_bank_lo, rom_bank_hi;
    logic [3:0] ram_bank;
    logic       ram_en;
    logic       rtc_sel;
    logic [7:0] rtc_rdata;

    cart_mapper #(
        .CLK_HZ  (CLK_HZ)
    ) mapper (
        .clk         (clk),
        .rst         (rst),
        .mbc_type    (cfg_mbc_type),
        .we          (slave_we[SLAVE_ROM]),
        .reg_sel     (slave_offset[14:12]),
        .wdata       (master_wdata),
        .ram_we      (slave_we[SLAVE_EXTERNAL_RAM]),
        .rom_bank_lo (rom_bank_lo),
        .rom_bank_hi (rom_bank_hi),
        .ram_bank    (ram_bank),
        .ram_en      (ram_en),
        .rtc_sel     (rtc_sel),
        .rtc_rdata   (rtc_rdata)
    );

    cart_rom #(
        .INIT_FILE(ROM_INIT_FILE),
        .ROM_BANKS(ROM_BANKS)
    ) rom (
        .clk     (clk),
        .addr    (slave_offset[14:0]),
        .bank_lo (rom_bank_lo),
        .bank_hi (rom_bank_hi),
        .rom_mask(cfg_rom_mask),
        .rdata   (rom_rdata),
        .load_we   (load_we),
        .load_addr (load_addr),
        .load_data (load_data)
    );

    cart_ram #(
        .RAM_BANKS(RAM_BANKS)
    ) cart_ram_i (
        .clk   (clk),
        .we    (slave_we[SLAVE_EXTERNAL_RAM] && !rtc_sel),
        .en       (ram_en),
        .present  (cfg_ram_present),
        .ram_mask (cfg_ram_mask),
        .clear    (ram_clear),
        .bank  (ram_bank),
        .addr  (slave_offset[12:0]),
        .wdata (master_wdata),
        .rdata (cart_ram_rdata)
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
    // A000-BFFF: cartridge RAM, or an MBC3 clock register when one is selected
    // (registered like the memories, so it matches the address from the previous clock)
    logic       rtc_sel_q;
    logic [7:0] rtc_rdata_q;
    always_ff @(posedge clk) begin
        rtc_sel_q   <= rtc_sel;
        rtc_rdata_q <= rtc_rdata;
    end
    assign slave_rdata[SLAVE_EXTERNAL_RAM] = rtc_sel_q ? rtc_rdata_q : cart_ram_rdata;
    assign slave_rdata[SLAVE_WRAM]         = wram_rdata;
    assign slave_rdata[SLAVE_OAM]          = oam_rdata;
    assign slave_rdata[SLAVE_NOT_USABLE]   = 8'hFF;
    assign slave_rdata[SLAVE_IO]           = io_rdata;
    assign slave_rdata[SLAVE_HRAM]         = hram_rdata;
    assign slave_rdata[SLAVE_IE]           = ie_rdata;

endmodule