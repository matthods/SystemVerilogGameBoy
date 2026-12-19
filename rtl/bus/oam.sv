// oam.sv
// Written by: Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/single.html#object-attribute-memory-oam
//  - https://gbdev.io/pandocs/single.html#oam-dma-transfer
//  - https://docs.amd.com/v/u/en-US/ug473_7Series_Memory_Resources
// Object Attribute Memory: the sprite list, 160 bytes at FE00-FE9F.
// 40 sprites x 4 bytes: Y position, X position, tile number, flags.
//
// DUAL PORT, like vram.sv:
//   Port A: the CPU (read and write, through the bus decoder) and the OAM
//           DMA (write only). They share the one write port; if both write
//           in the same clock, the DMA wins. (Games do not write OAM by
//           hand during a DMA copy; on the real Game Boy the CPU cannot.)
//   Port B: the PPU's sprite engine (read only).
//
// Reads take one clock, like the other memories.
//
// Starts as all zeros. A sprite with Y = 0 is above the top of the screen,
// so nothing is drawn until the game fills OAM.

module oam (
    input  logic       clk,

    // Port A: CPU
    input  logic       cpu_we,
    input  logic [7:0] cpu_addr,     // 0 - 159
    input  logic [7:0] cpu_wdata,
    output logic [7:0] cpu_rdata,

    // Port A: OAM DMA (write only)
    input  logic       dma_we,
    input  logic [7:0] dma_addr,     // 0 - 159
    input  logic [7:0] dma_wdata,

    // Port B: PPU (read only)
    input  logic [7:0] ppu_addr,     // 0 - 159
    output logic [7:0] ppu_rdata
);

    logic [7:0] mem [0:159];

    initial for (int i = 0; i < 160; i++) mem[i] = 8'h00;

    // One write port, shared
    logic       we;
    logic [7:0] waddr, wdata;

    assign we    = dma_we | cpu_we;
    assign waddr = dma_we ? dma_addr  : cpu_addr;
    assign wdata = dma_we ? dma_wdata : cpu_wdata;

    always_ff @(posedge clk) begin
        if (we && waddr < 8'd160) mem[waddr] <= wdata;
        cpu_rdata <= (cpu_addr < 8'd160) ? mem[cpu_addr] : 8'hFF;
        ppu_rdata <= (ppu_addr < 8'd160) ? mem[ppu_addr] : 8'hFF;
    end

endmodule
