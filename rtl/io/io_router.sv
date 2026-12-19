// io_router.sv
// Written by: Matthew Hodorowski
// References:
//  - https://gbdev.io/pandocs/single.html#memory-map
//  - https://gbdev.io/pandocs/single.html#lcd-control
//
// Description: Splits the I/O range FF00–FF7F. Addresses FF40–FF4B go to the PPU registers and everything else goes to the "misc" block. It also picks which block's read data goes back to the bus.
//
// AI Disclosure: GenAI was used to perform general troubleshooting.


module io_router (
    input logic clk,

    // From bus_system
    input  logic [6:0] io_addr,
    input  logic       io_we,
    output logic [7:0] io_rdata,

    // To the PPU registers (FF40-FF4B)
    output logic [3:0] ppu_addr,
    output logic       ppu_we,
    input  logic [7:0] ppu_rdata,

    // To everything else
    output logic [6:0] misc_addr,
    output logic       misc_we,
    input  logic [7:0] misc_rdata
);

    // The PPU registers are the only I/O addresses that go to the PPU (FF40 - FF4B)
    wire ppu_hit = (io_addr >= 7'h40) && (io_addr <= 7'h4B);

    // Remembers which block was addressed, since the read data comes back one clock later
    logic ppu_hit_q;
    always_ff @(posedge clk) ppu_hit_q <= ppu_hit;

    // PPU accesses use the low 4 bits of the address, and writes only reach the PPU if it was addressed
    assign ppu_addr = io_addr[3:0];
    assign ppu_we = io_we & ppu_hit;

    // Everything else goes to the misc block, which gets the full address
    assign misc_addr = io_addr;
    assign misc_we = io_we & ~ppu_hit;

    // Returns the read data from whichever block was addressed on the previous clock
    assign io_rdata = ppu_hit_q ? ppu_rdata : misc_rdata;

endmodule