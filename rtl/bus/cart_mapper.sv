// cart_mapper.sv
// Written by: Ryan Paradine
// References:
//  - https://gbdev.io/pandocs/single.html#mbcs
//  - https://gbdev.io/pandocs/single.html#mbc1
//  - https://gbdev.io/pandocs/single.html#mbc3
//  - https://gbdev.io/pandocs/single.html#mbc5
// The memory bank controller (MBC) on the cartridge: the chip that lets a game
// see more ROM and RAM than fits in the Game Boy's address space by swapping
// banks. The CPU talks to it by WRITING to the ROM address range (the ROM
// itself ignores writes); the write address picks the register.
//
// mbc_type selects the chip. It is an INPUT so the cartridge can be changed
// while the FPGA runs (a game loaded over the serial cable, see rom_loader.sv
// and cart_config.sv, brings its own chip). The cartridge type byte at 0147 in
// the ROM header says which one a game has:
//   0  none         32 KB game, nothing to switch (header 00)
//   1  MBC1         up to 2 MB ROM, 32 KB RAM       (header 01-03)
//   3  MBC3         up to 2 MB ROM, 32 KB RAM, clock (header 0F-13)
//   5  MBC5         up to 8 MB ROM, 128 KB RAM      (header 19-1E)
// It should only change while rst is high.
//
// REGISTERS (what a write to each address range does)
//
//   range       MBC1                     MBC3                     MBC5
//   0000-1FFF   RAM enable: low 4 bits   RAM + clock enable:      RAM enable:
//               = A turns RAM on         low 4 bits = A           value 0A exactly
//   2000-2FFF   BANK1: 5-bit ROM bank,   7-bit ROM bank,          ROM bank bits 7:0
//   3000-3FFF   0 acts as 1              0 acts as 1              ROM bank bit 8 (bit 0)
//   4000-5FFF   BANK2: 2 bits, upper     RAM bank 0-3, or         RAM bank 0-F
//               ROM bits or RAM bank     08-0C selects a clock register
//   6000-7FFF   MODE: bit 0              latch the clock:         (nothing)
//                                        write 00 then 01
//
// WHAT THE GAME SEES
//                MBC1                          MBC3             MBC5
//   0000-3FFF    bank 0 (mode 1: BANK2 * 32)   bank 0           bank 0
//   4000-7FFF    BANK2 * 32 + BANK1            ROM bank         ROM bank (0 is allowed)
//   A000-BFFF    RAM bank 0 (mode 1: BANK2)    RAM bank / clock RAM bank
//
// The bank numbers go out as 9 bits; cart_rom.sv keeps only as many low bits
// as the ROM has banks (like the real chip's unconnected pins), and cart_ram.sv
// does the same for RAM.
//
// MBC3 CLOCK: while the RAM is enabled and a clock register (08-0C) is
// selected, reads and writes of A000-BFFF go to the clock (rtc.sv) and rtc_sel
// is 1. The bus then returns rtc_rdata instead of RAM.
//
// rst puts the banks back to the power-on state (ROM bank 1, RAM off, ...).
// The clock is not reset.

