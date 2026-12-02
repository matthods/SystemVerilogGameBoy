// io_router.sv
// The I/O range FF00-FF7F is shared between blocks. This module sends
//   FF40-FF4B  to the PPU registers
//   everything else  to the "misc" block (joypad, serial, timer, IF, ...)
// and picks which one's read data goes back to the bus.
//
// Both blocks return REGISTERED read data (valid one clock after the
// address), so the choice between them uses a registered copy of the
// address check.

module io_router (
    input  logic       clk,

    // From bus_system
    input  logic [6:0] io_addr,       // 0 = FF00 ... 7F = FF7F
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

    wire ppu_hit = (io_addr >= 7'h40) && (io_addr <= 7'h4B);

    logic ppu_hit_q;
    always_ff @(posedge clk) ppu_hit_q <= ppu_hit;

    assign ppu_addr  = io_addr[3:0];
    assign ppu_we    = io_we & ppu_hit;

    assign misc_addr = io_addr;
    assign misc_we   = io_we & ~ppu_hit;

    assign io_rdata  = ppu_hit_q ? ppu_rdata : misc_rdata;

endmodule