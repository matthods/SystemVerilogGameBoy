// vram.sv
// Written by: Matthew Hodorowski
// References:
//  - https://gbdev.io/pandocs/single.html#vram-tile-data
//  - https://gbdev.io/pandocs/single.html#vram-tile-maps
//  - https://docs.amd.com/v/u/en-US/ug473_7Series_Memory_Resources
// Video RAM: 8 KB holding tile pictures and tile maps.
// DUAL PORT: two independent ports onto the same memory.
//   Port A: the CPU (read and write), connected through the bus decoder.
//   Port B: the PPU (read only), so the graphics unit can fetch tiles
//           at the same time the CPU is running.
//
// INIT_FILE (optional): a text file with one hex byte per line (8192 lines)
// loaded when the FPGA is programmed. Used to show a demo picture before any program draws one. Leave it empty ("") for a blank VRAM.

module vram #(
    parameter string INIT_FILE = ""
)(
    input  logic        clk,

    // Port A: CPU
    input  logic        we_a,
    input  logic [12:0] addr_a,
    input  logic [7:0]  wdata_a,
    output logic [7:0]  rdata_a,

    // Port B: PPU (read only)
    input  logic [12:0] addr_b,
    output logic [7:0]  rdata_b
);

    (* ram_style = "block" *) logic [7:0] mem [0:8191];

    if (INIT_FILE != "") begin : init_from_file
        initial $readmemh(INIT_FILE, mem);
    end

    always_ff @(posedge clk) begin
        if (we_a) mem[addr_a] <= wdata_a;
        rdata_a <= mem[addr_a];
        rdata_b <= mem[addr_b];
    end

endmodule