module cart_mapper #(
    parameter int CLK_HZ = 100_000_000       // for the MBC3 clock
)(
    input  logic       clk,
    input  logic       rst,
    input  logic [2:0] mbc_type,      // 0 none, 1 MBC1, 3 MBC3, 5 MBC5

    // Writes to 0000-7FFF from the bus
    input  logic       we,
    input  logic [2:0] reg_sel,       // address bits 14:12
    input  logic [7:0] wdata,

    // Write to A000-BFFF (the MBC3 clock registers live there too)
    input  logic       ram_we,

    output logic [8:0] rom_bank_lo,   // bank shown at 0000-3FFF
    output logic [8:0] rom_bank_hi,   // bank shown at 4000-7FFF
    output logic [3:0] ram_bank,      // bank shown at A000-BFFF
    output logic       ram_en,        // cartridge RAM switched on

    output logic       rtc_sel,       // A000-BFFF is a clock register
    output logic [7:0] rtc_rdata      // its value (latched copy)
);

    // ---------------- Registers (the ones a chip does not use are removed) ----------------
    logic [4:0] b1     = 5'd1;     // MBC1 BANK1
    logic [1:0] b2     = 2'd0;     // MBC1 BANK2
    logic       mode   = 1'b0;     // MBC1 MODE
    logic [6:0] b3     = 7'd1;     // MBC3 ROM bank
    logic [8:0] b5     = 9'd1;     // MBC5 ROM bank
    logic [3:0] ramb   = 4'd0;     // MBC3 / MBC5 RAM bank (or clock register)
    logic       ram_on = 1'b0;
    logic       latch_arm = 1'b0;  // MBC3: the last write to 6000-7FFF was 00

    wire in_enable = (reg_sel[2:1] == 2'b00);          // 0000-1FFF
    wire in_bank1  = (reg_sel == 3'd2);                // 2000-2FFF
    wire in_bank1h = (reg_sel == 3'd3);                // 3000-3FFF
    wire in_bank2  = (reg_sel[2:1] == 2'b10);          // 4000-5FFF
    wire in_mode   = (reg_sel[2:1] == 2'b11);          // 6000-7FFF

    wire latch = we && in_mode && latch_arm && (wdata == 8'h01);

    always_ff @(posedge clk) begin
        if (rst) begin
            b1 <= 5'd1;  b2 <= 2'd0;  mode <= 1'b0;
            b3 <= 7'd1;  b5 <= 9'd1;
            ramb <= 4'd0;  ram_on <= 1'b0;  latch_arm <= 1'b0;
        end else if (we) begin
            if (mbc_type == 3'd1) begin
                if (in_enable)               ram_on <= (wdata[3:0] == 4'hA);
                if (in_bank1 || in_bank1h)   b1     <= (wdata[4:0] == 5'd0) ? 5'd1 : wdata[4:0];
                if (in_bank2)                b2     <= wdata[1:0];
                if (in_mode)                 mode   <= wdata[0];
            end else if (mbc_type == 3'd3) begin
                if (in_enable)               ram_on <= (wdata[3:0] == 4'hA);
                if (in_bank1 || in_bank1h)   b3     <= (wdata[6:0] == 7'd0) ? 7'd1 : wdata[6:0];
                if (in_bank2)                ramb   <= wdata[3:0];
                if (in_mode)                 latch_arm <= (wdata == 8'h00);
            end else if (mbc_type == 3'd5) begin
                if (in_enable)               ram_on <= (wdata == 8'h0A);
                if (in_bank1)                b5[7:0] <= wdata;
                if (in_bank1h)               b5[8]   <= wdata[0];
                if (in_bank2)                ramb   <= wdata[3:0];
            end
        end
    end

    // ---------------- What the bus sees ----------------
    always_comb begin
        rom_bank_lo = 9'd0;
        rom_bank_hi = 9'd1;
        ram_bank    = 4'd0;
        ram_en      = 1'b0;
        case (mbc_type)
            3'd1: begin
                rom_bank_lo = mode ? {2'b00, b2, 5'd0} : 9'd0;
                rom_bank_hi = {2'b00, b2, b1};
                ram_bank    = {2'b00, mode ? b2 : 2'd0};
                ram_en      = ram_on;
            end
            3'd3: begin
                rom_bank_hi = {2'b00, b3};
                ram_bank    = ramb;
                ram_en      = ram_on;
            end
            3'd5: begin
                rom_bank_hi = b5;
                ram_bank    = ramb;
                ram_en      = ram_on;
            end
            default: ;
        endcase
    end

    // ---------------- MBC3 clock ----------------
    // The clock hardware is always there; only an MBC3 cartridge can see it.
    logic [7:0] clock_rdata;

    assign rtc_sel   = (mbc_type == 3'd3) && ram_on && (ramb >= 4'h8) && (ramb <= 4'hC);
    assign rtc_rdata = (mbc_type == 3'd3) ? clock_rdata : 8'hFF;

    rtc #(.CLK_HZ(CLK_HZ)) clock (
        .clk    (clk),
        .wr     (ram_we && rtc_sel),
        .wr_sel (ramb[2:0]),
        .wdata  (wdata),
        .latch  (latch && (mbc_type == 3'd3)),
        .rd_sel (ramb[2:0]),
        .rdata  (clock_rdata)
    );

endmodule
