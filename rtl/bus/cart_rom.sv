// cart_rom.sv
// The game cartridge's ROM: read-only memory in 16 KB banks. The contents are
// loaded from a text file when Vivado builds the design.
//
//   0000-3FFF  bank_lo   (normally bank 0)
//   4000-7FFF  bank_hi   (normally bank 1 and up)
//
// The bank numbers come from the mapper (cart_mapper.sv). Only the low
// log2(ROM_BANKS) bits are used, so a bank number past the end of a small ROM
// wraps around, like the real cartridge. Without a mapper, bank_lo = 0 and
// bank_hi = 1 give a plain 32 KB cartridge (ROM_BANKS = 2), which is enough
// for Tetris.
//
// ROM_BANKS must be a power of 2, from 2 (32 KB) to 512 (8 MB, the most MBC5
// can address). Big ROMs use a lot of block RAM: the Nexys A7-100T has room
// for about 256 KB (16 banks) comfortably, 512 KB with care.
//
// INIT_FILE is a text file with one hex byte per line, for example:
//   00
//   C3
//   50
// scripts/rom2mem.py -w 1 produces it from a .gb file. The file must be added
// to the Vivado project as a memory initialization file.

module cart_rom #(
    parameter string INIT_FILE = "rom.mem",
    parameter int    ROM_BANKS = 2
)(
    input  logic        clk,
    input  logic [14:0] addr,        // CPU address 0000-7FFF
    input  logic [8:0]  bank_lo,     // bank for 0000-3FFF
    input  logic [8:0]  bank_hi,     // bank for 4000-7FFF
    output logic [7:0]  rdata
);

    localparam int BANK_BITS = $clog2(ROM_BANKS);

    (* rom_style = "block" *) logic [7:0] mem [0:ROM_BANKS * 16384 - 1];

    initial $readmemh(INIT_FILE, mem);

    wire [8:0] bank = addr[14] ? bank_hi : bank_lo;
    wire [BANK_BITS + 13:0] full_addr = {bank[BANK_BITS-1:0], addr[13:0]};

    always_ff @(posedge clk) rdata <= mem[full_addr];

endmodule
