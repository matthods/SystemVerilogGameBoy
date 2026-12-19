// cart_rom.sv
// Written by: Matthew Hodorowski and Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/single.html#memory-map
//  - https://gbdev.io/pandocs/single.html#mbcs
//  - https://docs.amd.com/r/en-US/ug901-vivado-synthesis
// The game cartridge's ROM: memory in 16 KB banks with two ports.
//
//   Port A (read):  the CPU. 0000-3FFF shows bank_lo, 4000-7FFF shows bank_hi.
//   Port B (write): the serial ROM loader (rom_loader.sv), which replaces the
//                   game while the FPGA runs. The Game Boy is held in reset
//                   during a load.
//
// The memory starts out holding INIT_FILE (loaded when Vivado builds the
// design), so the board plays that game until another is sent.
//
// BANK NUMBERS come from the mapper (cart_mapper.sv). They are ANDed with
// rom_mask, which is (number of banks in the game - 1), so a bank number past
// the end of a small game wraps around, like the real cartridge. cart_config.sv
// works the mask out from the size of the game that was loaded. A plain 32 KB
// game has rom_mask = 1 with bank_lo = 0 and bank_hi = 1.
//
// ROM_BANKS is the SIZE OF THE MEMORY (a power of 2, 2 = 32 KB). A game
// bigger than this does not fit and the loader refuses it. Block RAM limits it:
// a byte-wide memory uses 4 KB per block RAM, the Nexys A7-100T has 135 of
// them, and the rest of the Game Boy needs about 15. 16 banks (256 KB, 64 block
// RAMs) is comfortable; 512 KB does not fit.
//
// INIT_FILE is a text file with one hex byte per line, for example:
//   00
//   C3
//   50
// scripts/rom2mem.py -w 1 produces it from a .gb file. The file must be added
// to the Vivado project as a memory initialization file. It may be shorter than
// the memory.

module cart_rom #(
    parameter string INIT_FILE = "rom.mem",
    parameter int    ROM_BANKS = 2
)(
    input  logic        clk,

    // Port A: CPU read
    input  logic [14:0] addr,        // CPU address 0000-7FFF
    input  logic [8:0]  bank_lo,     // bank for 0000-3FFF
    input  logic [8:0]  bank_hi,     // bank for 4000-7FFF
    input  logic [8:0]  rom_mask,    // number of banks in the game - 1
    output logic [7:0]  rdata,

    // Port B: loader write
    input  logic                           load_we,
    input  logic [$clog2(ROM_BANKS)+13:0]  load_addr,
    input  logic [7:0]                     load_data
);

    localparam int BANK_BITS = $clog2(ROM_BANKS);

    (* ram_style = "block" *) logic [7:0] mem [0:ROM_BANKS * 16384 - 1];

    initial $readmemh(INIT_FILE, mem);

    wire [8:0] bank = (addr[14] ? bank_hi : bank_lo) & rom_mask;
    wire [BANK_BITS + 13:0] full_addr = {bank[BANK_BITS-1:0], addr[13:0]};

    // Port A: synchronous read (one clock, like the other memories)
    always_ff @(posedge clk) rdata <= mem[full_addr];

    // Port B: write
    always_ff @(posedge clk) if (load_we) mem[load_addr] <= load_data;

endmodule
